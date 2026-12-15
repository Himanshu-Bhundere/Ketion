import 'dart:async';
import 'dart:convert';
import 'dart:io' as io;
import 'package:flutter/foundation.dart';
import 'package:googleapis/drive/v3.dart' as drive;
import 'package:http/http.dart' as http;
import 'package:ketion/core/errors/failures.dart';
import 'package:ketion/core/utils/result.dart';
import 'package:ketion/features/sync/data/utils/drive_constants.dart';
import 'package:ketion/features/sync/domain/providers/sync_provider.dart';

class _AuthenticatedClient extends http.BaseClient {
  final Map<String, String> _headers;
  final http.Client _client = http.Client();
  static const Duration _requestTimeout = Duration(seconds: 45);

  _AuthenticatedClient(this._headers);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    request.headers.addAll(_headers);
    return _client.send(request).timeout(_requestTimeout);
  }

  @override
  void close() {
    _client.close();
  }
}

class GoogleDriveSyncProvider implements SyncProvider {
  _AuthenticatedClient? _authClient;
  drive.DriveApi? _driveApi;
  String? _rootFolderId;
  String? _syncFolderId;
  String? _attachmentsFolderId;
  final Set<String> _uploadedBatchIds = {};

  @override
  String get providerId => 'google_drive';

  static String _escapeQuery(String value) {
    return value.replaceAll(r'\', r'\\').replaceAll("'", r"\'");
  }

  static Failure _classifyError(String context, Object error) {
    if (error is Failure) return error;
    if (error is drive.DetailedApiRequestError) {
      final status = error.status;
      if (status == 401) {
        return SyncFailure(
          '$context: Google authentication expired (HTTP 401).',
          error: error,
          isAuthError: true,
          statusCode: 401,
        );
      }
      if (status == 403) {
        return SyncFailure(
          '$context: Google Drive permission denied or quota exceeded (HTTP 403).',
          error: error,
          statusCode: 403,
        );
      }
      return SyncFailure(
        '$context: HTTP $status ${error.message ?? ''}'.trim(),
        error: error,
        statusCode: status,
      );
    }
    if (error is TimeoutException ||
        error is http.ClientException ||
        (!kIsWeb && error is io.SocketException)) {
      return NetworkFailure('$context: $error', error: error);
    }
    return SyncFailure('$context: $error', error: error);
  }

  @override
  Future<Result<void>> initialize(String accessToken) async {
    try {
      _authClient?.close();
      _authClient = _AuthenticatedClient({
        'Authorization': 'Bearer $accessToken',
      });
      _driveApi = drive.DriveApi(_authClient!);

      // Locate or create Root Folder
      _rootFolderId =
          await _getOrCreateFolder(DriveConstants.rootFolder, 'root');
      if (_rootFolderId == null) {
        return const Error(
          SyncFailure('Failed to locate or create root folder on Drive'),
        );
      }

      // Locate or create Database/Sync Folder
      _syncFolderId = await _getOrCreateFolder(
        DriveConstants.databaseFolder,
        _rootFolderId!,
      );
      if (_syncFolderId == null) {
        return const Error(
          SyncFailure('Failed to locate or create sync folder on Drive'),
        );
      }

      // Locate or create Attachments Folder
      _attachmentsFolderId = await _getOrCreateFolder(
        DriveConstants.attachmentsFolder,
        _rootFolderId!,
      );
      if (_attachmentsFolderId == null) {
        return const Error(
          SyncFailure('Failed to locate or create attachments folder on Drive'),
        );
      }

      return const Success(null);
    } catch (e) {
      _rootFolderId = null;
      _syncFolderId = null;
      _attachmentsFolderId = null;
      return Error(_classifyError('Google Drive initialization error', e));
    }
  }

  Future<String?> _getOrCreateFolder(String folderName, String parentId) async {
    if (_driveApi == null) return null;
    final escapedName = _escapeQuery(folderName);
    final escapedParent = _escapeQuery(parentId);
    final q =
        "name = '$escapedName' and mimeType = 'application/vnd.google-apps.folder' and '$escapedParent' in parents and trashed = false";
    final list = await _driveApi!.files.list(
      q: q,
      spaces: 'drive',
      pageSize: 10,
      orderBy: 'createdTime',
      $fields: 'files(id, name)',
    );
    if (list.files != null && list.files!.isNotEmpty) {
      return list.files!.first.id;
    }

    final folderMetadata = drive.File()
      ..name = folderName
      ..mimeType = 'application/vnd.google-apps.folder'
      ..parents = [parentId];

    final createdFolder = await _driveApi!.files.create(
      folderMetadata,
      $fields: 'id',
    );
    return createdFolder.id;
  }

  @override
  Future<Result<String>> uploadAttachment(
    String localPath,
    String mimeType,
    String checksum, {
    void Function(double progress)? onProgress,
    bool Function()? isCancelled,
  }) async {
    if (_driveApi == null || _attachmentsFolderId == null) {
      return const Error(SyncFailure('Drive API not initialized'));
    }
    try {
      if (isCancelled?.call() == true) {
        return const Error(SyncFailure('Upload cancelled by user'));
      }

      final escapedFolder = _escapeQuery(_attachmentsFolderId!);
      final escapedChecksum = _escapeQuery(checksum);

      // 1. Check if an attachment with this checksum already exists
      final q =
          "'$escapedFolder' in parents and appProperties has { key='checksum' and value='$escapedChecksum' } and trashed = false";
      final fileList = await _driveApi!.files.list(
        q: q,
        spaces: 'drive',
        pageSize: 1,
        $fields: 'files(id)',
      );
      if (fileList.files != null && fileList.files!.isNotEmpty) {
        final existingId = fileList.files!.first.id;
        if (existingId != null && existingId.isNotEmpty) {
          onProgress?.call(1.0);
          return Success(existingId);
        }
      }

      if (kIsWeb) {
        throw UnsupportedError('Local file upload is not supported on the web');
      }

      final file = io.File(localPath);
      if (!await file.exists()) {
        return const Error(SyncFailure('Local file does not exist'));
      }

      final fileLength = await file.length();
      int bytesSent = 0;
      double lastProgress = -1.0;
      DateTime lastProgressEmit = DateTime.fromMillisecondsSinceEpoch(0);
      onProgress?.call(0.0);

      Stream<List<int>> progressStream() async* {
        await for (final chunk in file.openRead()) {
          if (isCancelled?.call() == true) {
            throw const SyncFailure('Upload cancelled by user');
          }

          yield chunk;

          bytesSent += chunk.length;

          if (fileLength > 0) {
            final progress = (bytesSent / fileLength).clamp(0.0, 1.0);
            final now = DateTime.now();
            if (progress == 1.0 ||
                progress - lastProgress >= 0.01 ||
                now.difference(lastProgressEmit).inMilliseconds >= 100) {
              lastProgress = progress;
              lastProgressEmit = now;
              onProgress?.call(progress);
            }
          }
        }
      }

      final fileName = file.uri.pathSegments.last;
      final effectiveMime =
          mimeType.isEmpty ? 'application/octet-stream' : mimeType;
      final media = drive.Media(
        progressStream(),
        fileLength,
        contentType: effectiveMime,
      );
      final driveFile = drive.File()
        ..name = fileName
        ..mimeType = effectiveMime
        ..parents = [_attachmentsFolderId!]
        ..appProperties = {'checksum': checksum};

      final uploaded = await _driveApi!.files.create(
        driveFile,
        uploadMedia: media,
        $fields: 'id',
      );

      onProgress?.call(1.0);
      return Success(uploaded.id ?? '');
    } catch (e) {
      return Error(_classifyError('Failed to upload attachment', e));
    }
  }

  @override
  Future<Result<void>> downloadAttachment(
    String remoteFileId,
    String destinationPath, {
    int? expectedSize,
    void Function(double progress)? onProgress,
    bool Function()? isCancelled,
  }) async {
    if (_driveApi == null) {
      return const Error(SyncFailure('Drive API not initialized'));
    }
    io.File? file;
    io.IOSink? sink;
    try {
      if (isCancelled?.call() == true) {
        return const Error(
          SyncFailure('Download cancelled by user', isCancelled: true),
        );
      }

      final drive.Media media = await _driveApi!.files.get(
        remoteFileId,
        downloadOptions: drive.DownloadOptions.fullMedia,
      ) as drive.Media;

      if (kIsWeb) {
        throw UnsupportedError(
          'Local file download is not supported on the web',
        );
      }

      file = io.File(destinationPath);
      await file.parent.create(recursive: true);
      sink = file.openWrite();

      final totalBytes = media.length ?? expectedSize ?? 0;
      var bytesReceived = 0;
      double lastProgress = -1.0;
      DateTime lastProgressEmit = DateTime.fromMillisecondsSinceEpoch(0);
      onProgress?.call(0.0);

      await for (final chunk in media.stream) {
        if (isCancelled?.call() == true) {
          throw const SyncFailure(
            'Download cancelled by user',
            isCancelled: true,
          );
        }
        sink.add(chunk);
        bytesReceived += chunk.length;
        if (totalBytes > 0) {
          final progress = (bytesReceived / totalBytes).clamp(0.0, 1.0);
          final now = DateTime.now();
          if (progress == 1.0 ||
              progress - lastProgress >= 0.01 ||
              now.difference(lastProgressEmit).inMilliseconds >= 100) {
            lastProgress = progress;
            lastProgressEmit = now;
            onProgress?.call(progress);
          }
        }
      }

      await sink.flush();
      await sink.close();
      sink = null;
      onProgress?.call(1.0);

      return const Success(null);
    } catch (e) {
      await sink?.close().catchError((_) {});
      if (file != null && await file.exists()) {
        await file.delete().catchError((_) => file!);
      }
      return Error(_classifyError('Failed to download attachment', e));
    }
  }

  @override
  Future<Result<void>> deleteAttachment(String remoteFileId) async {
    if (_driveApi == null) {
      return const Error(SyncFailure('Drive API not initialized'));
    }
    if (remoteFileId.isEmpty) {
      return const Success(null);
    }
    try {
      await _driveApi!.files.delete(remoteFileId);
      return const Success(null);
    } on drive.DetailedApiRequestError catch (e) {
      // Already deleted remotely on another device or manually in Drive.
      if (e.status == 404) {
        return const Success(null);
      }
      return Error(_classifyError('Failed to delete attachment', e));
    } catch (e) {
      return Error(_classifyError('Failed to delete attachment', e));
    }
  }

  @override
  Future<Result<void>> uploadChanges(
    String batchId,
    Map<String, dynamic> payload,
  ) async {
    if (_driveApi == null || _syncFolderId == null) {
      return const Error(SyncFailure('Drive API not initialized'));
    }
    try {
      final escapedFolder = _escapeQuery(_syncFolderId!);
      final escapedBatchId = _escapeQuery(batchId);

      // Idempotency check: see if batch already exists
      final q =
          "'$escapedFolder' in parents and appProperties has { key='batchId' and value='$escapedBatchId' } and trashed = false";
      final fileList = await _driveApi!.files.list(
        q: q,
        spaces: 'drive',
        pageSize: 1,
        $fields: 'files(id)',
      );
      if (fileList.files != null && fileList.files!.isNotEmpty) {
        _uploadedBatchIds.add(batchId);
        return const Success(null);
      }

      final content = jsonEncode(payload);
      final bytes = utf8.encode(content);
      final stream = Stream.value(bytes);
      final media = drive.Media(
        stream,
        bytes.length,
        contentType: 'application/json',
      );

      final driveFile = drive.File()
        ..name = 'batch_$batchId.json'
        ..mimeType = 'application/json'
        ..parents = [_syncFolderId!]
        ..appProperties = {'batchId': batchId};

      await _driveApi!.files.create(
        driveFile,
        uploadMedia: media,
        $fields: 'id',
      );
      _uploadedBatchIds.add(batchId);
      return const Success(null);
    } catch (e) {
      return Error(_classifyError('Failed to upload batch changes', e));
    }
  }

  @override
  Future<Result<String>> getStartPageToken() async {
    if (_driveApi == null) {
      return const Error(SyncFailure('Drive API not initialized'));
    }
    try {
      final res = await _driveApi!.changes.getStartPageToken(
        supportsAllDrives: false,
      );
      if (res.startPageToken == null) {
        return const Error(SyncFailure('Start page token was null'));
      }
      return Success(res.startPageToken!);
    } catch (e) {
      return Error(_classifyError('Failed to get start page token', e));
    }
  }

  Future<void> _appendBatchFileChanges({
    required String fileId,
    required String batchId,
    required List<Map<String, dynamic>> destination,
  }) async {
    final drive.Media media = await _driveApi!.files.get(
      fileId,
      downloadOptions: drive.DownloadOptions.fullMedia,
    ) as drive.Media;

    final contentBytes = await media.stream.fold<List<int>>(
      [],
      (previous, element) => previous..addAll(element),
    );
    final contentString = utf8.decode(contentBytes);
    final data = jsonDecode(contentString) as Map<String, dynamic>;
    final deviceId = data['deviceId'] as String?;

    final changesData = data['changes'] as List<dynamic>? ?? [];
    for (final changeItem in changesData) {
      if (changeItem is Map) {
        final normalized = Map<String, dynamic>.from(changeItem);
        normalized['batchId'] = batchId;
        if (deviceId != null) {
          normalized['deviceId'] = deviceId;
        }
        destination.add(normalized);
      }
    }
  }

  @override
  Future<Result<SyncDownloadResult>> downloadHistoricalBatches(
    String? cursor,
  ) async {
    if (_driveApi == null || _syncFolderId == null) {
      return const Error(SyncFailure('Drive API not initialized'));
    }
    try {
      final escapedFolder = _escapeQuery(_syncFolderId!);
      final q =
          "'$escapedFolder' in parents and name contains 'batch_' and trashed = false";
      final fileList = await _driveApi!.files.list(
        q: q,
        spaces: 'drive',
        pageSize: 100,
        pageToken: cursor,
        orderBy: 'createdTime',
        $fields: 'nextPageToken, files(id, name, appProperties)',
      );

      final results = <Map<String, dynamic>>[];
      if (fileList.files != null) {
        for (final file in fileList.files!) {
          final name = file.name ?? '';
          if (!name.startsWith('batch_') || !name.endsWith('.json')) {
            continue;
          }
          final batchId = file.appProperties?['batchId'] ??
              name.substring('batch_'.length, name.length - '.json'.length);
          if (_uploadedBatchIds.contains(batchId) || file.id == null) {
            continue;
          }
          await _appendBatchFileChanges(
            fileId: file.id!,
            batchId: batchId,
            destination: results,
          );
        }
      }

      final nextCursor = fileList.nextPageToken;
      final hasMore = nextCursor != null;

      return Success(
        SyncDownloadResult(
          changes: results,
          nextCursor: nextCursor,
          hasMore: hasMore,
        ),
      );
    } catch (e) {
      return Error(_classifyError('Failed to download historical batches', e));
    }
  }

  @override
  Future<Result<SyncDownloadResult>> downloadChanges(
    String? cursor,
  ) async {
    if (_driveApi == null || _syncFolderId == null) {
      return const Error(SyncFailure('Drive API not initialized'));
    }
    try {
      final String pageToken = cursor ??
          await _driveApi!.changes
              .getStartPageToken()
              .then((r) => r.startPageToken ?? '');
      if (pageToken.isEmpty) {
        return const Error(SyncFailure('Could not obtain start page token'));
      }

      final results = <Map<String, dynamic>>[];
      final changeList = await _driveApi!.changes.list(
        pageToken,
        spaces: 'drive',
        includeRemoved: false,
        includeItemsFromAllDrives: false,
        supportsAllDrives: false,
        includeCorpusRemovals: false,
        $fields:
            'nextPageToken, newStartPageToken, changes(fileId, file(name, parents, trashed, appProperties))',
      );

      if (changeList.changes != null) {
        for (final change in changeList.changes!) {
          final file = change.file;
          if (file == null || file.trashed == true) continue;

          final name = file.name ?? '';
          if (file.parents != null &&
              file.parents!.contains(_syncFolderId) &&
              name.startsWith('batch_') &&
              name.endsWith('.json')) {
            final batchId = file.appProperties?['batchId'] ??
                name.substring('batch_'.length, name.length - '.json'.length);
            if (_uploadedBatchIds.contains(batchId) || change.fileId == null) {
              continue;
            }
            await _appendBatchFileChanges(
              fileId: change.fileId!,
              batchId: batchId,
              destination: results,
            );
          }
        }
      }

      final nextCursor =
          changeList.nextPageToken ?? changeList.newStartPageToken;
      final hasMore = changeList.nextPageToken != null;

      return Success(
        SyncDownloadResult(
          changes: results,
          nextCursor: nextCursor,
          hasMore: hasMore,
        ),
      );
    } catch (e) {
      return Error(_classifyError('Failed to download changes', e));
    }
  }

  /// Returns true if the remote `Ketion/Database` folder contains at least one
  /// sync batch file (`batch_*.json`). Used to detect a wiped/clean Drive.
  Future<Result<bool>> hasAnyRemoteBatches() async {
    if (_driveApi == null || _syncFolderId == null) {
      return const Error(SyncFailure('Drive API not initialized'));
    }
    try {
      final escapedFolder = _escapeQuery(_syncFolderId!);
      final q =
          "'$escapedFolder' in parents and name contains 'batch_' and trashed = false";
      final fileList = await _driveApi!.files.list(
        q: q,
        spaces: 'drive',
        pageSize: 10,
        $fields: 'files(id, name)',
      );
      final hasBatch = (fileList.files ?? []).any((file) {
        final name = file.name ?? '';
        return name.startsWith('batch_') && name.endsWith('.json');
      });
      return Success(hasBatch);
    } catch (e) {
      return Error(_classifyError('Failed to inspect Drive workspace', e));
    }
  }

  @override
  Future<Result<Map<String, dynamic>>> getAvailableStorage() async {
    if (_driveApi == null) {
      return const Error(SyncFailure('Drive API not initialized'));
    }
    try {
      final about = await _driveApi!.about.get($fields: 'storageQuota');
      final quota = about.storageQuota;
      return Success({
        'limit': quota?.limit,
        'usage': quota?.usage,
        'usageInDrive': quota?.usageInDrive,
      });
    } catch (e) {
      return Error(_classifyError('Failed to fetch storage info', e));
    }
  }

  void dispose() {
    _authClient?.close();
    _authClient = null;
    _driveApi = null;
  }
}

import 'dart:io' as io;
import 'package:flutter/foundation.dart';
import 'package:googleapis/drive/v3.dart' as drive;
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import '../../../../core/utils/result.dart';
import '../../../auth/domain/services/auth_service.dart';
import '../../../sync/data/utils/drive_constants.dart';

class _BearerClient extends http.BaseClient {
  final String _accessToken;
  final http.Client _inner = http.Client();

  _BearerClient(this._accessToken);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    request.headers['Authorization'] = 'Bearer $_accessToken';
    return _inner.send(request);
  }

  @override
  void close() {
    _inner.close();
  }
}

class PublishDriveHelper {
  final AuthService _authService;
  static const String _publishedMediaFolder = 'PublishedMedia';

  PublishDriveHelper(this._authService);

  Future<drive.DriveApi> _createDriveApi() async {
    final tokenResult =
        await _authService.getAccessToken(DriveConstants.oauthScopes);
    final token = switch (tokenResult) {
      Success(:final value) => value,
      Error(:final failure) => throw StateError(
          'Google Drive sign-in is required for large-file fallback: ${failure.message}',
        ),
    };
    final client = _BearerClient(token);
    return drive.DriveApi(client);
  }

  Future<String> _getOrCreateFolder(
    drive.DriveApi api,
    String name,
    String parentId,
  ) async {
    final escapedName = name.replaceAll("'", r"\'");
    final q =
        "name = '$escapedName' and mimeType = 'application/vnd.google-apps.folder' and '$parentId' in parents and trashed = false";
    final existing = await api.files.list(
      q: q,
      spaces: 'drive',
      pageSize: 1,
      $fields: 'files(id)',
    );
    final id = existing.files?.firstOrNull?.id;
    if (id != null && id.isNotEmpty) return id;

    final created = await api.files.create(
      drive.File()
        ..name = name
        ..mimeType = 'application/vnd.google-apps.folder'
        ..parents = [parentId],
      $fields: 'id',
    );
    return created.id!;
  }

  /// Ensures [localPath] is uploaded to Google Drive (reusing [existingDriveFileId]
  /// if already synced) and marks it readable by anyone with the link.
  Future<String> ensurePublicOnDrive({
    String? existingDriveFileId,
    required String localPath,
    required String fileName,
    required String mimeType,
    required String checksumSha256,
    void Function(double progress)? onProgress,
  }) async {
    final api = await _createDriveApi();
    try {
      String? fileId = existingDriveFileId;
      if (fileId == null || fileId.isEmpty) {
        if (kIsWeb) {
          throw UnsupportedError('Drive fallback upload is not supported on web');
        }
        final file = io.File(localPath);
        if (!await file.exists()) {
          throw StateError('Local file not found for Drive fallback: $fileName');
        }
        final rootId = await _getOrCreateFolder(
          api,
          DriveConstants.rootFolder,
          'root',
        );
        final mediaFolderId = await _getOrCreateFolder(
          api,
          _publishedMediaFolder,
          rootId,
        );

        final fileLength = await file.length();
        var sent = 0;
        var last = -1.0;
        Stream<List<int>> progressStream() async* {
          await for (final chunk in file.openRead()) {
            yield chunk;
            sent += chunk.length;
            if (fileLength > 0) {
              final progress = (sent / fileLength).clamp(0.0, 1.0);
              if (progress == 1.0 || progress - last >= 0.02) {
                last = progress;
                onProgress?.call(progress);
              }
            }
          }
        }

        final effectiveName =
            fileName.isNotEmpty ? fileName : p.basename(localPath);
        final effectiveMime =
            mimeType.isEmpty ? 'application/octet-stream' : mimeType;
        final created = await api.files.create(
          drive.File()
            ..name = effectiveName
            ..mimeType = effectiveMime
            ..parents = [mediaFolderId]
            ..appProperties = {'checksum': checksumSha256},
          uploadMedia: drive.Media(
            progressStream(),
            fileLength,
            contentType: effectiveMime,
          ),
          $fields: 'id',
        );
        fileId = created.id;
        if (fileId == null || fileId.isEmpty) {
          throw StateError('Google Drive did not return a file ID');
        }
      }

      await _ensureAnyoneReaderPermission(api, fileId);
      onProgress?.call(1.0);
      return fileId;
    } catch (e) {
      rethrow;
    }
  }

  Future<void> _ensureAnyoneReaderPermission(
    drive.DriveApi api,
    String fileId,
  ) async {
    try {
      final perms = await api.permissions.list(
        fileId,
        $fields: 'permissions(id,type,role)',
      );
      final alreadyPublic = (perms.permissions ?? const []).any(
        (perm) => perm.type == 'anyone' && perm.role == 'reader',
      );
      if (alreadyPublic) return;
    } catch (_) {}

    await api.permissions.create(
      drive.Permission()
        ..type = 'anyone'
        ..role = 'reader',
      fileId,
      $fields: 'id',
    );
  }

  Future<void> revokePublicPermissions(List<String> driveFileIds) async {
    if (driveFileIds.isEmpty) return;
    final signedIn = await _authService.isSignedIn();
    if (!signedIn) return;

    drive.DriveApi? api;
    try {
      api = await _createDriveApi();
    } catch (_) {
      return;
    }

    for (final fileId in driveFileIds) {
      if (fileId.isEmpty) continue;
      try {
        final perms = await api.permissions.list(
          fileId,
          $fields: 'permissions(id,type)',
        );
        for (final perm in perms.permissions ?? const <drive.Permission>[]) {
          final permId = perm.id;
          if (perm.type == 'anyone' && permId != null) {
            await api.permissions.delete(fileId, permId);
          }
        }
      } catch (_) {}
    }
  }
}

import 'dart:io' as io;
import 'package:flutter/foundation.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/entities/attachment.dart';
import '../../domain/entities/attachment_upload_status.dart';
import '../../domain/repositories/attachment_repository.dart';
import '../../domain/services/attachment_sync_service.dart';
import '../../presentation/providers/attachment_provider.dart';
import 'attachment_storage_service.dart';
import '../../../sync/domain/providers/sync_provider.dart';
import '../../../sync/presentation/providers/sync_providers.dart';
import '../repositories/attachment_repository_impl.dart';

class AttachmentSyncServiceImpl implements AttachmentSyncService {
  final AttachmentRepository _repository;
  final SyncProvider _syncProvider;
  final AttachmentStorageService _storageService;
  final Set<String> _cancelledIds = {};
  final Map<String, void Function(double progress)> _progressListeners = {};
  final void Function(String id, double? progress)? _onProgressChanged;
  final void Function(String id)? _onStatusChanged;
  final void Function(int done, int total)? _onBatchProgress;
  final void Function(String id, String label, double? progress, int done, int total)?
      _onBatchFileProgress;
  bool lastSyncUploadedAny = false;
  int _batchDone = 0;
  int _batchTotal = 0;

  AttachmentSyncServiceImpl(
    this._repository,
    this._syncProvider,
    this._storageService, {
    void Function(String id, double? progress)? onProgressChanged,
    void Function(String id)? onStatusChanged,
    void Function(int done, int total)? onBatchProgress,
    void Function(String id, String label, double? progress, int done, int total)?
        onBatchFileProgress,
  })  : _onProgressChanged = onProgressChanged,
        _onStatusChanged = onStatusChanged,
        _onBatchProgress = onBatchProgress,
        _onBatchFileProgress = onBatchFileProgress;

  void setProgressListener(String attachmentId, void Function(double progress) listener) {
    _progressListeners[attachmentId] = listener;
  }

  void removeProgressListener(String attachmentId) {
    _progressListeners.remove(attachmentId);
  }

  @override
  Future<void> uploadAttachment(Attachment attachment) async {
    if (attachment.localPath == null || attachment.checksumSha256 == null) {
      return;
    }

    final id = attachment.id;
    final label = _uploadLabelForMime(attachment.mimeType);
    _cancelledIds.remove(id);

    _onProgressChanged?.call(id, 0);
    _onBatchFileProgress?.call(id, label, 0, _batchDone, _batchTotal);

    await _repository.updateAttachmentSyncStatus(
      id,
      AttachmentUploadStatus.uploading.value,
    );

    _onStatusChanged?.call(id);

    try {
      final absolutePath = await _repository.resolveAttachmentPath(attachment);

      final result = await _syncProvider.uploadAttachment(
        absolutePath,
        attachment.mimeType,
        attachment.checksumSha256!,
        onProgress: (progress) {
          _progressListeners[id]?.call(progress);
          _onProgressChanged?.call(id, progress);
          _onBatchFileProgress?.call(
            id,
            label,
            progress,
            _batchDone,
            _batchTotal,
          );
        },
        isCancelled: () => _cancelledIds.contains(id),
      );

      if (_cancelledIds.remove(id)) {
        await _repository.updateAttachmentSyncStatus(
          id,
          AttachmentUploadStatus.cancelled.value,
        );
        return;
      }

      await result.fold(
        (driveFileId) async {
          lastSyncUploadedAny = true;
          await _repository.updateAttachmentSyncStatus(
            id,
            AttachmentUploadStatus.uploaded.value,
            driveFileId: driveFileId,
          );
        },
        (failure) async {
          await _repository.updateAttachmentSyncStatus(
            id,
            AttachmentUploadStatus.failed.value,
          );
        },
      );
    } catch (e) {
      final wasCancelled = _cancelledIds.remove(id);

      await _repository.updateAttachmentSyncStatus(
        id,
        wasCancelled
            ? AttachmentUploadStatus.cancelled.value
            : AttachmentUploadStatus.failed.value,
      );

      if (!wasCancelled) rethrow;
    } finally {
      _cancelledIds.remove(id);
      _onProgressChanged?.call(id, null);
      _onBatchFileProgress?.call(id, label, null, _batchDone, _batchTotal);
      _onStatusChanged?.call(id);
    }
  }

  String _uploadLabelForMime(String mimeType) {
    final lower = mimeType.toLowerCase();
    if (lower.startsWith('video/')) return 'Uploading video';
    if (lower.startsWith('image/')) return 'Uploading image';
    if (lower.startsWith('audio/')) return 'Uploading audio';
    if (lower == 'application/pdf') return 'Uploading PDF';
    return 'Uploading file';
  }

  String _extensionForMimeType(String mimeType) {
    final normalized = mimeType.toLowerCase().split(';').first.trim();
    switch (normalized) {
      case 'image/jpeg':
      case 'image/jpg':
        return 'jpg';
      case 'image/png':
        return 'png';
      case 'image/webp':
        return 'webp';
      case 'image/gif':
        return 'gif';
      case 'video/mp4':
        return 'mp4';
      case 'video/quicktime':
        return 'mov';
      case 'audio/mpeg':
        return 'mp3';
      case 'audio/mp4':
      case 'audio/x-m4a':
        return 'm4a';
      case 'audio/wav':
        return 'wav';
      case 'application/pdf':
        return 'pdf';
      case 'text/plain':
        return 'txt';
      case 'text/markdown':
        return 'md';
      default:
        return '';
    }
  }

  @override
  Future<void> downloadAttachment(Attachment attachment) async {
    if (attachment.driveFileId == null) return;

    if (kIsWeb) {
      throw UnsupportedError(
        'Local attachment download is not supported on the web',
      );
    }

    final ext = _extensionForMimeType(attachment.mimeType);
    final fileName =
        ext.isNotEmpty ? '${attachment.id}_download.$ext' : '${attachment.id}_download';

    // We need a temp directory
    final tempDir = io.Directory.systemTemp;
    final tempFile = io.File('${tempDir.path}/$fileName');

    final result = await _syncProvider.downloadAttachment(
      attachment.driveFileId!,
      tempFile.path,
    );

    await result.fold(
      (_) async {
        final platformFile = PlatformFile(
          name: fileName,
          size: await tempFile.length(),
          path: tempFile.path,
        );

        // Save exact downloaded bytes without re-compression or duplicate thumbnails so SHA-256 matches.
        final saveResult = await _storageService.saveAttachment(
          platformFile,
          generateThumbnail: false,
          compressImage: false,
        );
        final localPath = saveResult.$1;
        final downloadedHash = saveResult.$3;

        if (attachment.checksumSha256 != null &&
            downloadedHash != attachment.checksumSha256) {
          // Checksum mismatch, delete from storage
          await _storageService.deleteFile(localPath);
          if (saveResult.$2 != null) {
            await _storageService.deleteFile(saveResult.$2!);
          }
          if (await tempFile.exists()) {
            await tempFile.delete();
          }
          await _repository.updateAttachmentSyncStatus(
            attachment.id,
            AttachmentUploadStatus.failed.value,
          );
          _onStatusChanged?.call(attachment.id);
          return;
        }

        // Clean up temp file
        if (await tempFile.exists()) {
          await tempFile.delete();
        }

        // Update repository
        await _repository.updateAttachmentSyncStatus(
          attachment.id,
          AttachmentUploadStatus.uploaded.value,
          localPath: localPath,
        );
        _onStatusChanged?.call(attachment.id);
      },
      (failure) async {
        // Handle error
        await _repository.updateAttachmentSyncStatus(
          attachment.id,
          AttachmentUploadStatus.failed.value,
        );
        if (await tempFile.exists()) {
          await tempFile.delete();
        }
        _onStatusChanged?.call(attachment.id);
      },
    );
  }

  @override
  Future<void> cancelSync(String attachmentId) async {
    _cancelledIds.add(attachmentId);
  }

  @override
  Future<void> syncPendingAttachments() async {
    lastSyncUploadedAny = false;
    try {
      await _repository.reconcileDeletedBlockAttachments();
    } catch (_) {}

    final pendingUploads = await _repository.getPendingUploads();
    final pendingDownloads = await _repository.getPendingDownloads();
    final pendingDeletions = await _repository.getPendingRemoteDeletions();
    final total =
        pendingUploads.length + pendingDownloads.length + pendingDeletions.length;
    var done = 0;
    _batchDone = 0;
    _batchTotal = total;

    if (total > 0) {
      _onBatchProgress?.call(0, total);
    }

    try {
      for (final attachment in pendingUploads) {
        try {
          await uploadAttachment(attachment);
        } catch (e) {
          // Log or handle individual upload failure, continue with others
        } finally {
          done++;
          _batchDone = done;
          _onBatchProgress?.call(done, total);
        }
      }

      for (final attachment in pendingDownloads) {
        try {
          await downloadAttachment(attachment);
        } catch (e) {
          // Log or handle individual download failure, continue with others
        } finally {
          done++;
          _batchDone = done;
          _onBatchProgress?.call(done, total);
        }
      }

      for (final attachment in pendingDeletions) {
        try {
          final driveFileId = attachment.driveFileId;
          if (driveFileId != null && driveFileId.isNotEmpty) {
            final res = await _syncProvider.deleteAttachment(driveFileId);
            if (res.isSuccess) {
              await _repository.clearDriveFileId(attachment.id);
            }
          }
        } catch (e) {
          // Keep driveFileId so the next sync retries remote deletion.
        } finally {
          done++;
          _batchDone = done;
          _onBatchProgress?.call(done, total);
        }
      }
    } finally {
      _batchDone = 0;
      _batchTotal = 0;
    }
  }
}

final attachmentSyncServiceProvider = Provider<AttachmentSyncService>((ref) {
  final repository = ref.watch(attachmentRepositoryProvider);
  final syncProvider = ref.watch(syncProviderInterfaceProvider);
  final storageService = ref.watch(attachmentStorageServiceProvider);

  return AttachmentSyncServiceImpl(
    repository,
    syncProvider,
    storageService,
    onProgressChanged: (id, progress) {
      ref.read(attachmentUploadProgressProvider(id).notifier).state = progress;
    },
    onBatchFileProgress: (id, label, progress, done, total) {
      final current = Map<String, ActiveAttachmentUpload>.from(
        ref.read(activeAttachmentUploadsProvider),
      );
      if (progress == null) {
        current.remove(id);
      } else {
        current[id] = ActiveAttachmentUpload(
          id: id,
          label: label,
          progress: progress,
        );
      }
      ref.read(activeAttachmentUploadsProvider.notifier).state = current;
    },
    onStatusChanged: (id) {
      ref.invalidate(attachmentProvider(id));
    },
  );
});

import 'package:ketion/core/errors/failures.dart';
import 'package:ketion/core/utils/result.dart';
import 'package:ketion/features/media/data/services/attachment_sync_service_impl.dart';
import 'package:ketion/features/media/domain/services/attachment_sync_service.dart';
import 'package:ketion/features/sync/domain/repositories/sync_engine_repository.dart';

class SyncNowUseCase {
  final SyncEngineRepository repository;
  final AttachmentSyncService attachmentSyncService;
  final void Function(double progress, String message)? onProgress;
  final Future<void> Function()? onCleanupOrphans;
  final void Function()? onDataSynced;
  final bool Function()? isCancelRequested;

  SyncNowUseCase(
    this.repository,
    this.attachmentSyncService, {
    this.onProgress,
    this.onCleanupOrphans,
    this.onDataSynced,
    this.isCancelRequested,
  });

  void cancelActiveTransfers() {
    if (attachmentSyncService is AttachmentSyncServiceImpl) {
      (attachmentSyncService as AttachmentSyncServiceImpl).cancelAll();
    }
  }

  bool get _cancelled => isCancelRequested?.call() == true;

  Future<Result<void>> call() async {
    final result = await repository.syncNow();
    if (result is Success) {
      if (_cancelled) {
        return const Error(
          SyncFailure('Sync cancelled by user', isCancelled: true),
        );
      }

      // Refresh UI providers immediately so synced notes appear on Home/Notes
      // showing live download progress while remote media transfers finish.
      onDataSynced?.call();

      onProgress?.call(0.86, 'Syncing attachments...');
      await attachmentSyncService.syncPendingAttachments();

      if (_cancelled) {
        onDataSynced?.call();
        return const Error(
          SyncFailure('Sync cancelled by user', isCancelled: true),
        );
      }

      // Remove physical files orphaned by remote deletions or legacy thumbnails.
      try {
        await onCleanupOrphans?.call();
      } catch (_) {}

      final impl = attachmentSyncService is AttachmentSyncServiceImpl
          ? attachmentSyncService as AttachmentSyncServiceImpl
          : null;

      // Do not report sync success until every remote attachment is saved locally.
      if (impl != null && impl.lastFailedDownloads > 0) {
        onDataSynced?.call();
        final count = impl.lastFailedDownloads;
        final detail = impl.lastDownloadError;
        return Error(
          SyncFailure(
            detail != null && detail.isNotEmpty
                ? 'Failed to download $count attachment(s): $detail'
                : 'Failed to download $count attachment(s). Please retry sync.',
          ),
        );
      }

      // Push newly assigned driveFileIds in the same sync cycle so other
      // devices can download uploaded attachments without waiting for another sync.
      if (impl != null && impl.lastSyncUploadedAny) {
        if (_cancelled) {
          onDataSynced?.call();
          return const Error(
            SyncFailure('Sync cancelled by user', isCancelled: true),
          );
        }
        onProgress?.call(0.98, 'Finalizing attachment metadata...');
        final followUp = await repository.syncNow();
        onDataSynced?.call();
        if (followUp is Success) {
          onProgress?.call(1.0, 'Sync complete');
        }
        return followUp;
      }

      onDataSynced?.call();
      onProgress?.call(1.0, 'Sync complete');
    }
    return result;
  }
}

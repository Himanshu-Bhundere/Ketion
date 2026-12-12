import 'package:ketion/core/utils/result.dart';
import 'package:ketion/features/media/data/services/attachment_sync_service_impl.dart';
import 'package:ketion/features/media/domain/services/attachment_sync_service.dart';
import 'package:ketion/features/sync/domain/repositories/sync_engine_repository.dart';

class SyncNowUseCase {
  final SyncEngineRepository repository;
  final AttachmentSyncService attachmentSyncService;
  final void Function(double progress, String message)? onProgress;
  final Future<void> Function()? onCleanupOrphans;

  SyncNowUseCase(
    this.repository,
    this.attachmentSyncService, {
    this.onProgress,
    this.onCleanupOrphans,
  });

  Future<Result<void>> call() async {
    final result = await repository.syncNow();
    if (result is Success) {
      onProgress?.call(0.86, 'Syncing attachments...');
      await attachmentSyncService.syncPendingAttachments();

      // Remove physical files orphaned by remote deletions or legacy thumbnails.
      try {
        await onCleanupOrphans?.call();
      } catch (_) {}

      // Push newly assigned driveFileIds in the same sync cycle so other
      // devices can download uploaded attachments without waiting for another sync.
      if (attachmentSyncService is AttachmentSyncServiceImpl &&
          (attachmentSyncService as AttachmentSyncServiceImpl)
              .lastSyncUploadedAny) {
        onProgress?.call(0.98, 'Finalizing attachment metadata...');
        final followUp = await repository.syncNow();
        if (followUp is Success) {
          onProgress?.call(1.0, 'Sync complete');
        }
        return followUp;
      }

      onProgress?.call(1.0, 'Sync complete');
    }
    return result;
  }
}

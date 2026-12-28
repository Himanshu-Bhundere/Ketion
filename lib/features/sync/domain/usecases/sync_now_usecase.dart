import 'package:ketion/core/utils/result.dart';
import 'package:ketion/features/media/data/services/attachment_sync_service_impl.dart';
import 'package:ketion/features/media/domain/services/attachment_sync_service.dart';
import 'package:ketion/features/sync/domain/repositories/sync_engine_repository.dart';

class SyncNowUseCase {
  final SyncEngineRepository repository;
  final AttachmentSyncService attachmentSyncService;

  SyncNowUseCase(
    this.repository,
    this.attachmentSyncService,
  );

  Future<Result<void>> call() async {
    final result = await repository.syncNow();
    if (result is Success) {
      // Sync attachments after metadata sync succeeds
      await attachmentSyncService.syncPendingAttachments();

      // Push newly assigned driveFileIds in the same sync cycle so other
      // devices can download uploaded attachments without waiting for another sync.
      if (attachmentSyncService is AttachmentSyncServiceImpl &&
          (attachmentSyncService as AttachmentSyncServiceImpl)
              .lastSyncUploadedAny) {
        return await repository.syncNow();
      }
    }
    return result;
  }
}

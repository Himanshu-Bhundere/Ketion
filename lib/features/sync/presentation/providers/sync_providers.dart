import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:ketion/core/database/app_database.dart';
import 'package:ketion/core/services/background_sync_scheduler.dart';
import 'package:ketion/core/services/background_sync_scheduler_factory.dart';
import 'package:ketion/core/services/connectivity_service.dart';
import 'package:ketion/core/services/connectivity_service_impl.dart';
import 'package:ketion/features/auth/presentation/providers/auth_providers.dart';
import 'package:ketion/features/collections/presentation/providers/collection_providers.dart';
import 'package:ketion/features/media/data/repositories/attachment_repository_impl.dart';
import 'package:ketion/features/media/data/services/attachment_storage_service.dart';
import 'package:ketion/features/media/data/services/attachment_sync_service_impl.dart';
import 'package:ketion/features/media/presentation/providers/attachment_provider.dart';
import 'package:ketion/features/pages/presentation/providers/page_providers.dart';
import 'package:ketion/features/settings/presentation/providers/settings_providers.dart';
import 'package:ketion/features/tags/presentation/providers/tag_providers.dart';
import 'package:ketion/features/sync/data/providers/google_drive_sync_provider.dart';
import 'package:ketion/features/sync/data/repositories/sync_engine_repository_impl.dart';
import 'package:ketion/features/sync/data/repositories/sync_queue_repository_impl.dart';
import 'package:ketion/features/sync/data/repositories/sync_state_repository_impl.dart';
import 'package:ketion/features/sync/data/utils/conflict_resolver.dart';
import 'package:ketion/features/sync/data/utils/sync_entity_applier.dart';
import 'package:ketion/features/sync/domain/entities/sync_queue_item.dart';
import 'package:ketion/features/sync/domain/providers/sync_provider.dart';
import 'package:ketion/features/sync/domain/repositories/sync_engine_repository.dart';
import 'package:ketion/features/sync/domain/repositories/sync_queue_repository.dart';
import 'package:ketion/features/sync/domain/repositories/sync_state_repository.dart';
import 'package:ketion/features/sync/domain/services/sync_scheduler.dart';
import 'package:ketion/features/sync/domain/usecases/enqueue_sync_usecase.dart';
import 'package:ketion/features/sync/domain/usecases/sync_now_usecase.dart';
import 'package:ketion/features/sync/domain/utils/sync_mutex.dart';

export 'package:ketion/features/sync/domain/services/sync_scheduler.dart';
export 'package:ketion/features/sync/domain/utils/sync_mutex.dart';
export 'package:ketion/features/sync/presentation/controllers/sync_controller.dart';

class SyncProgressSnapshot {
  final double progress;
  final String message;

  const SyncProgressSnapshot({
    required this.progress,
    required this.message,
  });

  int get percentage => (progress.clamp(0.0, 1.0) * 100).round();
}

final syncProgressProvider = StateProvider<SyncProgressSnapshot?>((ref) => null);

final connectivityServiceProvider = Provider<ConnectivityService>((ref) {
  return ConnectivityServiceImpl();
});

final syncProviderInterfaceProvider = Provider<SyncProvider>((ref) {
  final provider = GoogleDriveSyncProvider();
  ref.onDispose(provider.dispose);
  return provider;
});

final syncQueueRepositoryProvider = Provider<SyncQueueRepository>((ref) {
  final db = ref.watch(appDatabaseProvider);
  return SyncQueueRepositoryImpl(db);
});

final syncStateRepositoryProvider = Provider<SyncStateRepository>((ref) {
  final db = ref.watch(appDatabaseProvider);
  return SyncStateRepositoryImpl(db);
});

final pendingSyncCountProvider = StreamProvider<int>((ref) {
  final db = ref.watch(appDatabaseProvider);
  final query = db.select(db.syncQueue)
    ..where(
      (tbl) => tbl.status.isIn([
        SyncQueueItemStatus.pending.name,
        SyncQueueItemStatus.waiting.name,
        SyncQueueItemStatus.processing.name,
        SyncQueueItemStatus.failed.name,
      ]),
    );
  return query.watch().map((rows) => rows.length);
});

final syncEngineRepositoryProvider = Provider<SyncEngineRepository>((ref) {
  final db = ref.watch(appDatabaseProvider);
  final syncProvider = ref.watch(syncProviderInterfaceProvider);
  final authService = ref.watch(authServiceProvider);
  final queueRepo = ref.watch(syncQueueRepositoryProvider);
  final stateRepo = ref.watch(syncStateRepositoryProvider);
  final conflictResolver = ConflictResolver(db);
  final entityApplier = SyncEntityApplier(db);
  return SyncEngineRepositoryImpl(
    syncProvider: syncProvider,
    authService: authService,
    queueRepository: queueRepo,
    stateRepository: stateRepo,
    conflictResolver: conflictResolver,
    entityApplier: entityApplier,
    db: db,
    isCancelRequested: () => ref.read(syncMutexProvider).isCancelRequested,
    onProgress: (progress, message) {
      ref.read(syncProgressProvider.notifier).state = SyncProgressSnapshot(
        progress: progress,
        message: message,
      );
    },
  );
});

final syncNowUseCaseProvider = Provider<SyncNowUseCase>((ref) {
  final engineRepo = ref.watch(syncEngineRepositoryProvider);
  final attachmentRepo = ref.watch(attachmentRepositoryProvider);
  final syncProvider = ref.watch(syncProviderInterfaceProvider);
  final storageService = ref.watch(attachmentStorageServiceProvider);
  final attachmentSyncService = AttachmentSyncServiceImpl(
    attachmentRepo,
    syncProvider,
    storageService,
    onProgressChanged: (id, progress) {
      ref.read(attachmentUploadProgressProvider(id).notifier).state = progress;
    },
    onDownloadProgressChanged: (id, progress) {
      ref.read(attachmentDownloadProgressProvider(id).notifier).state =
          progress;
    },
    onBatchFileProgress: (
      id,
      label,
      progress,
      done,
      total, {
      bool isDownload = false,
    }) {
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
          isDownload: isDownload,
        );
      }
      ref.read(activeAttachmentUploadsProvider.notifier).state = current;

      if (progress != null && total > 0) {
        final combined = (done + progress.clamp(0.0, 1.0)) / total;
        final pct = (progress.clamp(0.0, 1.0) * 100).round();
        ref.read(syncProgressProvider.notifier).state = SyncProgressSnapshot(
          progress: 0.85 + (0.12 * combined.clamp(0.0, 1.0)),
          message: '$label (${done + 1}/$total) • $pct%',
        );
      }
    },
    onStatusChanged: (id) {
      ref.invalidate(attachmentProvider(id));
    },
    onBatchProgress: (done, total) {
      final frac = total > 0 ? done / total : 1.0;
      ref.read(syncProgressProvider.notifier).state = SyncProgressSnapshot(
        progress: 0.85 + (0.12 * frac),
        message: 'Syncing attachments ($done/$total)...',
      );
    },
  );
  return SyncNowUseCase(
    engineRepo,
    attachmentSyncService,
    onProgress: (progress, message) {
      ref.read(syncProgressProvider.notifier).state = SyncProgressSnapshot(
        progress: progress,
        message: message,
      );
    },
    onCleanupOrphans: () => attachmentRepo.garbageCollectOrphanedFiles(),
    isCancelRequested: () => ref.read(syncMutexProvider).isCancelRequested,
    onDataSynced: () {
      ref.invalidate(recentPagesProvider);
      ref.invalidate(allPagesProvider);
      ref.invalidate(favoritePagesProvider);
      ref.invalidate(templatePagesProvider);
      ref.invalidate(deletedPagesProvider);
      ref.invalidate(pageProvider);
      ref.invalidate(collectionsFutureProvider);
      ref.invalidate(pageCollectionsFutureProvider);
      ref.invalidate(tagsFutureProvider);
      ref.invalidate(pageTagsFutureProvider);
      ref.invalidate(attachmentProvider);
      ref.invalidate(attachmentPathProvider);
    },
  );
});

final enqueueSyncUseCaseProvider = Provider<EnqueueSyncUseCase>((ref) {
  final engineRepo = ref.watch(syncEngineRepositoryProvider);
  return EnqueueSyncUseCase(engineRepo);
});

final backgroundSyncSchedulerProvider =
    Provider<BackgroundSyncScheduler>((ref) {
  return getBackgroundSyncScheduler();
});

final syncSchedulerProvider = Provider<SyncScheduler>((ref) {
  final mutex = ref.watch(syncMutexProvider);
  final useCase = ref.watch(syncNowUseCaseProvider);
  final scheduler = ref.watch(backgroundSyncSchedulerProvider);
  final connectivity = ref.watch(connectivityServiceProvider);
  final syncScheduler = SyncScheduler(
    mutex,
    useCase,
    scheduler,
    connectivityService: connectivity,
    canAutoSync: () async {
      final settings = await ref.read(settingsRepositoryProvider).getSettings();
      if (!settings.autoSync || settings.syncFrequency == 'Manual') {
        return false;
      }
      return ref.read(authServiceProvider).isSignedIn();
    },
  );
  ref.onDispose(syncScheduler.dispose);
  return syncScheduler;
});

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:ketion/core/database/app_database.dart';
import 'package:ketion/core/services/background_sync_scheduler.dart';
import 'package:ketion/core/services/background_sync_scheduler_factory.dart';
import 'package:ketion/core/services/connectivity_service.dart';
import 'package:ketion/core/services/connectivity_service_impl.dart';
import 'package:ketion/features/auth/presentation/providers/auth_providers.dart';
import 'package:ketion/features/media/data/services/attachment_sync_service_impl.dart';
import 'package:ketion/features/settings/presentation/providers/settings_providers.dart';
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
  );
});

final syncNowUseCaseProvider = Provider<SyncNowUseCase>((ref) {
  final engineRepo = ref.watch(syncEngineRepositoryProvider);
  final attachmentSyncService = ref.watch(attachmentSyncServiceProvider);
  return SyncNowUseCase(engineRepo, attachmentSyncService);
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

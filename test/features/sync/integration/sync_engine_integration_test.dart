import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:ketion/core/database/app_database.dart';
import 'package:ketion/core/utils/result.dart';
import 'package:ketion/core/errors/failures.dart';
import 'package:ketion/features/auth/domain/services/auth_service.dart';
import 'package:ketion/features/sync/domain/providers/sync_provider.dart';
import 'package:ketion/features/sync/domain/repositories/sync_queue_repository.dart';
import 'package:ketion/features/sync/domain/repositories/sync_state_repository.dart';
import 'package:ketion/features/sync/domain/entities/sync_queue_item.dart';
import 'package:ketion/features/sync/domain/entities/sync_state_entity.dart';
import 'package:ketion/features/sync/data/repositories/sync_engine_repository_impl.dart';
import 'package:ketion/features/sync/data/repositories/sync_queue_repository_impl.dart';
import 'package:ketion/features/sync/data/utils/conflict_resolver.dart';
import 'package:ketion/features/sync/data/utils/sync_entity_applier.dart';
import 'package:ketion/features/settings/domain/repositories/settings_repository.dart';
import 'package:ketion/features/settings/domain/models/app_settings_model.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';

class FakeAuthService implements AuthService {
  int getAccessTokenCalls = 0;
  int forceRefreshCalls = 0;

  @override
  Future<Result<String>> signIn(List<String> scopes) async =>
      const Success('mock_token');
  @override
  Future<Result<String>> getAccessToken(
    List<String> scopes, {
    bool forceRefresh = false,
  }) async {
    getAccessTokenCalls++;
    if (forceRefresh) {
      forceRefreshCalls++;
      return const Success('refreshed_token');
    }
    return const Success('mock_token');
  }

  @override
  Future<Result<void>> signOut() async => const Success(null);
  @override
  Future<bool> isSignedIn() async => true;
  @override
  Future<String?> getAccountEmail() async => 'user@example.com';
}

class FakeSettingsRepository implements SettingsRepository {
  AppSettingsModel _settings = const AppSettingsModel(
    autoSync: true,
    syncFrequency: '15 minutes',
    themeMode: 'system',
  );

  @override
  Future<AppSettingsModel> getSettings() async => _settings;

  @override
  Future<void> updateSettings(AppSettingsModel settings) async {
    _settings = settings;
  }
}

class FakeSyncStateRepository implements SyncStateRepository {
  SyncStateEntity? _state;
  bool returnError = false;

  @override
  Future<Result<SyncStateEntity?>> getSyncState(
    String deviceId,
    String provider,
  ) async {
    if (returnError) return const Error(StorageFailure('error'));
    _state ??= SyncStateEntity(
      deviceId: deviceId,
      provider: provider,
      lastDriveCursor: null,
    );
    return Success(_state);
  }

  @override
  Future<Result<void>> saveSyncState(SyncStateEntity state) async {
    if (returnError) return const Error(StorageFailure('error'));
    _state = state;
    return const Success(null);
  }
}

class FakeSyncProvider implements SyncProvider {
  String? returnToken;
  List<Map<String, dynamic>> returnChanges = [];
  List<Map<String, dynamic>> historicalChanges = [];
  bool useSeparateHistorical = false;
  bool failFirstInitWith401 = false;
  bool crashOnListChanges = false;
  bool crashOnPushBatch = false;
  int pushBatchCallCount = 0;
  int initCallCount = 0;
  final List<String> uploadedBatchIds = [];

  @override
  String get providerId => 'fake_provider';

  @override
  Future<Result<void>> initialize(String accessToken) async {
    initCallCount++;
    if (failFirstInitWith401 && initCallCount == 1) {
      return const Error(
        SyncFailure('Unauthorized', isAuthError: true, statusCode: 401),
      );
    }
    return const Success(null);
  }

  @override
  Future<Result<SyncDownloadResult>> downloadChanges(String? cursor) async {
    if (crashOnListChanges) {
      throw Exception('Simulated crash during listChanges');
    }

    if (useSeparateHistorical) {
      return Success(
        SyncDownloadResult(
          changes: returnChanges,
          nextCursor: cursor ?? 'start_page_token',
          hasMore: false,
        ),
      );
    }

    if (cursor == 'next_cursor') {
      return Success(
        SyncDownloadResult(
          changes: [],
          nextCursor: null,
          hasMore: false,
        ),
      );
    }

    return Success(
      SyncDownloadResult(
        changes: returnChanges,
        nextCursor: returnChanges.isEmpty ? null : 'next_cursor',
        hasMore: returnChanges.isNotEmpty,
      ),
    );
  }

  @override
  Future<Result<String>> getStartPageToken() async {
    return const Success('start_page_token');
  }

  @override
  Future<Result<SyncDownloadResult>> downloadHistoricalBatches(
    String? cursor,
  ) async {
    if (useSeparateHistorical) {
      return Success(
        SyncDownloadResult(
          changes: historicalChanges,
          nextCursor: null,
          hasMore: false,
        ),
      );
    }
    return downloadChanges(cursor);
  }

  @override
  Future<Result<void>> uploadChanges(
    String batchId,
    Map<String, dynamic> payload,
  ) async {
    pushBatchCallCount++;
    uploadedBatchIds.add(batchId);
    if (crashOnPushBatch) {
      throw Exception('Simulated crash during uploadChanges');
    }
    return const Success(null);
  }

  @override
  Future<Result<String>> uploadAttachment(
    String localPath,
    String mimeType,
    String checksum, {
    void Function(double progress)? onProgress,
    bool Function()? isCancelled,
  }) async {
    return const Success('uploaded_id');
  }

  @override
  Future<Result<void>> downloadAttachment(
    String remoteFileId,
    String destinationPath, {
    int? expectedSize,
    void Function(double progress)? onProgress,
    bool Function()? isCancelled,
  }) async {
    return const Success(null);
  }

  @override
  Future<Result<void>> deleteAttachment(String remoteFileId) async {
    return const Success(null);
  }

  @override
  Future<Result<Map<String, dynamic>>> getAvailableStorage() async {
    return const Success({'limit': 1000, 'usage': 500});
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  FlutterSecureStorage.setMockInitialValues({'ketion_device_id': 'device-1'});

  late AppDatabase database;
  late SyncEngineRepositoryImpl syncEngine;
  late SyncQueueRepository syncQueue;
  late FakeSyncStateRepository syncStateRepo;
  late FakeSyncProvider syncProvider;
  late FakeAuthService authService;

  setUp(() {
    database = AppDatabase.forTesting(NativeDatabase.memory());
    syncQueue = SyncQueueRepositoryImpl(database);
    syncStateRepo = FakeSyncStateRepository();
    syncProvider = FakeSyncProvider();
    authService = FakeAuthService();

    syncEngine = SyncEngineRepositoryImpl(
      db: database,
      authService: authService,
      syncProvider: syncProvider,
      stateRepository: syncStateRepo,
      queueRepository: syncQueue,
      conflictResolver: ConflictResolver(database),
      entityApplier: SyncEntityApplier(database),
    );
  });

  tearDown(() async {
    await database.close();
  });

  group('SyncEngine Integration Tests', () {
    test('Pagination crash recovery', () async {
      syncProvider.returnChanges = [
        {
          'batchId': 'batch-1',
          'deviceId': 'device-2',
          'table': 'pages',
          'entityId': 'page-1',
          'operation': 'upsert',
          'version': 1,
          'updatedAt': DateTime.now().toIso8601String(),
          'payload': {
            'id': 'page-1',
            'title': 'Remote Page',
            'version': 1,
            'createdAt': DateTime.now().toIso8601String(),
            'updatedAt': DateTime.now().toIso8601String(),
          },
        }
      ];

      syncProvider.crashOnListChanges = true;

      // First run should crash
      await expectLater(syncEngine.syncNow(), throwsException);

      // Let's verify the db is still intact
      final pages = await database.select(database.pages).get();
      expect(pages.isEmpty, isTrue);

      // Now recover
      syncProvider.crashOnListChanges = false;
      final result = await syncEngine.syncNow();

      expect(result.isSuccess, isTrue);
      final recoveredPages = await database.select(database.pages).get();
      expect(recoveredPages.length, 1);
      expect(recoveredPages.first.title, 'Remote Page');

      // Verify sync state updated
      final stateRes =
          await syncStateRepo.getSyncState('device-1', 'fake_provider');
      final state = stateRes.fold((s) => s, (e) => throw Exception());
      expect(state!.lastDriveCursor, 'next_cursor');
    });

    test('Crash after remote application does not duplicate processing',
        () async {
      syncProvider.returnChanges = [
        {
          'batchId': 'batch-2',
          'deviceId': 'device-2',
          'table': 'pages',
          'entityId': 'page-2',
          'operation': 'upsert',
          'version': 1,
          'updatedAt': DateTime.now().toIso8601String(),
          'payload': {
            'id': 'page-2',
            'title': 'Batch 2',
            'version': 1,
            'createdAt': DateTime.now().toIso8601String(),
            'updatedAt': DateTime.now().toIso8601String(),
          },
        }
      ];

      await syncEngine.syncNow();

      // Try syncing the exact same batch again (late arriving / duplicate)
      final result = await syncEngine.syncNow();
      expect(result.isSuccess, isTrue);

      // Database should still only have 1 page with this ID, and not error out
      final pages = await database.select(database.pages).get();
      expect(pages.length, 1);
    });

    test('Late-arriving batch is ignored if already processed', () async {
      // Simulate processed batch in DB
      await database.into(database.processedBatches).insert(
            ProcessedBatchesCompanion.insert(
              batchId: 'batch-late',
              deviceId: 'device-3',
              processedAt: Value(DateTime.now()),
            ),
          );

      syncProvider.returnChanges = [
        {
          'batchId': 'batch-late',
          'deviceId': 'device-3',
          'table': 'pages',
          'entityId': 'page-late',
          'operation': 'upsert',
          'version': 1,
          'updatedAt': DateTime.now().toIso8601String(),
          'payload': {
            'id': 'page-late',
            'title': 'Late Page',
            'version': 1,
            'createdAt': DateTime.now().toIso8601String(),
            'updatedAt': DateTime.now().toIso8601String(),
          },
        }
      ];

      await syncEngine.syncNow();

      // Because the batch was marked as processed, it should not insert the page
      final pages = await database.select(database.pages).get();
      expect(pages.isEmpty, isTrue);
    });

    test('Clock skew LWW (Last Writer Wins)', () async {
      final now = DateTime.now();

      // Insert local page
      await database.into(database.pages).insert(
            PagesCompanion.insert(
              id: 'page-skew',
              title: const Value('Local Title'),
              version: const Value(2),
              createdAt: now,
              updatedAt: now,
            ),
          );

      syncProvider.returnChanges = [
        {
          'batchId': 'batch-skew',
          'deviceId': 'device-skew',
          'table': 'pages',
          'entityId': 'page-skew',
          'operation': 'upsert',
          'version': 3,
          'updatedAt':
              now.subtract(const Duration(minutes: 5)).toIso8601String(),
          'payload': {
            'id': 'page-skew',
            'title': 'Remote Skew Title',
            'version': 3,
            'createdAt':
                now.subtract(const Duration(minutes: 5)).toIso8601String(),
            'updatedAt':
                now.subtract(const Duration(minutes: 5)).toIso8601String(),
          },
        }
      ];

      await syncEngine.syncNow();

      // Remote should win because remote version is higher, despite local updatedAt being newer.
      final pages = await database.select(database.pages).get();
      expect(pages.length, 1);
      expect(
        pages.first.title,
        'Remote Skew Title',
      ); // Kept remote due to higher version
    });
    test('Multi-entity batch is atomic on error', () async {
      // If a batch contains 2 changes, and the 2nd change crashes (e.g., malformed),
      // the entire batch should be rolled back and NOT marked as processed.

      syncProvider.returnChanges = [
        {
          'batchId': 'batch-atomic',
          'deviceId': 'device-x',
          'table': 'pages',
          'entityId': 'page-a',
          'operation': 'upsert',
          'version': 1,
          'updatedAt': DateTime.now().toIso8601String(),
          'payload': {
            'id': 'page-a',
            'title': 'Valid Page',
            'version': 1,
            'createdAt': DateTime.now().toIso8601String(),
            'updatedAt': DateTime.now().toIso8601String(),
          },
        },
        {
          'batchId': 'batch-atomic',
          'deviceId': 'device-x',
          'table': 'pages',
          'entityId': 'page-b',
          'operation': 'upsert',
          // Missing required fields will cause a DB constraint exception or parser exception
          'payload': {
            'id': 'page-b',
          },
        }
      ];

      // It should catch the error and not crash the whole process,
      // but the result might be Failure or it skips and logs.
      // Wait, our SyncEngineRepositoryImpl might catch exceptions inside the transaction and rollback.
      await syncEngine.syncNow();

      // Since it's a batch failure, either it's swallowed (skipping batch) or bubbled up.
      // Let's just assert the first entity wasn't saved because of atomicity.
      final pages = await database.select(database.pages).get();
      expect(pages.where((p) => p.id == 'page-a'), isEmpty);

      final processedBatches = await (database.select(database.processedBatches)
            ..where((t) => t.batchId.equals('batch-atomic')))
          .get();
      expect(processedBatches, isEmpty);
    });

    test('Remote application does not requeue locally', () async {
      // When a remote change is applied, it should NOT trigger local SyncQueue insertion.

      syncProvider.returnChanges = [
        {
          'batchId': 'batch-norequeue',
          'deviceId': 'device-y',
          'table': 'pages',
          'entityId': 'page-norequeue',
          'operation': 'upsert',
          'version': 1,
          'updatedAt': DateTime.now().toIso8601String(),
          'payload': {
            'id': 'page-norequeue',
            'title': 'Remote Page',
            'version': 1,
            'createdAt': DateTime.now().toIso8601String(),
            'updatedAt': DateTime.now().toIso8601String(),
          },
        }
      ];

      await syncEngine.syncNow();

      final pages = await database.select(database.pages).get();
      expect(pages.where((p) => p.id == 'page-norequeue').length, 1);

      // Ensure the sync queue is still empty (it wasn't queued to push back to remote)
      final queue = await database.select(database.syncQueue).get();
      expect(queue.where((q) => q.entityId == 'page-norequeue'), isEmpty);
    });
    test('Cursor safety: Cursor is not advanced if batch application fails',
        () async {
      syncProvider.returnChanges = [
        {
          'batchId': 'batch-cursor-fail',
          'deviceId': 'device-cursor-fail',
          'table': 'pages',
          'entityId': 'page-cursor-fail',
          'operation': 'upsert',
          'payload': {
            'id': 'page-cursor-fail',
          }, // Invalid payload will cause failure
        }
      ];

      // Should handle exception
      await syncEngine.syncNow();

      final stateRes =
          await syncStateRepo.getSyncState('device-1', 'fake_provider');
      final state = stateRes.fold((s) => s, (e) => throw Exception());
      // Cursor should not be set because batch failed
      expect(state!.lastDriveCursor, isNull);
    });

    test(
        'Bootstrap scenario: Initial sync fetches all remote data and sets cursor',
        () async {
      syncProvider.returnChanges = [
        {
          'batchId': 'batch-boot-1',
          'deviceId': 'device-boot',
          'table': 'pages',
          'entityId': 'page-boot-1',
          'operation': 'upsert',
          'version': 1,
          'updatedAt': DateTime.now().toIso8601String(),
          'payload': {
            'id': 'page-boot-1',
            'title': 'Boot Page',
            'version': 1,
            'createdAt': DateTime.now().toIso8601String(),
            'updatedAt': DateTime.now().toIso8601String(),
          },
        }
      ];

      final result = await syncEngine.syncNow();
      expect(result.isSuccess, isTrue);

      final pages = await database.select(database.pages).get();
      expect(pages.where((p) => p.id == 'page-boot-1'), isNotEmpty);

      final stateRes =
          await syncStateRepo.getSyncState('device-1', 'fake_provider');
      final state = stateRes.fold((s) => s, (e) => throw Exception());
      expect(state!.lastDriveCursor, 'next_cursor');
    });

    test('Syncs secondary entities (collections, tags, reminders)', () async {
      await database.into(database.pages).insert(
            PagesCompanion.insert(
              id: 'page-1',
              title: const Value('Test Page'),
              version: const Value(1),
              createdAt: DateTime.now().toUtc(),
              updatedAt: DateTime.now().toUtc(),
            ),
          );

      syncProvider.returnChanges = [
        {
          'batchId': 'batch-sec-1',
          'deviceId': 'device-sec',
          'table': 'collections',
          'entityId': 'col-1',
          'operation': 'upsert',
          'version': 1,
          'updatedAt': DateTime.now().toIso8601String(),
          'payload': {
            'id': 'col-1',
            'name': 'Test Collection',
            'version': 1,
            'createdAt': DateTime.now().toIso8601String(),
            'updatedAt': DateTime.now().toIso8601String(),
          },
        },
        {
          'batchId': 'batch-sec-1',
          'deviceId': 'device-sec',
          'table': 'tags',
          'entityId': 'tag-1',
          'operation': 'upsert',
          'version': 1,
          'updatedAt': DateTime.now().toIso8601String(),
          'payload': {
            'id': 'tag-1',
            'name': 'Test Tag',
            'version': 1,
            'createdAt': DateTime.now().toIso8601String(),
            'updatedAt': DateTime.now().toIso8601String(),
          },
        },
        {
          'batchId': 'batch-sec-1',
          'deviceId': 'device-sec',
          'table': 'reminders',
          'entityId': 'rem-1',
          'operation': 'upsert',
          'version': 1,
          'updatedAt': DateTime.now().toIso8601String(),
          'payload': {
            'id': 'rem-1',
            'pageId': 'page-1',
            'title': 'Test Reminder',
            'reminderTime':
                DateTime.now().add(const Duration(days: 1)).toIso8601String(),
            'version': 1,
            'createdAt': DateTime.now().toIso8601String(),
            'updatedAt': DateTime.now().toIso8601String(),
          },
        }
      ];

      final result = await syncEngine.syncNow();
      expect(result.isSuccess, isTrue);

      final cols = await database.select(database.collections).get();
      expect(cols.where((c) => c.id == 'col-1'), isNotEmpty);

      final tags = await database.select(database.tags).get();
      expect(tags.where((t) => t.id == 'tag-1'), isNotEmpty);

      final rems = await database.select(database.reminders).get();
      expect(rems.where((r) => r.id == 'rem-1'), isNotEmpty);
    });

    // Validation Tests (7-21)
    test(
        'Validation: Missing required protocol fields in change throws exception',
        () async {
      final invalidChanges = [
        // missing operation
        {
          'batchId': 'batch-invalid',
          'deviceId': 'device-x',
          'table': 'pages',
          'id': 'page-invalid',
          'payload': {'id': 'page-invalid'},
          'version': 1,
          'updatedAt': DateTime.now().toIso8601String(),
        },
        // missing table
        {
          'batchId': 'batch-invalid',
          'deviceId': 'device-x',
          'operation': 'upsert',
          'id': 'page-invalid',
          'payload': {'id': 'page-invalid'},
          'version': 1,
          'updatedAt': DateTime.now().toIso8601String(),
        },
        // missing payload
        {
          'batchId': 'batch-invalid',
          'deviceId': 'device-x',
          'table': 'pages',
          'operation': 'upsert',
          'id': 'page-invalid',
          'version': 1,
          'updatedAt': DateTime.now().toIso8601String(),
        },
        // missing version
        {
          'batchId': 'batch-invalid',
          'deviceId': 'device-x',
          'table': 'pages',
          'operation': 'upsert',
          'id': 'page-invalid',
          'payload': {'id': 'page-invalid'},
          'updatedAt': DateTime.now().toIso8601String(),
        },
        // missing updatedAt
        {
          'batchId': 'batch-invalid',
          'deviceId': 'device-x',
          'table': 'pages',
          'operation': 'upsert',
          'id': 'page-invalid',
          'payload': {'id': 'page-invalid'},
          'version': 1,
        },
        // invalid operation type
        {
          'batchId': 'batch-invalid',
          'deviceId': 'device-x',
          'table': 'pages',
          'operation': 'unknown_op',
          'id': 'page-invalid',
          'payload': {'id': 'page-invalid'},
          'version': 1,
          'updatedAt': DateTime.now().toIso8601String(),
        },
      ];

      for (var invalidChange in invalidChanges) {
        syncProvider.returnChanges = [invalidChange];
        final result = await syncEngine.syncNow();
        // Since error inside batch processing returns an Error wrapped in Result,
        // we assert it failed.
        expect(result.isError, isTrue);
      }
    });

    test('Validation: payload.id must match change.id', () async {
      syncProvider.returnChanges = [
        {
          'batchId': 'batch-id-mismatch',
          'deviceId': 'device-x',
          'table': 'pages',
          'operation': 'update',
          'id': 'page-1',
          'payload': {'id': 'page-something-else'}, // Mismatch!
          'version': 1,
          'updatedAt': DateTime.now().toIso8601String(),
        }
      ];

      final result = await syncEngine.syncNow();
      expect(result.isError, isTrue);
    });

    test('Drains multiple upload batches (>50 items) in a single sync',
        () async {
      final now = DateTime.now().toUtc();
      for (var i = 0; i < 65; i++) {
        await syncQueue.enqueueOrCoalesce(
          SyncQueueItem(
            id: 'q-$i',
            entityTable: 'pages',
            entityId: 'p-$i',
            operation: 'create',
            payload:
                '{"id":"p-$i","title":"Page $i","version":1,"createdAt":"${now.toIso8601String()}","updatedAt":"${now.toIso8601String()}"}',
            createdAt: now.add(Duration(milliseconds: i)),
          ),
        );
      }

      final result = await syncEngine.syncNow();
      expect(result.isSuccess, isTrue);
      expect(syncProvider.pushBatchCallCount, 2);

      final remaining = await database.select(database.syncQueue).get();
      expect(remaining, isEmpty);

      final processed = await database.select(database.processedBatches).get();
      expect(
        processed.map((e) => e.batchId).toSet(),
        containsAll(syncProvider.uploadedBatchIds),
      );
    });

    test(
        'Orders batch dependencies (page before child blocks) and syncs junction tables',
        () async {
      final now = DateTime.now().toUtc().toIso8601String();
      syncProvider.useSeparateHistorical = true;
      syncProvider.historicalChanges = [
        // Intentionally reversed order: junction -> child block -> parent block -> page
        {
          'batchId': 'batch-deps',
          'deviceId': 'device-2',
          'table': 'page_tags',
          'id': 'page-dep:tag-dep',
          'operation': 'create',
          'version': 1,
          'updatedAt': now,
          'payload': {'pageId': 'page-dep', 'tagId': 'tag-dep'},
        },
        {
          'batchId': 'batch-deps',
          'deviceId': 'device-2',
          'table': 'page_collections',
          'id': 'page-dep:col-dep',
          'operation': 'create',
          'version': 1,
          'updatedAt': now,
          'payload': {'pageId': 'page-dep', 'collectionId': 'col-dep'},
        },
        {
          'batchId': 'batch-deps',
          'deviceId': 'device-2',
          'table': 'blocks',
          'id': 'block-child',
          'operation': 'create',
          'version': 1,
          'updatedAt': now,
          'payload': {
            'id': 'block-child',
            'pageId': 'page-dep',
            'parentBlockId': 'block-parent',
            'type': 'text',
            'position': 1.0,
            'data': '{"runtimeType":"text","spans":[]}',
            'version': 1,
            'createdAt': now,
            'updatedAt': now,
          },
        },
        {
          'batchId': 'batch-deps',
          'deviceId': 'device-2',
          'table': 'blocks',
          'id': 'block-parent',
          'operation': 'create',
          'version': 1,
          'updatedAt': now,
          'payload': {
            'id': 'block-parent',
            'pageId': 'page-dep',
            'type': 'text',
            'position': 0.0,
            'data': '{"runtimeType":"text","spans":[]}',
            'version': 1,
            'createdAt': now,
            'updatedAt': now,
          },
        },
        {
          'batchId': 'batch-deps',
          'deviceId': 'device-2',
          'table': 'tags',
          'id': 'tag-dep',
          'operation': 'create',
          'version': 1,
          'updatedAt': now,
          'payload': {
            'id': 'tag-dep',
            'name': 'Dep Tag',
            'version': 1,
            'createdAt': now,
            'updatedAt': now,
          },
        },
        {
          'batchId': 'batch-deps',
          'deviceId': 'device-2',
          'table': 'collections',
          'id': 'col-dep',
          'operation': 'create',
          'version': 1,
          'updatedAt': now,
          'payload': {
            'id': 'col-dep',
            'name': 'Dep Col',
            'version': 1,
            'createdAt': now,
            'updatedAt': now,
          },
        },
        {
          'batchId': 'batch-deps',
          'deviceId': 'device-2',
          'table': 'pages',
          'id': 'page-dep',
          'operation': 'create',
          'version': 1,
          'updatedAt': now,
          'payload': {
            'id': 'page-dep',
            'title': 'Dep Page',
            'version': 1,
            'createdAt': now,
            'updatedAt': now,
          },
        },
      ];

      final res = await syncEngine.syncNow();
      expect(res.isSuccess, isTrue);
      expect((await database.select(database.pageTags).get()).length, 1);
      expect((await database.select(database.pageCollections).get()).length, 1);
      expect((await database.select(database.blocks).get()).length, 2);

      // Verify delete junction sync works cleanly
      syncProvider.returnChanges = [
        {
          'batchId': 'batch-deps-del',
          'deviceId': 'device-2',
          'table': 'page_tags',
          'id': 'page-dep:tag-dep',
          'operation': 'delete',
          'version': 2,
          'updatedAt': now,
          'payload': {'pageId': 'page-dep', 'tagId': 'tag-dep'},
        },
      ];
      final delRes = await syncEngine.syncNow();
      expect(delRes.isSuccess, isTrue);
      expect(await database.select(database.pageTags).get(), isEmpty);
    });

    test('Bootstrap persists cursor even when delta changes are empty',
        () async {
      syncProvider.useSeparateHistorical = true;
      syncProvider.historicalChanges = [];
      syncProvider.returnChanges = [];

      final res = await syncEngine.syncNow();
      expect(res.isSuccess, isTrue);

      final stateRes =
          await syncStateRepo.getSyncState('device-1', 'fake_provider');
      expect(stateRes.valueOrNull?.lastDriveCursor, 'start_page_token');
    });

    test('Refreshes token and retries once on HTTP 401 auth error', () async {
      syncProvider.failFirstInitWith401 = true;

      final res = await syncEngine.syncNow();
      expect(res.isSuccess, isTrue);
      expect(authService.forceRefreshCalls, 1);
      expect(syncProvider.initCallCount, 2);
    });

    test(
        'Auto re-uploads all local data and reports progress % when Drive is empty',
        () async {
      final now = DateTime.now().toUtc();
      await database.into(database.pages).insert(
            PagesCompanion.insert(
              id: 'local-p1',
              title: const Value('Local Note'),
              version: const Value(2),
              createdAt: now,
              updatedAt: now,
            ),
          );
      await database.into(database.blocks).insert(
            BlocksCompanion.insert(
              id: 'local-b1',
              pageId: 'local-p1',
              type: 'text',
              position: 0.0,
              data: '{"runtimeType":"text","spans":[]}',
              version: const Value(1),
              createdAt: now,
              updatedAt: now,
            ),
          );
      await database.into(database.attachments).insert(
            AttachmentsCompanion.insert(
              id: 'local-att1',
              blockId: 'local-b1',
              driveFileId: const Value('stale-drive-id'),
              localPath: const Value('ab/file.png'),
              mimeType: 'image/png',
              fileSize: 123,
              uploadStatus: const Value('Uploaded'),
              createdAt: Value(now),
              updatedAt: Value(now),
            ),
          );
      await database.into(database.processedBatches).insert(
            ProcessedBatchesCompanion.insert(
              batchId: 'old-batch-1',
              deviceId: 'device-1',
              processedAt: Value(now),
            ),
          );

      final progressEvents = <double>[];
      final engineWithCleanDrive = SyncEngineRepositoryImpl(
        db: database,
        authService: authService,
        syncProvider: syncProvider,
        stateRepository: syncStateRepo,
        queueRepository: syncQueue,
        conflictResolver: ConflictResolver(database),
        entityApplier: SyncEntityApplier(database),
        hasRemoteBatchesOverride: () async => const Success(false),
        onProgress: (p, _) => progressEvents.add(p),
      );

      syncProvider.useSeparateHistorical = true;
      syncProvider.historicalChanges = [];
      syncProvider.returnChanges = [];

      final res = await engineWithCleanDrive.syncNow();
      expect(res.isSuccess, isTrue);
      expect(syncProvider.pushBatchCallCount, 1);

      // Attachment was reset so binary re-uploads to clean Drive
      final att = await (database.select(database.attachments)
            ..where((t) => t.id.equals('local-att1')))
          .getSingle();
      expect(att.driveFileId, isNull);
      expect(att.uploadStatus, 'Pending');

      // Stale processed batch cleared; only newly uploaded batch remains
      final processed = await database.select(database.processedBatches).get();
      expect(processed.map((e) => e.batchId), isNot(contains('old-batch-1')));
      expect(processed.length, 1);

      // Progress reported monotonically up to metadata completion
      expect(progressEvents, isNotEmpty);
      expect(progressEvents.last, greaterThanOrEqualTo(0.85));
      for (var i = 1; i < progressEvents.length; i++) {
        expect(progressEvents[i], greaterThanOrEqualTo(progressEvents[i - 1]));
      }
    });

    test('Does not re-seed local data when Drive already has batches',
        () async {
      final now = DateTime.now().toUtc();
      await database.into(database.pages).insert(
            PagesCompanion.insert(
              id: 'existing-p1',
              title: const Value('Already Synced'),
              version: const Value(1),
              createdAt: now,
              updatedAt: now,
            ),
          );

      final engineWithRemoteData = SyncEngineRepositoryImpl(
        db: database,
        authService: authService,
        syncProvider: syncProvider,
        stateRepository: syncStateRepo,
        queueRepository: syncQueue,
        conflictResolver: ConflictResolver(database),
        entityApplier: SyncEntityApplier(database),
        hasRemoteBatchesOverride: () async => const Success(true),
      );

      syncProvider.useSeparateHistorical = true;
      syncProvider.historicalChanges = [];
      syncProvider.returnChanges = [];

      final res = await engineWithRemoteData.syncNow();
      expect(res.isSuccess, isTrue);
      expect(syncProvider.pushBatchCallCount, 0);
    });

    test(
        'Applies remote attachments without crashing on capitalized Pending/Uploaded status',
        () async {
      final now = DateTime.now().toUtc();
      await database.into(database.pages).insert(
            PagesCompanion.insert(
              id: 'att-page-1',
              title: const Value('Media Page'),
              version: const Value(1),
              createdAt: now,
              updatedAt: now,
            ),
          );
      await database.into(database.blocks).insert(
            BlocksCompanion.insert(
              id: 'att-block-1',
              pageId: 'att-page-1',
              type: 'image',
              position: 0.0,
              data: '{"runtimeType":"image","attachmentId":"att-existing"}',
              version: const Value(1),
              createdAt: now,
              updatedAt: now,
            ),
          );
      await database.into(database.attachments).insert(
            AttachmentsCompanion.insert(
              id: 'att-existing',
              blockId: 'att-block-1',
              mimeType: 'image/jpeg',
              fileSize: 512,
              uploadStatus: const Value('Pending'),
              version: const Value(1),
              createdAt: Value(now),
              updatedAt: Value(now),
            ),
          );

      syncProvider.useSeparateHistorical = true;
      syncProvider.historicalChanges = [
        {
          'batchId': 'batch-att-case',
          'deviceId': 'windows-device',
          'table': 'attachments',
          'id': 'att-existing',
          'operation': 'update',
          'version': 2,
          'updatedAt': now.toIso8601String(),
          'payload': {
            'id': 'att-existing',
            'blockId': 'att-block-1',
            'driveFileId': 'drive-existing-123',
            'mimeType': 'image/jpeg',
            'fileSize': 512,
            'uploadStatus': 'Pending',
            'version': 2,
            'createdAt': now.toIso8601String(),
            'updatedAt': now.toIso8601String(),
          },
        },
        {
          'batchId': 'batch-att-case',
          'deviceId': 'windows-device',
          'table': 'attachments',
          'id': 'att-remote-new',
          'operation': 'create',
          'version': 1,
          'updatedAt': now.toIso8601String(),
          'payload': {
            'id': 'att-remote-new',
            'blockId': 'att-block-1',
            'driveFileId': 'drive-new-456',
            'mimeType': 'image/jpeg',
            'fileSize': 1024,
            'uploadStatus': 'Pending',
            'version': 1,
            'createdAt': now.toIso8601String(),
            'updatedAt': now.toIso8601String(),
          },
        },
      ];
      syncProvider.returnChanges = [];

      final res = await syncEngine.syncNow();
      expect(res.isSuccess, isTrue, reason: res.isError ? (res as Error).failure.message : '');

      final updated = await (database.select(database.attachments)
            ..where((t) => t.id.equals('att-existing')))
          .getSingle();
      expect(updated.driveFileId, 'drive-existing-123');

      final remoteNew = await (database.select(database.attachments)
            ..where((t) => t.id.equals('att-remote-new')))
          .getSingle();
      expect(remoteNew.driveFileId, 'drive-new-456');
      expect(remoteNew.uploadStatus.toLowerCase(), 'uploaded');
    });

    test(
      'deduplicateCollectionsByName merges cross-device Work collections into canonical winner and redirects stale links',
      () async {
        final t1 = DateTime.utc(2026, 12, 18, 10, 0);
        final t2 = DateTime.utc(2026, 12, 18, 11, 0);

        await database.into(database.collections).insert(
              CollectionsCompanion.insert(
                id: 'col-ios-work',
                name: 'Work',
                createdAt: Value(t1),
                updatedAt: Value(t1),
              ),
            );
        await database.into(database.collections).insert(
              CollectionsCompanion.insert(
                id: 'col-win-work',
                name: ' work ',
                createdAt: Value(t2),
                updatedAt: Value(t2),
              ),
            );
        await database.into(database.collections).insert(
              CollectionsCompanion.insert(
                id: 'col-win-personal',
                name: 'Personal',
                createdAt: Value(t2),
                updatedAt: Value(t2),
              ),
            );

        for (final pid in ['p1', 'p2', 'p3']) {
          await database.into(database.pages).insert(
                PagesCompanion.insert(
                  id: pid,
                  title: Value('Note $pid'),
                  createdAt: t1,
                  updatedAt: t1,
                ),
              );
        }

        await database.into(database.pageCollections).insert(
              PageCollectionsCompanion.insert(
                pageId: 'p1',
                collectionId: 'col-ios-work',
              ),
            );
        await database.into(database.pageCollections).insert(
              PageCollectionsCompanion.insert(
                pageId: 'p2',
                collectionId: 'col-win-work',
              ),
            );
        // p1 already in both Work collections should not cause duplicate key error.
        await database.into(database.pageCollections).insert(
              PageCollectionsCompanion.insert(
                pageId: 'p1',
                collectionId: 'col-win-work',
              ),
            );

        final merged = await syncEngine.deduplicateCollectionsByName();
        expect(merged, 1);

        final activeCols = await (database.select(database.collections)
              ..where((t) => t.deleted.equals(false)))
            .get();
        expect(
          activeCols.map((c) => c.id).toSet(),
          equals({'col-ios-work', 'col-win-personal'}),
        );

        final deletedDup = await (database.select(database.collections)
              ..where((t) => t.id.equals('col-win-work')))
            .getSingle();
        expect(deletedDup.deleted, isTrue);

        final winnerLinks = await (database.select(database.pageCollections)
              ..where((t) => t.collectionId.equals('col-ios-work')))
            .get();
        expect(winnerLinks.map((l) => l.pageId).toSet(), equals({'p1', 'p2'}));

        // Incoming stale link targeting the deleted duplicate redirects to winner.
        final applier = SyncEntityApplier(database);
        await applier.applyResolvedEntity(
          'page_collections',
          'p3:col-win-work',
          const {'pageId': 'p3', 'collectionId': 'col-win-work'},
          operation: 'create',
        );
        final redirectedLinks = await (database.select(database.pageCollections)
              ..where((t) => t.collectionId.equals('col-ios-work')))
            .get();
        expect(
          redirectedLinks.map((l) => l.pageId).toSet(),
          equals({'p1', 'p2', 'p3'}),
        );
      },
    );

    test(
      'Defers out-of-order block batch until its parent page batch is applied',
      () async {
        final createdAt = DateTime.utc(2027, 1, 2, 6, 16, 41);
        final updatedAt = DateTime.utc(2027, 1, 2, 6, 16, 50);
        const pageId = '01a2d50b-0de2-753c-9624-491fcdc3248f';
        const blockId = '01a2d50b-0de3-7a89-8a61-5eb82c084369';

        // Child block batch arrives BEFORE its parent page creation batch.
        syncProvider.returnChanges = [
          {
            'batchId': 'batch-block-first',
            'deviceId': 'ios-device',
            'table': 'blocks',
            'id': blockId,
            'operation': 'update',
            'version': 8,
            'updatedAt': updatedAt.toIso8601String(),
            'payload': {
              'id': blockId,
              'pageId': pageId,
              'parentBlockId': null,
              'type': 'list',
              'position': 0.0,
              'data':
                  '{"spans":[{"text":"Youtube Clipping","bold":false,"italic":false,"underline":false,"strikethrough":false,"code":false,"link":null,"pageLink":null,"pageLinkTitle":null}],"checked":false,"isExpanded":false,"listType":"checklist","runtimeType":"list"}',
              'version': 8,
              'deleted': false,
              'createdAt': createdAt.toIso8601String(),
              'updatedAt': updatedAt.toIso8601String(),
            },
          },
          {
            'batchId': 'batch-page-second',
            'deviceId': 'ios-device',
            'table': 'pages',
            'id': pageId,
            'operation': 'create',
            'version': 1,
            'updatedAt': createdAt.toIso8601String(),
            'payload': {
              'id': pageId,
              'parentPageId': null,
              'title': 'To do',
              'icon': null,
              'coverImage': null,
              'isFavorite': false,
              'isArchived': false,
              'deleted': false,
              'deletedAt': null,
              'isTemplate': false,
              'version': 1,
              'createdAt': createdAt.toIso8601String(),
              'updatedAt': createdAt.toIso8601String(),
            },
          },
        ];

        final res = await syncEngine.syncNow();
        expect(res, isA<Success<void>>());

        final page = await (database.select(database.pages)
              ..where((t) => t.id.equals(pageId)))
            .getSingle();
        expect(page.title, 'To do');

        final block = await (database.select(database.blocks)
              ..where((t) => t.id.equals(blockId)))
            .getSingle();
        expect(block.pageId, pageId);
        expect(block.version, 8);
      },
    );

    test(
      'Does not advance cursor when a batch still lacks its parent page after all downloads',
      () async {
        final createdAt = DateTime.utc(2027, 1, 2, 6, 16, 41);
        final updatedAt = DateTime.utc(2027, 1, 2, 6, 16, 50);
        const missingPageId = 'missing-parent-page';
        const blockId = 'orphan-block-1';

        syncProvider.returnChanges = [
          {
            'batchId': 'batch-orphan-block',
            'deviceId': 'ios-device',
            'table': 'blocks',
            'id': blockId,
            'operation': 'update',
            'version': 2,
            'updatedAt': updatedAt.toIso8601String(),
            'payload': {
              'id': blockId,
              'pageId': missingPageId,
              'parentBlockId': null,
              'type': 'text',
              'position': 0.0,
              'data': '{"spans":[],"headingLevel":0,"runtimeType":"text"}',
              'version': 2,
              'deleted': false,
              'createdAt': createdAt.toIso8601String(),
              'updatedAt': updatedAt.toIso8601String(),
            },
          },
        ];

        final res = await syncEngine.syncNow();
        expect(res, isA<Error<void>>());
        final failure = (res as Error<void>).failure;
        expect(failure.message, contains('batch-orphan-block'));
        expect(failure.message, contains('missing parent data'));

        final state = await syncStateRepo.getSyncState(
          'test_device',
          'fake_provider',
        );
        final saved = (state as Success<SyncStateEntity?>).value;
        expect(saved?.lastDriveCursor, isNull);
      },
    );
  });
}

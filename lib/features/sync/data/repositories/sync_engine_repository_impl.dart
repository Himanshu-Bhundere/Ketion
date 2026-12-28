import 'dart:convert';
import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';
import 'package:ketion/core/utils/result.dart';
import 'package:ketion/core/errors/failures.dart';
import 'package:ketion/core/security/device_identity.dart';
import 'package:ketion/core/database/app_database.dart';
import 'package:ketion/features/auth/domain/services/auth_service.dart';
import 'package:ketion/features/sync/domain/entities/sync_queue_item.dart';
import 'package:ketion/features/sync/domain/entities/sync_state_entity.dart';
import 'package:ketion/features/sync/domain/providers/sync_provider.dart';
import 'package:ketion/features/sync/domain/repositories/sync_engine_repository.dart';
import 'package:ketion/features/sync/domain/repositories/sync_queue_repository.dart';
import 'package:ketion/features/sync/domain/repositories/sync_state_repository.dart';
import 'package:ketion/features/sync/data/utils/conflict_resolver.dart';
import 'package:ketion/features/sync/data/utils/drive_constants.dart';
import 'package:ketion/features/sync/data/utils/sync_entity_applier.dart';

class SyncEngineRepositoryImpl implements SyncEngineRepository {
  final SyncProvider _syncProvider;
  final AuthService _authService;
  final SyncQueueRepository _queueRepository;
  final SyncStateRepository _stateRepository;
  final ConflictResolver _conflictResolver;
  final SyncEntityApplier _entityApplier;
  final AppDatabase _db;

  static const int _maxUploadBatchesPerSync = 100;
  static const int _maxRetryAttempts = 5;

  static const Map<String, int> _tableDependencyOrder = {
    'pages': 0,
    'collections': 1,
    'tags': 2,
    'blocks': 3,
    'attachments': 4,
    'reminders': 5,
    'page_collections': 6,
    'page_tags': 7,
  };

  SyncEngineRepositoryImpl({
    required SyncProvider syncProvider,
    required AuthService authService,
    required SyncQueueRepository queueRepository,
    required SyncStateRepository stateRepository,
    required ConflictResolver conflictResolver,
    required SyncEntityApplier entityApplier,
    required AppDatabase db,
  })  : _syncProvider = syncProvider,
        _authService = authService,
        _queueRepository = queueRepository,
        _stateRepository = stateRepository,
        _conflictResolver = conflictResolver,
        _entityApplier = entityApplier,
        _db = db;

  bool _isSyncing = false;

  bool _isAuthFailure(Failure failure) =>
      failure is SyncFailure && failure.isAuthError;

  @override
  Future<Result<void>> enqueueOperation(
    String table,
    String entityId,
    String operation, {
    String? payload,
  }) async {
    final item = SyncQueueItem(
      id: const Uuid().v7(),
      entityTable: table,
      entityId: entityId,
      operation: operation,
      payload: payload,
      createdAt: DateTime.now().toUtc(),
    );
    return await _queueRepository.enqueueOrCoalesce(item);
  }

  @override
  Future<Result<void>> syncNow() async {
    if (_isSyncing) {
      return const Error(SyncFailure('Sync already in progress'));
    }

    _isSyncing = true;
    try {
      return await _runSyncCycle(allowAuthRetry: true);
    } finally {
      _isSyncing = false;
    }
  }

  Future<Result<void>> _runSyncCycle({required bool allowAuthRetry}) async {
    // 1. Authenticate (force refresh on retry after HTTP 401)
    final tokenResult = await _authService.getAccessToken(
      DriveConstants.oauthScopes,
      forceRefresh: !allowAuthRetry,
    );
    if (tokenResult is Error<String>) {
      return Error(tokenResult.failure);
    }
    final token = (tokenResult as Success<String>).value;

    // 2. Initialize provider
    final initResult = await _syncProvider.initialize(token);
    if (initResult is Error<void>) {
      if (allowAuthRetry && _isAuthFailure(initResult.failure)) {
        return _runSyncCycle(allowAuthRetry: false);
      }
      return Error(initResult.failure);
    }

    final providerId = _syncProvider.providerId;
    final deviceId = await DeviceIdentity.getDeviceId();
    final stateRes = await _stateRepository.getSyncState(deviceId, providerId);
    SyncStateEntity syncState = SyncStateEntity(
      deviceId: deviceId,
      provider: providerId,
    );
    if (stateRes is Success<SyncStateEntity?> && stateRes.value != null) {
      syncState = stateRes.value!;
    }
    final initialSavedCursor = syncState.lastDriveCursor;

    // 3. Drain local queue items (Upload all pending batches)
    const leaseDuration = Duration(minutes: 5);
    Failure? firstUploadFailure;

    for (var i = 0; i < _maxUploadBatchesPerSync; i++) {
      final batchResult = await _queueRepository.claimNextBatch(
        limit: 50,
        leaseDuration: leaseDuration,
      );
      if (batchResult is Error<List<SyncQueueItem>>) {
        firstUploadFailure = batchResult.failure;
        break;
      }

      final claimedItems = (batchResult as Success<List<SyncQueueItem>>).value;
      if (claimedItems.isEmpty) break;

      final batchId = claimedItems.first.batchId!;
      final payload = {
        'batchId': batchId,
        'deviceId': syncState.deviceId,
        'schemaVersion': 1,
        'timestamp': DateTime.now().toUtc().toIso8601String(),
        'changes': claimedItems.map((e) {
          final decoded = e.payload != null ? jsonDecode(e.payload!) : null;
          Map<String, dynamic>? entityPayload;
          if (decoded is Map) {
            entityPayload = Map<String, dynamic>.from(decoded);
          }

          int? version = e.version;
          String? updatedAt = e.updatedAt?.toUtc().toIso8601String();
          if (entityPayload != null) {
            version ??= entityPayload['version'] as int?;
            updatedAt ??= entityPayload['updatedAt'] as String?;
            if (e.entityTable == 'attachments') {
              entityPayload.remove('localPath');
              entityPayload.remove('thumbnailPath');
              entityPayload.remove('uploadStatus');
              entityPayload.remove('isPinnedOffline');
            }
          }

          return {
            'id': e.entityId,
            'table': e.entityTable,
            'operation': e.operation,
            if (version != null) 'version': version,
            if (updatedAt != null) 'updatedAt': updatedAt,
            'payload': entityPayload ?? decoded,
          };
        }).toList(),
      };

      final uploadRes = await _syncProvider.uploadChanges(batchId, payload);
      if (uploadRes is Success<void>) {
        await _db.transaction(() async {
          for (final item in claimedItems) {
            await _queueRepository.updateStatus(
              item.id,
              SyncQueueItemStatus.completed,
            );
          }
          await _db.into(_db.processedBatches).insert(
                ProcessedBatchesCompanion.insert(
                  batchId: batchId,
                  deviceId: syncState.deviceId,
                  processedAt: Value(DateTime.now().toUtc()),
                ),
                mode: InsertMode.insertOrIgnore,
              );
        });
        await _queueRepository.clearCompleted();
      } else if (uploadRes is Error<void>) {
        final failure = uploadRes.failure;

        // If the access token expired mid-sync, release the batch back to
        // waiting without burning retry attempts, refresh token, and retry once.
        if (allowAuthRetry && _isAuthFailure(failure)) {
          await _db.transaction(() async {
            final now = DateTime.now().toUtc();
            for (final item in claimedItems) {
              await _queueRepository.updateStatus(
                item.id,
                SyncQueueItemStatus.waiting,
                attemptCount:
                    item.attemptCount > 0 ? item.attemptCount - 1 : 0,
                lastAttemptAt: now,
                lastError: failure.message,
              );
            }
          });
          return _runSyncCycle(allowAuthRetry: false);
        }

        await _db.transaction(() async {
          final now = DateTime.now().toUtc();
          for (final item in claimedItems) {
            // claimNextBatch already incremented attemptCount.
            final attempts = item.attemptCount;
            if (attempts >= _maxRetryAttempts) {
              await _queueRepository.updateStatus(
                item.id,
                SyncQueueItemStatus.failed,
                attemptCount: attempts,
                lastAttemptAt: now,
                lastError: failure.message,
              );
            } else {
              final backoffSeconds = 30 * (1 << (attempts - 1).clamp(0, 6));
              await _queueRepository.updateStatus(
                item.id,
                SyncQueueItemStatus.waiting,
                attemptCount: attempts,
                lastAttemptAt: now,
                nextRetryAt: now.add(Duration(seconds: backoffSeconds)),
                lastError: failure.message,
              );
            }
          }
        });
        firstUploadFailure = failure;
        break;
      }
    }

    final uploadFailure = firstUploadFailure;
    if (uploadFailure is NetworkFailure) {
      return Error(uploadFailure);
    }
    if (uploadFailure is SyncFailure && uploadFailure.isAuthError) {
      return Error(uploadFailure);
    }

    // 4. Download remote changes (page by page)
    String? currentCursor = syncState.lastDriveCursor;
    bool hasMorePages = true;

    if (currentCursor == null) {
      // Bootstrap: capture Drive startPageToken BEFORE listing historical
      // batches so batches uploaded during bootstrap are caught by delta sync
      // and deduplicated via processedBatches.
      final startTokenRes = await _syncProvider.getStartPageToken();
      if (startTokenRes is Error<String>) {
        if (allowAuthRetry && _isAuthFailure(startTokenRes.failure)) {
          return _runSyncCycle(allowAuthRetry: false);
        }
        return Error(startTokenRes.failure);
      }
      final bootstrapCursor = (startTokenRes as Success<String>).value;

      String? historyCursor;
      do {
        final historyRes =
            await _syncProvider.downloadHistoricalBatches(historyCursor);
        if (historyRes is Error<SyncDownloadResult>) {
          if (allowAuthRetry && _isAuthFailure(historyRes.failure)) {
            return _runSyncCycle(allowAuthRetry: false);
          }
          return Error(historyRes.failure);
        }

        final historyResult = (historyRes as Success<SyncDownloadResult>).value;
        final processResult = await _processDownloadedChanges(
          historyResult.changes,
          syncState,
        );
        if (processResult is Error<void>) {
          return Error(processResult.failure);
        }

        historyCursor = historyResult.nextCursor;
      } while (historyCursor != null);

      currentCursor = bootstrapCursor;
    }

    while (hasMorePages) {
      final downloadRes = await _syncProvider.downloadChanges(currentCursor);
      if (downloadRes is Error<SyncDownloadResult>) {
        if (allowAuthRetry && _isAuthFailure(downloadRes.failure)) {
          return _runSyncCycle(allowAuthRetry: false);
        }
        return Error(downloadRes.failure);
      }

      final downloadResult =
          (downloadRes as Success<SyncDownloadResult>).value;
      final changes = downloadResult.changes;

      final processResult = await _processDownloadedChanges(changes, syncState);
      if (processResult is Error<void>) {
        return Error(processResult.failure);
      }

      final newCursor = downloadResult.nextCursor ?? currentCursor;
      hasMorePages = downloadResult.hasMore;

      // 5. Persist cursor even when delta changes are empty after bootstrap
      if (newCursor != syncState.lastDriveCursor ||
          newCursor != initialSavedCursor ||
          changes.isNotEmpty) {
        syncState = syncState.copyWith(
          lastSyncTime: DateTime.now().toUtc(),
          lastDriveCursor: newCursor,
        );
        await _stateRepository.saveSyncState(syncState);
      }
      currentCursor = newCursor;
    }

    // 6. Tombstone cleanup (retained safely)
    await _db.cleanupTombstones(retentionDays: 30);

    if (firstUploadFailure != null) {
      return Error(firstUploadFailure);
    }

    return const Success(null);
  }

  List<Map<String, dynamic>> _orderChangesForDependencies(
    List<Map<String, dynamic>> changes,
  ) {
    final grouped = <String, List<Map<String, dynamic>>>{};
    for (final change in changes) {
      final table = change['table'] as String? ?? '';
      grouped.putIfAbsent(table, () => []).add(change);
    }

    List<Map<String, dynamic>> orderSelfReferential(
      List<Map<String, dynamic>> items,
      String parentKey,
    ) {
      final idsInBatch = <String>{};
      final byId = <String, Map<String, dynamic>>{};
      for (final item in items) {
        final id = (item['id'] ?? item['entityId']) as String?;
        if (id != null) {
          idsInBatch.add(id);
          byId[id] = item;
        }
      }

      final ordered = <Map<String, dynamic>>[];
      final visited = <String>{};
      final visiting = <String>{};

      void visit(Map<String, dynamic> item) {
        final id = (item['id'] ?? item['entityId']) as String?;
        if (id != null) {
          if (visited.contains(id) || visiting.contains(id)) return;
          visiting.add(id);
        }
        final payload = item['payload'];
        if (payload is Map) {
          final parentId = payload[parentKey] as String?;
          if (parentId != null &&
              parentId != id &&
              idsInBatch.contains(parentId) &&
              byId[parentId] != null) {
            visit(byId[parentId]!);
          }
        }
        if (id != null) {
          visiting.remove(id);
          visited.add(id);
        }
        ordered.add(item);
      }

      for (final item in items) {
        visit(item);
      }
      return ordered;
    }

    final sortedTables = grouped.keys.toList()
      ..sort(
        (a, b) => (_tableDependencyOrder[a] ?? 99)
            .compareTo(_tableDependencyOrder[b] ?? 99),
      );

    final result = <Map<String, dynamic>>[];
    for (final table in sortedTables) {
      final tableChanges = grouped[table]!;
      if (table == 'pages') {
        result.addAll(orderSelfReferential(tableChanges, 'parentPageId'));
      } else if (table == 'blocks') {
        result.addAll(orderSelfReferential(tableChanges, 'parentBlockId'));
      } else {
        result.addAll(tableChanges);
      }
    }
    return result;
  }

  Future<Result<void>> _processDownloadedChanges(
    List<Map<String, dynamic>> changes,
    SyncStateEntity syncState,
  ) async {
    // Group changes by batchId
    final batches = <String, List<Map<String, dynamic>>>{};
    final unbatchedChanges = <Map<String, dynamic>>[];
    for (final change in changes) {
      final batchId = change['batchId'] as String?;
      if (batchId != null) {
        batches.putIfAbsent(batchId, () => []).add(change);
      } else {
        unbatchedChanges.add(change);
      }
    }

    // Process each batch in its own transaction
    for (final entry in batches.entries) {
      final batchId = entry.key;
      final batchChanges = entry.value;

      try {
        await _db.transaction(() async {
          // Check idempotency
          final existingBatch = await (_db.select(_db.processedBatches)
                ..where((tbl) => tbl.batchId.equals(batchId)))
              .getSingleOrNull();
          if (existingBatch != null) return;

          // Strict batch validation
          for (final change in batchChanges) {
            final operation = change['operation'];
            final table = change['table'];
            final payload = change['payload'];
            final version = change['version'];
            final updatedAt = change['updatedAt'];
            final entityId = change['id'] ?? change['entityId'];

            if (operation == null ||
                table == null ||
                payload == null ||
                version == null ||
                updatedAt == null ||
                entityId == null) {
              throw const FormatException('Invalid protocol schema in batch');
            }
            if (operation != 'create' &&
                operation != 'update' &&
                operation != 'delete' &&
                operation != 'restore' &&
                operation != 'upsert') {
              throw const FormatException('Invalid operation in batch');
            }

            if (payload is Map) {
              if (payload['id'] != null && payload['id'] != entityId) {
                throw const FormatException(
                  'Payload id does not match change id',
                );
              }
            }
          }

          // Order changes for FK integrity (pages -> collections/tags -> blocks -> attachments -> reminders -> junctions)
          final orderedChanges = _orderChangesForDependencies(batchChanges);

          for (final change in orderedChanges) {
            final remoteDeviceId = change['deviceId'] as String?;
            final table = change['table'] as String;
            final entityId = (change['id'] ?? change['entityId']) as String;
            final operation = change['operation'] as String;
            final rawPayload = change['payload'] as Map;
            final payload = Map<String, dynamic>.from(rawPayload);
            final version = change['version'] as int;
            final updatedAt = change['updatedAt'] as String;

            final resolution = await _conflictResolver.resolveConflict(
              table: table,
              entityId: entityId,
              operation: operation,
              remoteVersion: version,
              remoteUpdatedAtUtc: DateTime.parse(updatedAt).toUtc(),
              localDeviceId: syncState.deviceId,
              remoteDeviceId: remoteDeviceId ?? 'unknown',
            );

            if (resolution == ConflictResolution.applyRemote) {
              await _entityApplier.applyResolvedEntity(
                table,
                entityId,
                payload,
                operation: operation,
              );
            }
          }

          final remoteDeviceId = batchChanges.first['deviceId'] as String?;
          await _db.into(_db.processedBatches).insert(
                ProcessedBatchesCompanion(
                  batchId: Value(batchId),
                  deviceId: Value(remoteDeviceId ?? 'unknown'),
                  processedAt: Value(DateTime.now().toUtc()),
                ),
                mode: InsertMode.insertOrIgnore,
              );
        });
      } catch (e) {
        // Cursor Safety: stop at first failed batch and do not advance cursor.
        return Error(SyncFailure('Failed processing batch $batchId: $e'));
      }
    }

    // Process unbatched changes in dependency order
    final orderedUnbatched = _orderChangesForDependencies(unbatchedChanges);
    for (final change in orderedUnbatched) {
      try {
        await _db.transaction(() async {
          final remoteDeviceId = change['deviceId'] as String?;
          final table = change['table'] as String?;
          final entityId =
              change['id'] as String? ?? change['entityId'] as String?;
          final operation = change['operation'] as String?;
          final rawPayload = change['payload'];
          final payload = rawPayload is Map
              ? Map<String, dynamic>.from(rawPayload)
              : null;

          if (table != null &&
              entityId != null &&
              operation != null &&
              payload != null) {
            final version =
                change['version'] as int? ?? payload['version'] as int?;
            final updatedAtStr = change['updatedAt'] as String? ??
                payload['updatedAt'] as String?;

            if (version == null || updatedAtStr == null) {
              throw const FormatException(
                'Missing version or updatedAt in unbatched change',
              );
            }

            final resolution = await _conflictResolver.resolveConflict(
              table: table,
              entityId: entityId,
              operation: operation,
              remoteVersion: version,
              remoteUpdatedAtUtc: DateTime.parse(updatedAtStr).toUtc(),
              localDeviceId: syncState.deviceId,
              remoteDeviceId: remoteDeviceId ?? 'unknown',
            );

            if (resolution == ConflictResolution.applyRemote) {
              await _entityApplier.applyResolvedEntity(
                table,
                entityId,
                payload,
                operation: operation,
              );
            }
          }
        });
      } catch (e) {
        return Error(SyncFailure('Failed processing unbatched change: $e'));
      }
    }
    return const Success(null);
  }
}

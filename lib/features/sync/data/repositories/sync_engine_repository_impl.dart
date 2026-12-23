import 'dart:convert';
import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';
import 'package:ketion/core/utils/result.dart';
import 'package:ketion/core/errors/failures.dart';
import 'package:ketion/core/security/device_identity.dart';
import 'package:ketion/core/database/app_database.dart';
import 'package:ketion/features/auth/domain/services/auth_service.dart';
import 'package:ketion/features/pages/data/models/page_mapper.dart';
import 'package:ketion/features/blocks/data/models/block_mapper.dart';
import 'package:ketion/features/collections/data/models/collection_mapper.dart';
import 'package:ketion/features/tags/data/models/tag_mapper.dart';
import 'package:ketion/features/media/data/models/attachment_mapper.dart';
import 'package:ketion/features/media/domain/entities/attachment_upload_status.dart';
import 'package:ketion/features/reminders/data/models/reminder_mapper.dart';
import 'package:ketion/features/sync/data/providers/google_drive_sync_provider.dart';
import 'package:ketion/features/sync/domain/entities/sync_queue_item.dart';
import 'package:ketion/features/sync/domain/entities/sync_state_entity.dart';
import 'package:ketion/features/sync/domain/providers/sync_provider.dart';
import 'package:ketion/features/sync/domain/repositories/sync_engine_repository.dart';
import 'package:ketion/features/sync/domain/repositories/sync_queue_repository.dart';
import 'package:ketion/features/sync/domain/repositories/sync_state_repository.dart';
import 'package:ketion/features/sync/data/utils/conflict_resolver.dart';
import 'package:ketion/features/sync/data/utils/drive_constants.dart';
import 'package:ketion/features/sync/data/utils/sync_entity_applier.dart';

typedef SyncProgressCallback = void Function(double progress, String message);

class _DownloadedBatchOutcome {
  final List<Map<String, dynamic>> deferredChanges;
  final String? lastDeferredBatchId;
  final Object? lastDeferredError;

  const _DownloadedBatchOutcome({
    this.deferredChanges = const [],
    this.lastDeferredBatchId,
    this.lastDeferredError,
  });
}

class SyncEngineRepositoryImpl implements SyncEngineRepository {
  final SyncProvider _syncProvider;
  final AuthService _authService;
  final SyncQueueRepository _queueRepository;
  final SyncStateRepository _stateRepository;
  final ConflictResolver _conflictResolver;
  final SyncEntityApplier _entityApplier;
  final AppDatabase _db;
  final SyncProgressCallback? _onProgress;
  final Future<Result<bool>> Function()? _hasRemoteBatchesOverride;
  final bool Function()? _isCancelRequested;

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
    SyncProgressCallback? onProgress,
    Future<Result<bool>> Function()? hasRemoteBatchesOverride,
    bool Function()? isCancelRequested,
  })  : _syncProvider = syncProvider,
        _authService = authService,
        _queueRepository = queueRepository,
        _stateRepository = stateRepository,
        _conflictResolver = conflictResolver,
        _entityApplier = entityApplier,
        _db = db,
        _onProgress = onProgress,
        _hasRemoteBatchesOverride = hasRemoteBatchesOverride,
        _isCancelRequested = isCancelRequested;

  bool get _cancelled => _isCancelRequested?.call() == true;

  static const Result<void> _cancelledResult = Error(
    SyncFailure('Sync cancelled by user', isCancelled: true),
  );

  bool _isSyncing = false;

  void _reportProgress(double value, String message) {
    _onProgress?.call(value.clamp(0.0, 1.0), message);
  }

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

  Future<Result<bool>>? _checkRemoteHasBatches() {
    if (_hasRemoteBatchesOverride != null) {
      return _hasRemoteBatchesOverride!();
    }
    final provider = _syncProvider;
    if (provider is GoogleDriveSyncProvider) {
      return provider.hasAnyRemoteBatches();
    }
    return null;
  }

  List<T> _orderParentFirst<T>({
    required List<T> items,
    required String Function(T) getId,
    required String? Function(T) getParentId,
  }) {
    final byId = <String, T>{for (final item in items) getId(item): item};
    final ordered = <T>[];
    final visited = <String>{};
    final visiting = <String>{};

    void visit(T item) {
      final id = getId(item);
      if (visited.contains(id) || visiting.contains(id)) return;
      visiting.add(id);
      final parentId = getParentId(item);
      if (parentId != null && parentId != id) {
        final parent = byId[parentId];
        if (parent != null) {
          visit(parent);
        }
      }
      visiting.remove(id);
      visited.add(id);
      ordered.add(item);
    }

    for (final item in items) {
      visit(item);
    }
    return ordered;
  }

  /// Re-enqueues all local database rows when Google Drive's `Ketion/Database`
  /// folder is completely clean/empty so the local device automatically re-seeds
  /// Drive without needing a separate button.
  Future<int> _seedLocalDataIfAny() async {
    final pages = await _db.select(_db.pages).get();
    final collections = await _db.select(_db.collections).get();
    final tags = await _db.select(_db.tags).get();
    final blocks = await _db.select(_db.blocks).get();
    final attachments = await _db.select(_db.attachments).get();
    final reminders = await _db.select(_db.reminders).get();
    final pageCollections = await _db.select(_db.pageCollections).get();
    final pageTags = await _db.select(_db.pageTags).get();

    final totalLocalRows = pages.length +
        collections.length +
        tags.length +
        blocks.length +
        attachments.length +
        reminders.length +
        pageCollections.length +
        pageTags.length;

    if (totalLocalRows == 0) {
      return 0;
    }

    // Read cover_image_vertical_offset (added via ALTER TABLE outside Drift table class)
    final coverOffsets = <String, double>{};
    try {
      final rows = await _db
          .customSelect('SELECT id, cover_image_vertical_offset FROM pages')
          .get();
      for (final row in rows) {
        final offset = row.data['cover_image_vertical_offset'];
        if (offset is num) {
          coverOffsets[row.read<String>('id')] =
              offset.toDouble().clamp(0.0, 1.0);
        }
      }
    } catch (_) {}

    final activeQueueRows = await (_db.select(_db.syncQueue)
          ..where(
            (tbl) => tbl.status.isIn([
              SyncQueueItemStatus.pending.name,
              SyncQueueItemStatus.waiting.name,
              SyncQueueItemStatus.processing.name,
            ]),
          ))
        .get();
    final alreadyQueuedKeys = <String>{
      for (final q in activeQueueRows) '${q.entityTable}:${q.entityId}',
    };

    var seededCount = 0;
    final now = DateTime.now().toUtc();

    await _db.transaction(() async {
      // Clear stale processed batches since the remote Drive workspace is empty.
      await _db.delete(_db.processedBatches).go();

      Future<void> enqueueIfMissing({
        required String table,
        required String entityId,
        required Map<String, dynamic> payload,
        int? version,
        DateTime? updatedAt,
      }) async {
        if (alreadyQueuedKeys.contains('$table:$entityId')) return;
        await _db.into(_db.syncQueue).insert(
              SyncQueueCompanion.insert(
                id: const Uuid().v7(),
                entityTable: table,
                entityId: entityId,
                operation: 'create',
                payload: Value(jsonEncode(payload)),
                version: Value(version),
                updatedAt: Value(updatedAt?.toUtc()),
                createdAt: Value(now.add(Duration(microseconds: seededCount))),
                status: Value(SyncQueueItemStatus.pending.name),
              ),
            );
        seededCount++;
      }

      final orderedPages = _orderParentFirst(
        items: pages,
        getId: (p) => p.id,
        getParentId: (p) => p.parentPageId,
      );
      for (final page in orderedPages) {
        final json = page.toDomain().toJson();
        if (coverOffsets.containsKey(page.id)) {
          json['coverImageVerticalOffset'] = coverOffsets[page.id];
        }
        await enqueueIfMissing(
          table: 'pages',
          entityId: page.id,
          payload: json,
          version: page.version,
          updatedAt: page.updatedAt,
        );
      }

      for (final col in collections) {
        await enqueueIfMissing(
          table: 'collections',
          entityId: col.id,
          payload: col.toDomain().toJson(),
          version: col.version,
          updatedAt: col.updatedAt,
        );
      }

      for (final tag in tags) {
        await enqueueIfMissing(
          table: 'tags',
          entityId: tag.id,
          payload: tag.toDomain().toJson(),
          version: tag.version,
          updatedAt: tag.updatedAt,
        );
      }

      final orderedBlocks = _orderParentFirst(
        items: blocks,
        getId: (b) => b.id,
        getParentId: (b) => b.parentBlockId,
      );
      for (final block in orderedBlocks) {
        await enqueueIfMissing(
          table: 'blocks',
          entityId: block.id,
          payload: block.toDomain().toJson(),
          version: block.version,
          updatedAt: block.updatedAt,
        );
      }

      for (final att in attachments) {
        // Clear stale Drive IDs and reset local attachments to Pending so
        // binary files re-upload into the clean Drive workspace as well.
        var domainAtt = att.toDomain();
        if (att.localPath != null && !att.deleted) {
          domainAtt = domainAtt.copyWith(
            driveFileId: null,
            uploadStatus: AttachmentUploadStatus.pending,
          );
          await (_db.update(_db.attachments)
                ..where((t) => t.id.equals(att.id)))
              .write(
            AttachmentsCompanion(
              driveFileId: const Value(null),
              uploadStatus: Value(AttachmentUploadStatus.pending.value),
            ),
          );
        }
        await enqueueIfMissing(
          table: 'attachments',
          entityId: att.id,
          payload: domainAtt.toJson(),
          version: att.version,
          updatedAt: att.updatedAt,
        );
      }

      for (final rem in reminders) {
        await enqueueIfMissing(
          table: 'reminders',
          entityId: rem.id,
          payload: ReminderMapper.fromDb(rem).toJson(),
          version: rem.version,
          updatedAt: rem.updatedAt,
        );
      }

      for (final pc in pageCollections) {
        await enqueueIfMissing(
          table: 'page_collections',
          entityId: '${pc.pageId}:${pc.collectionId}',
          payload: {
            'pageId': pc.pageId,
            'collectionId': pc.collectionId,
          },
          version: 1,
          updatedAt: now,
        );
      }

      for (final pt in pageTags) {
        await enqueueIfMissing(
          table: 'page_tags',
          entityId: '${pt.pageId}:${pt.tagId}',
          payload: {
            'pageId': pt.pageId,
            'tagId': pt.tagId,
          },
          version: 1,
          updatedAt: now,
        );
      }
    });

    return seededCount;
  }

  Future<int> _countUploadableQueueItems() async {
    final now = DateTime.now().toUtc();
    final rows = await (_db.select(_db.syncQueue)
          ..where(
            (tbl) =>
                (tbl.status.equals(SyncQueueItemStatus.pending.name) |
                    tbl.status.equals(SyncQueueItemStatus.waiting.name) |
                    tbl.status.equals(SyncQueueItemStatus.processing.name)) &
                (tbl.nextRetryAt.isNull() |
                    tbl.nextRetryAt.isSmallerOrEqualValue(now)),
          ))
        .get();
    return rows.length;
  }

  Future<Result<void>> _runSyncCycle({
    required bool allowAuthRetry,
    bool allowDedupPush = true,
  }) async {
    // 1. Authenticate (force refresh on retry after HTTP 401)
    _reportProgress(0.02, 'Authenticating with Google...');
    final tokenResult = await _authService.getAccessToken(
      DriveConstants.oauthScopes,
      forceRefresh: !allowAuthRetry,
    );
    if (tokenResult is Error<String>) {
      return Error(tokenResult.failure);
    }
    final token = (tokenResult as Success<String>).value;

    // 2. Initialize provider
    _reportProgress(0.08, 'Connecting to Google Drive...');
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

    // 2b. Auto-detect a clean/empty Drive workspace and re-upload all local data
    final remoteCheckFuture = _checkRemoteHasBatches();
    if (remoteCheckFuture != null) {
      _reportProgress(0.14, 'Checking Google Drive...');
      final remoteCheck = await remoteCheckFuture;
      if (remoteCheck is Error<bool>) {
        if (allowAuthRetry && _isAuthFailure(remoteCheck.failure)) {
          return _runSyncCycle(allowAuthRetry: false);
        }
        return Error(remoteCheck.failure);
      }
      final hasRemote = (remoteCheck as Success<bool>).value;
      if (!hasRemote) {
        _reportProgress(0.18, 'Preparing local data for clean Drive...');
        final seeded = await _seedLocalDataIfAny();
        if (seeded > 0) {
          syncState = syncState.copyWith(lastDriveCursor: null);
          await _stateRepository.saveSyncState(syncState);
        }
      }
    }

    // 3. Drain local queue items (Upload all pending batches)
    const leaseDuration = Duration(minutes: 5);
    Failure? firstUploadFailure;
    final totalUploadItems = await _countUploadableQueueItems();
    var uploadedItemsCount = 0;

    if (totalUploadItems == 0) {
      _reportProgress(0.55, 'No local changes to upload');
    } else {
      _reportProgress(0.20, 'Uploading changes (0/$totalUploadItems)...');
    }

    for (var i = 0; i < _maxUploadBatchesPerSync; i++) {
      if (_cancelled) return _cancelledResult;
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

        uploadedItemsCount += claimedItems.length;
        final denominator = totalUploadItems > uploadedItemsCount
            ? totalUploadItems
            : uploadedItemsCount;
        final fraction =
            denominator > 0 ? uploadedItemsCount / denominator : 1.0;
        _reportProgress(
          0.20 + (0.35 * fraction),
          'Uploading changes ($uploadedItemsCount/$denominator)...',
        );
      } else if (uploadRes is Error<void>) {
        final failure = uploadRes.failure;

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
    _reportProgress(0.58, 'Checking for remote updates...');
    String? currentCursor = syncState.lastDriveCursor;
    bool hasMorePages = true;
    final deferredChanges = <Map<String, dynamic>>[];
    String? lastDeferredBatchId;
    Object? lastDeferredError;

    if (currentCursor == null) {
      final startTokenRes = await _syncProvider.getStartPageToken();
      if (startTokenRes is Error<String>) {
        if (allowAuthRetry && _isAuthFailure(startTokenRes.failure)) {
          return _runSyncCycle(allowAuthRetry: false);
        }
        return Error(startTokenRes.failure);
      }
      final bootstrapCursor = (startTokenRes as Success<String>).value;

      String? historyCursor;
      var historyPage = 0;
      do {
        if (_cancelled) return _cancelledResult;
        historyPage++;
        _reportProgress(
          (0.60 + (historyPage * 0.03)).clamp(0.60, 0.78),
          'Downloading Drive history (page $historyPage)...',
        );
        final historyRes =
            await _syncProvider.downloadHistoricalBatches(historyCursor);
        if (historyRes is Error<SyncDownloadResult>) {
          if (allowAuthRetry && _isAuthFailure(historyRes.failure)) {
            return _runSyncCycle(allowAuthRetry: false);
          }
          return Error(historyRes.failure);
        }

        final historyResult = (historyRes as Success<SyncDownloadResult>).value;
        final combinedHistory = <Map<String, dynamic>>[
          ...deferredChanges,
          ...historyResult.changes,
        ];
        deferredChanges.clear();
        final processResult = await _processDownloadedChanges(
          combinedHistory,
          syncState,
        );
        if (processResult is Error<_DownloadedBatchOutcome>) {
          return Error(processResult.failure);
        }
        final outcome =
            (processResult as Success<_DownloadedBatchOutcome>).value;
        deferredChanges.addAll(outcome.deferredChanges);
        lastDeferredBatchId = outcome.lastDeferredBatchId;
        lastDeferredError = outcome.lastDeferredError;

        final nextHistory = historyResult.nextCursor;
        if (nextHistory == historyCursor) break;
        historyCursor = nextHistory;
      } while (historyCursor != null);

      currentCursor = bootstrapCursor;
    }

    var deltaPage = 0;
    while (hasMorePages) {
      if (_cancelled) return _cancelledResult;
      deltaPage++;
      _reportProgress(
        (0.78 + (deltaPage * 0.02)).clamp(0.78, 0.84),
        'Downloading remote changes...',
      );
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

      final combinedChanges = <Map<String, dynamic>>[
        ...deferredChanges,
        ...changes,
      ];
      deferredChanges.clear();
      final processResult =
          await _processDownloadedChanges(combinedChanges, syncState);
      if (processResult is Error<_DownloadedBatchOutcome>) {
        return Error(processResult.failure);
      }
      final outcome = (processResult as Success<_DownloadedBatchOutcome>).value;
      deferredChanges.addAll(outcome.deferredChanges);
      lastDeferredBatchId = outcome.lastDeferredBatchId;
      lastDeferredError = outcome.lastDeferredError;

      final newCursor = downloadResult.nextCursor ?? currentCursor;
      final stuckCursor = newCursor == currentCursor && downloadResult.hasMore;
      hasMorePages = downloadResult.hasMore && !stuckCursor;

      // Only advance the persisted cursor once all deferred foreign-key batches
      // have been applied; otherwise the next sync must re-fetch them.
      if (deferredChanges.isEmpty &&
          (newCursor != syncState.lastDriveCursor ||
              newCursor != initialSavedCursor ||
              changes.isNotEmpty)) {
        syncState = syncState.copyWith(
          lastSyncTime: DateTime.now().toUtc(),
          lastDriveCursor: newCursor,
        );
        await _stateRepository.saveSyncState(syncState);
      }
      currentCursor = newCursor;
    }

    if (deferredChanges.isNotEmpty) {
      final batchLabel = lastDeferredBatchId ?? 'unbatched';
      return Error(
        SyncFailure(
          'Waiting for missing parent data for batch $batchLabel. '
          'Please sync your other device first, then retry. ($lastDeferredError)',
        ),
      );
    }

    // 5. Merge duplicate active collections created concurrently across devices.
    final mergedCollections = await deduplicateCollectionsByName();
    if (mergedCollections > 0 && allowDedupPush && !_cancelled) {
      return _runSyncCycle(
        allowAuthRetry: allowAuthRetry,
        allowDedupPush: false,
      );
    }

    // 6. Tombstone cleanup (retained safely)
    await _db.cleanupTombstones(retentionDays: 30);

    _reportProgress(0.85, 'Metadata synced');

    if (firstUploadFailure != null) {
      return Error(firstUploadFailure);
    }

    return const Success(null);
  }

  /// Deterministically merges active collections that share the same trimmed,
  /// case-insensitive name (e.g., created offline on iOS and Windows before
  /// syncing).
  ///
  /// The canonical winner is chosen by earliest `createdAt` (UTC), then
  /// lexicographically smallest `id`, so every device converges to the same
  /// collection ID regardless of sync order. Returns the number of duplicate
  /// collections merged and soft-deleted.
  Future<int> deduplicateCollectionsByName() async {
    final activeCollections = await (_db.select(_db.collections)
          ..where((tbl) => tbl.deleted.equals(false)))
        .get();
    if (activeCollections.length < 2) return 0;

    final grouped = <String, List<Collection>>{};
    for (final col in activeCollections) {
      final key = col.name.trim().toLowerCase();
      if (key.isEmpty) continue;
      grouped.putIfAbsent(key, () => []).add(col);
    }

    var mergedCount = 0;
    final now = DateTime.now().toUtc();

    for (final group in grouped.values) {
      if (group.length < 2) continue;

      group.sort((a, b) {
        final cmp = a.createdAt.toUtc().compareTo(b.createdAt.toUtc());
        if (cmp != 0) return cmp;
        return a.id.compareTo(b.id);
      });

      final winner = group.first;
      final duplicates = group.skip(1).toList();

      await _db.transaction(() async {
        final existingWinnerLinks = await (_db.select(_db.pageCollections)
              ..where((tbl) => tbl.collectionId.equals(winner.id)))
            .get();
        final winnerPageIds = existingWinnerLinks.map((e) => e.pageId).toSet();

        for (final dup in duplicates) {
          final dupLinks = await (_db.select(_db.pageCollections)
                ..where((tbl) => tbl.collectionId.equals(dup.id)))
              .get();

          for (final link in dupLinks) {
            if (!winnerPageIds.contains(link.pageId)) {
              await _db.into(_db.pageCollections).insert(
                    PageCollectionsCompanion.insert(
                      pageId: link.pageId,
                      collectionId: winner.id,
                    ),
                    mode: InsertMode.insertOrIgnore,
                  );
              winnerPageIds.add(link.pageId);
              await _queueRepository.enqueueOrCoalesce(
                SyncQueueItem(
                  id: const Uuid().v7(),
                  entityTable: 'page_collections',
                  entityId: '${link.pageId}:${winner.id}',
                  operation: 'create',
                  payload: jsonEncode({
                    'pageId': link.pageId,
                    'collectionId': winner.id,
                  }),
                  batchId: null,
                  version: 1,
                  updatedAt: now,
                  createdAt: now,
                ),
              );
            }

            await (_db.delete(_db.pageCollections)
                  ..where(
                    (tbl) =>
                        tbl.pageId.equals(link.pageId) &
                        tbl.collectionId.equals(dup.id),
                  ))
                .go();
            await _queueRepository.enqueueOrCoalesce(
              SyncQueueItem(
                id: const Uuid().v7(),
                entityTable: 'page_collections',
                entityId: '${link.pageId}:${dup.id}',
                operation: 'delete',
                payload: jsonEncode({
                  'pageId': link.pageId,
                  'collectionId': dup.id,
                }),
                batchId: null,
                version: 1,
                updatedAt: now,
                createdAt: now,
              ),
            );
          }

          final tombstone = dup.toDomain().copyWith(
                deleted: true,
                version: dup.version + 1,
                updatedAt: now,
              );
          await (_db.update(_db.collections)
                ..where((tbl) => tbl.id.equals(dup.id)))
              .write(tombstone.toCompanion());
          await _queueRepository.enqueueOrCoalesce(
            SyncQueueItem(
              id: const Uuid().v7(),
              entityTable: 'collections',
              entityId: dup.id,
              operation: 'delete',
              payload: jsonEncode(tombstone.toJson()),
              batchId: null,
              version: tombstone.version,
              updatedAt: tombstone.updatedAt,
              createdAt: now,
            ),
          );
          mergedCount++;
        }
      });
    }

    return mergedCount;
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

  bool _isForeignKeyConstraintError(Object error) {
    final text = error.toString();
    return text.contains('FOREIGN KEY constraint failed') ||
        text.contains('SqliteException(787)') ||
        text.contains('code 787');
  }

  Future<bool> _applyBatchTransaction({
    required String batchId,
    required List<Map<String, dynamic>> batchChanges,
    required SyncStateEntity syncState,
  }) async {
    var appliedAnyRow = false;
    await _db.transaction(() async {
      final existingBatch = await (_db.select(_db.processedBatches)
            ..where((tbl) => tbl.batchId.equals(batchId)))
          .getSingleOrNull();
      if (existingBatch != null) return;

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
          appliedAnyRow = true;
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
    return appliedAnyRow;
  }

  Future<bool> _applyUnbatchedTransaction({
    required Map<String, dynamic> change,
    required SyncStateEntity syncState,
  }) async {
    var applied = false;
    await _db.transaction(() async {
      final remoteDeviceId = change['deviceId'] as String?;
      final table = change['table'] as String?;
      final entityId = change['id'] as String? ?? change['entityId'] as String?;
      final operation = change['operation'] as String?;
      final rawPayload = change['payload'];
      final payload =
          rawPayload is Map ? Map<String, dynamic>.from(rawPayload) : null;

      if (table != null &&
          entityId != null &&
          operation != null &&
          payload != null) {
        final version =
            change['version'] as int? ?? payload['version'] as int?;
        final updatedAtStr =
            change['updatedAt'] as String? ?? payload['updatedAt'] as String?;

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
          applied = true;
        }
      }
    });
    return applied;
  }

  Future<Result<_DownloadedBatchOutcome>> _processDownloadedChanges(
    List<Map<String, dynamic>> changes,
    SyncStateEntity syncState,
  ) async {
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

    var remainingBatches =
        List<MapEntry<String, List<Map<String, dynamic>>>>.from(
      batches.entries,
    );
    var remainingUnbatched = _orderChangesForDependencies(unbatchedChanges);

    var madeProgress = true;
    String? lastDeferredBatchId;
    Object? lastDeferredError;

    // Retry batches/changes that fail due to missing foreign-key parents so
    // out-of-order batches (e.g., block update arriving before page create)
    // converge cleanly regardless of Drive listing order.
    while ((remainingBatches.isNotEmpty || remainingUnbatched.isNotEmpty) &&
        madeProgress) {
      madeProgress = false;
      final nextBatches = <MapEntry<String, List<Map<String, dynamic>>>>[];
      final nextUnbatched = <Map<String, dynamic>>[];
      lastDeferredBatchId = null;
      lastDeferredError = null;

      for (final entry in remainingBatches) {
        try {
          final applied = await _applyBatchTransaction(
            batchId: entry.key,
            batchChanges: entry.value,
            syncState: syncState,
          );
          if (applied) madeProgress = true;
        } catch (e) {
          if (_isForeignKeyConstraintError(e)) {
            nextBatches.add(entry);
            lastDeferredBatchId = entry.key;
            lastDeferredError = e;
          } else {
            return Error(
              SyncFailure('Failed processing batch ${entry.key}: $e'),
            );
          }
        }
      }

      for (final change in remainingUnbatched) {
        try {
          final applied = await _applyUnbatchedTransaction(
            change: change,
            syncState: syncState,
          );
          if (applied) madeProgress = true;
        } catch (e) {
          if (_isForeignKeyConstraintError(e)) {
            nextUnbatched.add(change);
            lastDeferredBatchId ??= 'unbatched';
            lastDeferredError ??= e;
          } else {
            return Error(
              SyncFailure('Failed processing unbatched change: $e'),
            );
          }
        }
      }

      remainingBatches = nextBatches;
      remainingUnbatched = nextUnbatched;
    }

    final deferredChanges = <Map<String, dynamic>>[
      for (final entry in remainingBatches) ...entry.value,
      ...remainingUnbatched,
    ];
    return Success(
      _DownloadedBatchOutcome(
        deferredChanges: deferredChanges,
        lastDeferredBatchId: lastDeferredBatchId,
        lastDeferredError: lastDeferredError,
      ),
    );
  }
}

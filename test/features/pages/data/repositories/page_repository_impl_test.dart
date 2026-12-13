import 'dart:convert';
import 'dart:io' as io;
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:ketion/core/database/app_database.dart';
import 'package:ketion/features/media/data/services/attachment_storage_service.dart';
import 'package:ketion/features/media/data/services/checksum_service.dart';
import 'package:ketion/features/pages/data/repositories/page_repository_impl.dart';
import 'package:ketion/features/pages/domain/entities/page.dart' as domain;
import 'package:ketion/features/sync/data/repositories/sync_queue_repository_impl.dart';
import 'package:ketion/features/sync/domain/entities/sync_queue_item.dart';
import 'package:ketion/features/sync/domain/repositories/sync_queue_repository.dart';
import 'package:ketion/core/errors/failures.dart';
import 'package:ketion/core/utils/result.dart';
import 'package:ketion/core/utils/logger.dart';

class _MockPathProviderPlatform extends Fake
    with MockPlatformInterfaceMixin
    implements PathProviderPlatform {
  final io.Directory tempDir;
  _MockPathProviderPlatform(this.tempDir);

  @override
  Future<String?> getApplicationSupportPath() async => tempDir.path;
}

class _FailingSyncQueueRepository implements SyncQueueRepository {
  @override
  Future<Result<void>> enqueue(SyncQueueItem item) async =>
      const Error(StorageFailure('Queue unavailable'));

  @override
  Future<Result<void>> enqueueOrCoalesce(SyncQueueItem item) => enqueue(item);

  @override
  Future<Result<List<SyncQueueItem>>> claimNextBatch({
    int limit = 50,
    required Duration leaseDuration,
  }) =>
      throw UnimplementedError();

  @override
  Future<Result<void>> clearCompleted() => throw UnimplementedError();

  @override
  Future<Result<SyncQueueItem?>> findPendingItem(
    String table,
    String entityId,
  ) =>
      throw UnimplementedError();

  @override
  Future<Result<void>> updateStatus(
    String id,
    SyncQueueItemStatus status, {
    int? attemptCount,
    DateTime? lastAttemptAt,
    DateTime? nextRetryAt,
    DateTime? leaseUntil,
    String? lastError,
  }) =>
      throw UnimplementedError();
}

void main() {
  late AppDatabase database;
  late PageRepositoryImpl repository;

  setUp(() {
    database = AppDatabase.forTesting(NativeDatabase.memory());
    final syncQueue = SyncQueueRepositoryImpl(database);
    repository = PageRepositoryImpl(database, syncQueue, AppLogger());
  });

  tearDown(() async {
    await database.close();
  });

  group('PageRepositoryImpl - Atomicity & Sync Queue', () {
    test(
        'createPage creates page, initial block and sync_queue entries atomically',
        () async {
      final newPage = domain.Page(
        id: 'page1',
        title: 'Test Page',
        createdAt: DateTime.now(),
        updatedAt: DateTime.now(),
      );

      await repository.createPage(newPage);

      // Verify Page exists and version is 1
      final pageInDb = await (database.select(database.pages)
            ..where((t) => t.id.equals('page1')))
          .getSingle();
      expect(pageInDb.title, 'Test Page');
      expect(pageInDb.version, 1);

      // Verify Initial Block exists
      final blocksInDb = await (database.select(database.blocks)
            ..where((t) => t.pageId.equals('page1')))
          .get();
      expect(blocksInDb.length, 1);
      final initialBlock = blocksInDb.first;
      expect(initialBlock.type, 'text');
      expect(initialBlock.version, 1);

      // Verify sync_queue entries exist
      final queueItems = await database.select(database.syncQueue).get();
      // Should have 2 entries: 1 for page create, 1 for block create
      expect(queueItems.length, 2);

      final pageQueueItem =
          queueItems.firstWhere((item) => item.entityTable == 'pages');
      expect(pageQueueItem.entityId, 'page1');
      expect(pageQueueItem.operation, 'create');
      expect(pageQueueItem.status, 'pending');

      final blockQueueItem =
          queueItems.firstWhere((item) => item.entityTable == 'blocks');
      expect(blockQueueItem.entityId, initialBlock.id);
      expect(blockQueueItem.operation, 'create');
      expect(blockQueueItem.status, 'pending');
    });

    test('updatePage bumps version and creates sync_queue entry', () async {
      final page = domain.Page(
        id: 'page1',
        title: 'Test Page',
        createdAt: DateTime.now(),
        updatedAt: DateTime.now(),
      );

      await repository.createPage(page);

      final updatedPage = page.copyWith(title: 'Updated Page');
      await repository.updatePage(updatedPage);

      final pageInDb = await (database.select(database.pages)
            ..where((t) => t.id.equals('page1')))
          .getSingle();
      expect(pageInDb.title, 'Updated Page');
      expect(pageInDb.version, 2);

      final queueItems = await (database.select(database.syncQueue)
            ..where((t) => t.entityId.equals('page1')))
          .get();

      // Coalesced into a single 'create' due to sync queue coalescing logic
      expect(queueItems.length, 1);
      expect(queueItems.first.operation, 'create');

      // Check payload contains updated title
      final payload =
          jsonDecode(queueItems.first.payload!) as Map<String, dynamic>;
      expect(payload['title'], 'Updated Page');
      expect(payload['version'], 2);
    });

    test('rolls back page and initial block when queue insertion fails',
        () async {
      final failingRepository = PageRepositoryImpl(
        database,
        _FailingSyncQueueRepository(),
        AppLogger(),
      );
      final page = domain.Page(
        id: 'queue-failure-page',
        title: '',
        createdAt: DateTime.now(),
        updatedAt: DateTime.now(),
      );

      final result = await failingRepository.createPage(page);

      expect(result, isA<Error<void>>());
      expect(await database.select(database.pages).get(), isEmpty);
      expect(await database.select(database.blocks).get(), isEmpty);
      expect(await database.select(database.syncQueue).get(), isEmpty);
    });

    test('rolls back updates and deletes when queue insertion fails', () async {
      final page = domain.Page(
        id: 'rollback-update-page',
        title: 'Original',
        createdAt: DateTime.now(),
        updatedAt: DateTime.now(),
      );
      await repository.createPage(page);
      final failingRepository = PageRepositoryImpl(
        database,
        _FailingSyncQueueRepository(),
        AppLogger(),
      );

      expect(
        await failingRepository.updatePage(page.copyWith(title: 'Changed')),
        isA<Error<void>>(),
      );
      expect(
        await failingRepository.deletePage(page.id),
        isA<Error<void>>(),
      );

      final stored = await (database.select(database.pages)
            ..where((t) => t.id.equals(page.id)))
          .getSingle();
      expect(stored.title, 'Original');
      expect(stored.deleted, isFalse);
      expect(stored.version, 1);
    });

    test('permanentlyDeletePage soft-deletes attachments for Drive cleanup and removes local files', () async {
      final tempDir =
          await io.Directory.systemTemp.createTemp('page_perm_delete_');
      addTearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });
      PathProviderPlatform.instance = _MockPathProviderPlatform(tempDir);

      final storageService = AttachmentStorageService(ChecksumService());
      final syncQueue = SyncQueueRepositoryImpl(database);
      final repoWithStorage = PageRepositoryImpl(
        database,
        syncQueue,
        AppLogger(),
        storageService: storageService,
      );

      final sourceFile = io.File('${tempDir.path}/sample.txt');
      await sourceFile.writeAsString('trash cleanup content');
      final saved = await storageService.saveAttachment(
        PlatformFile(
          name: 'sample.txt',
          path: sourceFile.path,
          size: await sourceFile.length(),
        ),
        generateThumbnail: false,
        compressImage: false,
      );
      final absPath = await storageService.resolvePath(saved.relativePath);
      expect(await io.File(absPath).exists(), isTrue);

      final now = DateTime.now().toUtc();
      await repoWithStorage.createPage(
        domain.Page(
          id: 'trash-page',
          title: 'To Delete',
          createdAt: now,
          updatedAt: now,
        ),
      );
      await database.into(database.blocks).insert(
            BlocksCompanion.insert(
              id: 'trash-media-block',
              pageId: 'trash-page',
              type: 'file',
              position: 1.0,
              data: '{"attachmentId":"trash-att"}',
              createdAt: now,
              updatedAt: now,
            ),
          );
      await database.into(database.attachments).insert(
            AttachmentsCompanion.insert(
              id: 'trash-att',
              blockId: 'trash-media-block',
              driveFileId: const Value('drive-trash-file'),
              localPath: Value(saved.relativePath),
              mimeType: 'text/plain',
              checksumSha256: Value(saved.hash),
              fileSize: await sourceFile.length(),
              uploadStatus: const Value('Uploaded'),
              createdAt: Value(now),
              updatedAt: Value(now),
            ),
          );

      await repoWithStorage.deletePage('trash-page');
      final res = await repoWithStorage.permanentlyDeletePage('trash-page');
      expect(res.isSuccess, isTrue);

      expect(await io.File(absPath).exists(), isFalse);
      final attRow = await (database.select(database.attachments)
            ..where((t) => t.id.equals('trash-att')))
          .getSingle();
      expect(attRow.deleted, isTrue);
      expect(attRow.driveFileId, 'drive-trash-file');

      final deleteQueue = await (database.select(database.syncQueue)
            ..where(
              (t) =>
                  t.entityTable.equals('attachments') &
                  t.entityId.equals('trash-att'),
            ))
          .getSingle();
      expect(deleteQueue.operation, 'delete');
    });
  });
}

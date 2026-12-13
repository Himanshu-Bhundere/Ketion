import 'dart:convert';
import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../../../../core/database/app_database.dart';
import '../../../../core/errors/failures.dart';
import '../../../../core/utils/logger.dart';
import '../../../../core/utils/result.dart';
import '../../domain/entities/page.dart' as domain;
import '../../domain/repositories/page_repository.dart';
import '../../../sync/domain/repositories/sync_queue_repository.dart';
import '../../../sync/domain/entities/sync_queue_item.dart';
import '../../../blocks/domain/entities/block.dart' as block_domain;
import '../../../blocks/data/models/block_mapper.dart';
import '../../../media/data/models/attachment_mapper.dart';
import '../../../media/data/services/attachment_storage_service.dart';
import '../models/page_mapper.dart';

class PageRepositoryImpl implements PageRepository {
  final AppDatabase _db;
  final SyncQueueRepository _syncQueue;
  final AppLogger _logger;
  final AttachmentStorageService? _storageService;

  PageRepositoryImpl(
    this._db,
    this._syncQueue,
    this._logger, {
    AttachmentStorageService? storageService,
  }) : _storageService = storageService;

  Future<void> _enqueueOrThrow(SyncQueueItem item) async {
    final result = await _syncQueue.enqueueOrCoalesce(item);
    if (result is Error<void>) {
      throw result.failure;
    }
  }

  @override
  Future<Result<void>> createPage(
    domain.Page page, {
    String initialBlockType = 'text',
  }) async {
    try {
      final now = DateTime.now().toUtc();
      final newPage = page.copyWith(
        version: 1,
        createdAt: now,
        updatedAt: now,
      );

      late final block_domain.Block initialBlock;
      if (initialBlockType == 'checklist') {
        initialBlock = block_domain.Block(
          id: const Uuid().v7(),
          pageId: newPage.id,
          type: 'list',
          position: 0,
          data: jsonEncode({
            'runtimeType': 'list',
            'spans': <dynamic>[],
            'listType': 'checklist',
            'checked': false,
            'isExpanded': false,
          }),
          createdAt: DateTime.now().toUtc(),
          updatedAt: DateTime.now().toUtc(),
          version: 1,
        );
      } else {
        initialBlock = block_domain.Block(
          id: const Uuid().v7(),
          pageId: newPage.id,
          type: 'text',
          position: 0,
          data: jsonEncode({
            'runtimeType': 'text',
            'spans': <dynamic>[],
            'headingLevel': 0,
          }),
          createdAt: DateTime.now().toUtc(),
          updatedAt: DateTime.now().toUtc(),
          version: 1,
        );
      }

      await _db.transaction(() async {
        await _db.into(_db.pages).insert(newPage.toCompanion());
        await _db.into(_db.blocks).insert(initialBlock.toCompanion());

        await _enqueueOrThrow(
          SyncQueueItem(
            id: const Uuid().v7(),
            entityTable: 'pages',
            entityId: newPage.id,
            operation: 'create',
            payload: jsonEncode(newPage.toJson()),
            batchId: null,
            version: newPage.version,
            updatedAt: newPage.updatedAt,
            createdAt: DateTime.now().toUtc(),
          ),
        );

        await _enqueueOrThrow(
          SyncQueueItem(
            id: const Uuid().v7(),
            entityTable: 'blocks',
            entityId: initialBlock.id,
            operation: 'create',
            payload: jsonEncode(initialBlock.toJson()),
            batchId: null,
            version: initialBlock.version,
            updatedAt: initialBlock.updatedAt,
            createdAt: DateTime.now().toUtc(),
          ),
        );
      });
      return const Success(null);
    } catch (e, stackTrace) {
      _logger.e('Failed to create page', e, stackTrace);
      return Error(StorageFailure(e.toString()));
    }
  }

  @override
  Future<Result<domain.Page>> getPage(String id) async {
    try {
      final pageRecord = await (_db.select(_db.pages)
            ..where((t) => t.id.equals(id)))
          .getSingleOrNull();
      if (pageRecord == null) {
        return const Error(StorageFailure('Page not found'));
      }
      return Success(pageRecord.toDomain());
    } catch (e, stackTrace) {
      _logger.e('Failed to get page', e, stackTrace);
      return Error(StorageFailure(e.toString()));
    }
  }

  @override
  Future<Result<void>> updatePage(domain.Page page) async {
    try {
      await _db.transaction(() async {
        final existingRecord = await (_db.select(_db.pages)
              ..where((t) => t.id.equals(page.id)))
            .getSingleOrNull();
        if (existingRecord == null) {
          throw Exception('Page not found');
        }

        final newVersion = existingRecord.version + 1;
        final newPage = page.copyWith(
          version: newVersion,
          updatedAt: DateTime.now().toUtc(),
        );

        final updatedRows = await (_db.update(_db.pages)
              ..where((t) => t.id.equals(newPage.id)))
            .write(newPage.toCompanion());

        if (updatedRows > 0) {
          await _enqueueOrThrow(
            SyncQueueItem(
              id: const Uuid().v7(),
              entityTable: 'pages',
              entityId: newPage.id,
              operation: 'update',
              payload: jsonEncode(newPage.toJson()),
              batchId: null,
              version: newPage.version,
              updatedAt: newPage.updatedAt,
              createdAt: DateTime.now().toUtc(),
            ),
          );
        }
      });
      return const Success(null);
    } catch (e, stackTrace) {
      _logger.e('Failed to update page', e, stackTrace);
      return Error(StorageFailure(e.toString()));
    }
  }

  @override
  Future<Result<void>> deletePage(String id) async {
    try {
      final pageRecord = await getPage(id);
      if (pageRecord is Error) {
        return const Success(null);
      }
      final page = (pageRecord as Success<domain.Page>).value;

      await _db.transaction(() async {
        final existingRecord = await (_db.select(_db.pages)
              ..where((t) => t.id.equals(id)))
            .getSingleOrNull();
        if (existingRecord == null) {
          return;
        }

        final now = DateTime.now().toUtc();
        final newVersion = existingRecord.version + 1;
        final newPage = page.copyWith(
          deleted: true,
          deletedAt: now,
          version: newVersion,
          updatedAt: now,
        );

        final updatedRows = await (_db.update(_db.pages)
              ..where((t) => t.id.equals(id)))
            .write(newPage.toCompanion());

        if (updatedRows > 0) {
          await _enqueueOrThrow(
            SyncQueueItem(
              id: const Uuid().v7(),
              entityTable: 'pages',
              entityId: id,
              operation: 'delete',
              payload: jsonEncode(newPage.toJson()),
              batchId: null,
              version: newPage.version,
              updatedAt: newPage.updatedAt,
              createdAt: DateTime.now().toUtc(),
            ),
          );
        }
      });
      return const Success(null);
    } catch (e, stackTrace) {
      _logger.e('Failed to delete page', e, stackTrace);
      return Error(StorageFailure(e.toString()));
    }
  }

  @override
  Future<Result<List<domain.Page>>> getRecentPages() async {
    try {
      final records = await (_db.select(_db.pages)
            ..where((t) => t.deleted.equals(false))
            ..where((t) => t.isArchived.equals(false))
            ..where((t) => t.isTemplate.equals(false))
            ..orderBy([
              (t) => OrderingTerm(
                    expression: t.updatedAt,
                    mode: OrderingMode.desc,
                  ),
            ])
            ..limit(20))
          .get();
      return Success(records.map((r) => r.toDomain()).toList());
    } catch (e, stackTrace) {
      _logger.e('Failed to get recent pages', e, stackTrace);
      return Error(StorageFailure(e.toString()));
    }
  }

  @override
  Future<Result<List<domain.Page>>> getAllPages() async {
    try {
      final records = await (_db.select(_db.pages)
            ..where((t) => t.deleted.equals(false))
            ..where((t) => t.isArchived.equals(false))
            ..where((t) => t.isTemplate.equals(false))
            ..orderBy([
              (t) => OrderingTerm(
                    expression: t.updatedAt,
                    mode: OrderingMode.desc,
                  ),
            ]))
          .get();

      return Success(
        records.map((record) => record.toDomain()).toList(),
      );
    } catch (e, stackTrace) {
      _logger.e('Failed to get all pages', e, stackTrace);
      return Error(StorageFailure(e.toString()));
    }
  }

  @override
  Future<Result<List<domain.Page>>> getFavoritePages() async {
    try {
      final records = await (_db.select(_db.pages)
            ..where((t) => t.isFavorite.equals(true))
            ..where((t) => t.deleted.equals(false))
            ..where((t) => t.isTemplate.equals(false))
            ..orderBy([
              (t) => OrderingTerm(
                    expression: t.updatedAt,
                    mode: OrderingMode.desc,
                  ),
            ]))
          .get();
      return Success(records.map((r) => r.toDomain()).toList());
    } catch (e, stackTrace) {
      _logger.e('Failed to get favorite pages', e, stackTrace);
      return Error(StorageFailure(e.toString()));
    }
  }

  @override
  Future<Result<List<domain.Page>>> getChildPages(String parentId) async {
    try {
      final records = await (_db.select(_db.pages)
            ..where((t) => t.parentPageId.equals(parentId))
            ..where((t) => t.deleted.equals(false))
            ..orderBy([
              (t) => OrderingTerm(
                    expression: t.createdAt,
                    mode: OrderingMode.asc,
                  ),
            ]))
          .get();
      return Success(records.map((r) => r.toDomain()).toList());
    } catch (e, stackTrace) {
      _logger.e('Failed to get child pages', e, stackTrace);
      return Error(StorageFailure(e.toString()));
    }
  }

  @override
  Future<Result<List<domain.Page>>> getTemplatePages() async {
    try {
      final records = await (_db.select(_db.pages)
            ..where((t) => t.isTemplate.equals(true))
            ..where((t) => t.deleted.equals(false))
            ..orderBy([
              (t) => OrderingTerm(
                    expression: t.updatedAt,
                    mode: OrderingMode.desc,
                  ),
            ]))
          .get();
      return Success(records.map((r) => r.toDomain()).toList());
    } catch (e, stackTrace) {
      _logger.e('Failed to get template pages', e, stackTrace);
      return Error(StorageFailure(e.toString()));
    }
  }

  @override
  Future<Result<void>> restorePage(String id) async {
    try {
      await _db.transaction(() async {
        final existingRecord = await (_db.select(_db.pages)
              ..where((t) => t.id.equals(id) & t.deleted.equals(true)))
            .getSingleOrNull();

        if (existingRecord == null) {
          throw StateError('Deleted note not found');
        }

        final now = DateTime.now().toUtc();
        final restored = existingRecord.toDomain().copyWith(
              deleted: false,
              deletedAt: null,
              version: existingRecord.version + 1,
              updatedAt: now,
            );

        await (_db.update(_db.pages)..where((t) => t.id.equals(id)))
            .write(restored.toCompanion());

        await _enqueueOrThrow(
          SyncQueueItem(
            id: const Uuid().v7(),
            entityTable: 'pages',
            entityId: id,
            operation: 'update',
            payload: jsonEncode(restored.toJson()),
            batchId: null,
            version: restored.version,
            updatedAt: restored.updatedAt,
            createdAt: now,
          ),
        );
      });

      return const Success(null);
    } catch (e, stackTrace) {
      _logger.e('Failed to restore page', e, stackTrace);
      return Error(StorageFailure(e.toString()));
    }
  }

  Future<List<AttachmentData>> _collectAndSoftDeletePageAttachments(
    List<Page> targetPages,
  ) async {
    if (targetPages.isEmpty) return const [];

    final pageIds = targetPages.map((p) => p.id).toSet();
    final coverIds = targetPages
        .map((p) => p.coverImage)
        .whereType<String>()
        .where((id) => id.isNotEmpty)
        .toSet();
    final coverBlockIds = pageIds.map((id) => 'page-cover:$id').toSet();

    final blockRows = await (_db.select(_db.blocks)
          ..where((t) => t.pageId.isIn(pageIds)))
        .get();
    final blockIds = blockRows.map((b) => b.id).toSet();

    final allAttachments = await _db.select(_db.attachments).get();
    final matching = allAttachments.where((att) {
      if (att.deleted) return false;
      return blockIds.contains(att.blockId) ||
          coverBlockIds.contains(att.blockId) ||
          coverIds.contains(att.id);
    }).toList();

    final now = DateTime.now().toUtc();
    for (final att in matching) {
      final newVersion = att.version + 1;
      await (_db.update(_db.attachments)..where((t) => t.id.equals(att.id)))
          .write(
        AttachmentsCompanion(
          deleted: const Value(true),
          version: Value(newVersion),
          updatedAt: Value(now),
        ),
      );

      final updatedDomain = att.toDomain().copyWith(
            deleted: true,
            version: newVersion,
            updatedAt: now,
          );
      await _enqueueOrThrow(
        SyncQueueItem(
          id: const Uuid().v7(),
          entityTable: 'attachments',
          entityId: att.id,
          operation: 'delete',
          payload: jsonEncode(updatedDomain.toJson()),
          batchId: null,
          version: newVersion,
          updatedAt: now,
          createdAt: now,
        ),
      );
    }

    return matching;
  }

  Future<void> _deleteUnreferencedAttachmentFiles(
    List<AttachmentData> deletedAttachments,
  ) async {
    final storage = _storageService;
    if (storage == null || deletedAttachments.isEmpty) return;

    final activeRows = await (_db.select(_db.attachments)
          ..where((t) => t.deleted.equals(false)))
        .get();
    final activePaths = <String>{};
    for (final row in activeRows) {
      if (row.localPath != null && row.localPath!.isNotEmpty) {
        activePaths.add(row.localPath!.replaceAll('\\', '/'));
      }
      if (row.thumbnailPath != null && row.thumbnailPath!.isNotEmpty) {
        activePaths.add(row.thumbnailPath!.replaceAll('\\', '/'));
      }
    }

    final deletedPaths = <String>{};
    for (final att in deletedAttachments) {
      if (att.localPath != null && att.localPath!.isNotEmpty) {
        deletedPaths.add(att.localPath!.replaceAll('\\', '/'));
      }
      if (att.thumbnailPath != null && att.thumbnailPath!.isNotEmpty) {
        deletedPaths.add(att.thumbnailPath!.replaceAll('\\', '/'));
      }
    }

    for (final path in deletedPaths) {
      if (!activePaths.contains(path)) {
        await storage.deleteFile(path);
      }
    }
  }

  @override
  Future<Result<void>> permanentlyDeletePage(String id) async {
    try {
      List<AttachmentData> deletedAttachments = const [];
      await _db.transaction(() async {
        final targetPages = await (_db.select(_db.pages)
              ..where((t) => t.id.equals(id)))
            .get();
        deletedAttachments =
            await _collectAndSoftDeletePageAttachments(targetPages);
        await (_db.delete(_db.pages)..where((t) => t.id.equals(id))).go();
      });
      await _deleteUnreferencedAttachmentFiles(deletedAttachments);
      return const Success(null);
    } catch (e, stackTrace) {
      _logger.e('Failed to permanently delete page', e, stackTrace);
      return Error(StorageFailure(e.toString()));
    }
  }

  @override
  Future<Result<void>> emptyTrash() async {
    try {
      List<AttachmentData> deletedAttachments = const [];
      await _db.transaction(() async {
        final targetPages = await (_db.select(_db.pages)
              ..where((t) => t.deleted.equals(true)))
            .get();
        deletedAttachments =
            await _collectAndSoftDeletePageAttachments(targetPages);
        await (_db.delete(_db.pages)..where((t) => t.deleted.equals(true)))
            .go();
      });
      await _deleteUnreferencedAttachmentFiles(deletedAttachments);
      return const Success(null);
    } catch (e, stackTrace) {
      _logger.e('Failed to empty trash', e, stackTrace);
      return Error(StorageFailure(e.toString()));
    }
  }

  @override
  Future<Result<List<domain.Page>>> getDeletedPages() async {
    try {
      final records = await (_db.select(_db.pages)
            ..where((t) => t.deleted.equals(true))
            ..orderBy([
              (t) => OrderingTerm(
                    expression: t.deletedAt,
                    mode: OrderingMode.desc,
                  ),
              (t) => OrderingTerm(
                    expression: t.updatedAt,
                    mode: OrderingMode.desc,
                  ),
            ]))
          .get();
      return Success(records.map((r) => r.toDomain()).toList());
    } catch (e, stackTrace) {
      _logger.e('Failed to get deleted pages', e, stackTrace);
      return Error(StorageFailure(e.toString()));
    }
  }

  @override
  Future<Result<void>> updateCoverPosition(String pageId, double offset) async {
    try {
      final clampedOffset = offset.clamp(0.0, 1.0);
      await _db.transaction(() async {
        final existingRecord = await (_db.select(_db.pages)
              ..where((t) => t.id.equals(pageId)))
            .getSingleOrNull();
        if (existingRecord == null) {
          throw Exception('Page not found');
        }

        final now = DateTime.now().toUtc();
        final newVersion = existingRecord.version + 1;

        final updatedCompanion = PagesCompanion(
          version: Value(newVersion),
          updatedAt: Value(now),
        );

        await (_db.update(_db.pages)..where((t) => t.id.equals(pageId)))
            .write(updatedCompanion);

        await _db.customUpdate(
          'UPDATE pages SET cover_image_vertical_offset = ? WHERE id = ?',
          variables: [
            Variable.withReal(clampedOffset),
            Variable.withString(pageId),
          ],
          updates: {_db.pages},
        );

        final pageDomain = existingRecord.toDomain().copyWith(
              version: newVersion,
              updatedAt: now,
            );
        final payload = pageDomain.toJson();
        payload['coverImageVerticalOffset'] = clampedOffset;

        await _enqueueOrThrow(
          SyncQueueItem(
            id: const Uuid().v7(),
            entityTable: 'pages',
            entityId: pageId,
            operation: 'update',
            payload: jsonEncode(payload),
            batchId: null,
            version: newVersion,
            updatedAt: now,
            createdAt: now,
          ),
        );
      });
      return const Success(null);
    } catch (e, stackTrace) {
      _logger.e('Failed to update cover position', e, stackTrace);
      return Error(StorageFailure(e.toString()));
    }
  }
}

import 'package:drift/drift.dart';
import 'package:ketion/core/database/app_database.dart';
import 'package:ketion/features/pages/domain/entities/page.dart' as domain_page;
import 'package:ketion/features/blocks/domain/entities/block.dart'
    as domain_block;
import 'package:ketion/features/media/domain/entities/attachment.dart'
    as domain_attachment;
import 'package:ketion/features/media/domain/entities/attachment_upload_status.dart';
import 'package:ketion/features/pages/data/models/page_mapper.dart';
import 'package:ketion/features/blocks/data/models/block_mapper.dart';
import 'package:ketion/features/media/data/models/attachment_mapper.dart';
import 'package:ketion/features/collections/domain/entities/collection.dart'
    as domain_collection;
import 'package:ketion/features/collections/data/models/collection_mapper.dart';
import 'package:ketion/features/tags/domain/entities/tag.dart' as domain_tag;
import 'package:ketion/features/tags/data/models/tag_mapper.dart';
import 'package:ketion/features/reminders/domain/entities/reminder.dart'
    as domain_reminder;
import 'package:ketion/features/reminders/data/models/reminder_mapper.dart';

class SyncEntityApplier {
  final AppDatabase _db;

  SyncEntityApplier(this._db);

  /// Applies a resolved entity (create, update, or tombstone delete) using the generated Data Classes / Companions.
  Future<void> applyResolvedEntity(
    String table,
    String entityId,
    Map<String, dynamic> payload, {
    String? operation,
  }) async {
    switch (table) {
      case 'pages':
        final page = domain_page.Page.fromJson(payload);
        await _db.into(_db.pages).insertOnConflictUpdate(page.toCompanion());
        if (payload.containsKey('coverImageVerticalOffset')) {
          final offsetVal = payload['coverImageVerticalOffset'];
          if (offsetVal is num) {
            final clamped = offsetVal.toDouble().clamp(0.0, 1.0);
            await _db.customUpdate(
              'UPDATE pages SET cover_image_vertical_offset = ? WHERE id = ?',
              variables: [
                Variable.withReal(clamped),
                Variable.withString(entityId),
              ],
              updates: {_db.pages},
            );
          }
        }
        break;
      case 'blocks':
        if (!payload.containsKey('pageId') &&
            (operation == 'delete' || operation == 'update')) {
          // Compatibility for legacy partial block delete/restore payloads
          final existing = await (_db.select(_db.blocks)
                ..where((tbl) => tbl.id.equals(entityId)))
              .getSingleOrNull();
          if (existing == null) return;
          final version = payload['version'] as int? ?? existing.version;
          final updatedAtStr = payload['updatedAt'] as String?;
          final updatedAt = updatedAtStr != null
              ? DateTime.parse(updatedAtStr).toUtc()
              : existing.updatedAt;
          if (operation == 'delete') {
            await (_db.update(_db.blocks)
                  ..where((tbl) => tbl.id.equals(entityId)))
                .write(
              BlocksCompanion(
                deleted: const Value(true),
                version: Value(version),
                updatedAt: Value(updatedAt),
              ),
            );
          } else {
            await (_db.update(_db.blocks)
                  ..where((tbl) => tbl.id.equals(entityId)))
                .write(
              BlocksCompanion(
                data: payload['data'] is String
                    ? Value(payload['data'] as String)
                    : const Value.absent(),
                parentBlockId: payload.containsKey('parentBlockId')
                    ? Value(payload['parentBlockId'] as String?)
                    : const Value.absent(),
                position: payload['position'] is num
                    ? Value((payload['position'] as num).toDouble())
                    : const Value.absent(),
                deleted: const Value(false),
                version: Value(version),
                updatedAt: Value(updatedAt),
              ),
            );
          }
          break;
        }
        final block = domain_block.Block.fromJson(payload);
        await _db.into(_db.blocks).insertOnConflictUpdate(block.toCompanion());
        break;
      case 'attachments':
        final normalized = Map<String, dynamic>.from(payload);
        final existing = await (_db.select(_db.attachments)
              ..where((tbl) => tbl.id.equals(entityId)))
            .getSingleOrNull();
        if (existing != null) {
          normalized['localPath'] = existing.localPath;
          normalized['thumbnailPath'] = existing.thumbnailPath;
          normalized['uploadStatus'] =
              AttachmentUploadStatus.normalizeForJson(existing.uploadStatus);
          normalized['isPinnedOffline'] = existing.isPinnedOffline;
        } else if (normalized['driveFileId'] != null) {
          // Remote attachment already uploaded to Drive; mark uploaded so
          // this device downloads it instead of attempting to re-upload.
          normalized['uploadStatus'] = AttachmentUploadStatus.uploaded.name;
        } else if (normalized.containsKey('uploadStatus')) {
          normalized['uploadStatus'] = AttachmentUploadStatus.normalizeForJson(
            normalized['uploadStatus'] as String?,
          );
        }
        final attachment = domain_attachment.Attachment.fromJson(normalized);
        await _db
            .into(_db.attachments)
            .insertOnConflictUpdate(attachment.toCompanion());
        break;
      case 'collections':
        final collection = domain_collection.Collection.fromJson(payload);
        await _db
            .into(_db.collections)
            .insertOnConflictUpdate(collection.toCompanion());
        break;
      case 'tags':
        final tag = domain_tag.Tag.fromJson(payload);
        await _db.into(_db.tags).insertOnConflictUpdate(tag.toCompanion());
        break;
      case 'reminders':
        final reminder = domain_reminder.ReminderEntity.fromJson(payload);
        await _db
            .into(_db.reminders)
            .insertOnConflictUpdate(ReminderMapper.toDbCompanion(reminder));
        break;
      case 'page_collections':
        final parts = entityId.split(':');
        final pageId = payload['pageId'] as String? ??
            (parts.isNotEmpty ? parts[0] : null);
        final collectionId = payload['collectionId'] as String? ??
            (parts.length > 1 ? parts[1] : null);
        if (pageId == null || collectionId == null) break;

        if (operation == 'delete' || payload['deleted'] == true) {
          await (_db.delete(_db.pageCollections)
                ..where(
                  (tbl) =>
                      tbl.pageId.equals(pageId) &
                      tbl.collectionId.equals(collectionId),
                ))
              .go();
        } else {
          var targetCollectionId = collectionId;
          final targetCol = await (_db.select(_db.collections)
                ..where((tbl) => tbl.id.equals(collectionId)))
              .getSingleOrNull();
          if (targetCol != null && targetCol.deleted) {
            final normalized = targetCol.name.trim().toLowerCase();
            if (normalized.isNotEmpty) {
              final activeCols = await (_db.select(_db.collections)
                    ..where((tbl) => tbl.deleted.equals(false)))
                  .get();
              final matching = activeCols
                  .where((c) => c.name.trim().toLowerCase() == normalized)
                  .toList()
                ..sort((a, b) {
                  final cmp = a.createdAt.toUtc().compareTo(b.createdAt.toUtc());
                  return cmp != 0 ? cmp : a.id.compareTo(b.id);
                });
              if (matching.isNotEmpty) {
                targetCollectionId = matching.first.id;
              }
            }
          }
          await _db.into(_db.pageCollections).insert(
                PageCollectionsCompanion.insert(
                  pageId: pageId,
                  collectionId: targetCollectionId,
                ),
                mode: InsertMode.insertOrIgnore,
              );
        }
        break;
      case 'page_tags':
        final parts = entityId.split(':');
        final pageId = payload['pageId'] as String? ??
            (parts.isNotEmpty ? parts[0] : null);
        final tagId = payload['tagId'] as String? ??
            (parts.length > 1 ? parts[1] : null);
        if (pageId == null || tagId == null) break;

        if (operation == 'delete' || payload['deleted'] == true) {
          await (_db.delete(_db.pageTags)
                ..where(
                  (tbl) => tbl.pageId.equals(pageId) & tbl.tagId.equals(tagId),
                ))
              .go();
        } else {
          await _db.into(_db.pageTags).insert(
                PageTagsCompanion.insert(
                  pageId: pageId,
                  tagId: tagId,
                ),
                mode: InsertMode.insertOrIgnore,
              );
        }
        break;
      default:
        break;
    }
  }
}

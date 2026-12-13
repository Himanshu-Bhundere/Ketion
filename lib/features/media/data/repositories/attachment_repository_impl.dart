import 'package:file_picker/file_picker.dart';
import 'dart:convert';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';
import 'package:drift/drift.dart';

import '../../../../core/database/app_database.dart';
import '../../domain/entities/attachment.dart';
import '../../domain/entities/attachment_upload_status.dart';
import '../../domain/repositories/attachment_repository.dart';
import '../services/attachment_storage_service.dart';
import '../../../sync/domain/repositories/sync_queue_repository.dart';
import '../../../sync/domain/entities/sync_queue_item.dart';
import '../../../sync/presentation/providers/sync_providers.dart';

class AttachmentRepositoryImpl implements AttachmentRepository {
  final AppDatabase _db;
  final AttachmentStorageService _storageService;
  final SyncQueueRepository _syncQueue;
  final Uuid _uuid = const Uuid();

  AttachmentRepositoryImpl(this._db, this._storageService, this._syncQueue);

  @override
  Future<Attachment> saveAttachment({
    required String pageId,
    required String blockId,
    required PlatformFile sourceFile,
    required String mimeType,
    void Function(double progress, String stage)? onProgress,
  }) async {
    final fileSize = sourceFile.size;

    // Save to storage service (will deduplicate automatically if exists).
    // Do not generate unused duplicate `_thumb.jpg` copies inside Attachments/.
    final mediaResult = await _storageService.saveAttachment(
      sourceFile,
      generateThumbnail: false,
      onProgress: onProgress,
    );
    final localPath = mediaResult.$1;
    final thumbnailPath = mediaResult.$2;
    final sha256 = mediaResult.$3;
    final effectiveMimeType = mediaResult.mimeType ?? mimeType;
    final originalFileSize = mediaResult.originalFileSize ?? fileSize;
    final compressedFileSize = mediaResult.compressedFileSize;
    final effectiveFileSize = compressedFileSize ??
        (originalFileSize > 0 ? originalFileSize : fileSize);

    final id = _uuid.v4();
    final now = DateTime.now().toUtc();

    final attachment = Attachment(
      id: id,
      blockId: blockId,
      localPath: localPath,
      mimeType: effectiveMimeType,
      checksumSha256: sha256,
      fileSize: effectiveFileSize,
      originalFileSize: originalFileSize,
      compressedFileSize: compressedFileSize,
      thumbnailPath: thumbnailPath,
      uploadStatus: AttachmentUploadStatus.pending,
      createdAt: now,
      updatedAt: now,
      version: 1,
      deleted: false,
      isPinnedOffline: false,
    );

    // Save to database
    await _db.transaction(() async {
      await _db.into(_db.attachments).insert(
            AttachmentsCompanion.insert(
              id: id,
              blockId: blockId,
              localPath: Value(localPath),
              mimeType: effectiveMimeType,
              checksumSha256: Value(sha256),
              fileSize: effectiveFileSize,
              originalFileSize: Value(originalFileSize),
              compressedFileSize: Value(compressedFileSize),
              thumbnailPath: Value(thumbnailPath),
              uploadStatus: Value(AttachmentUploadStatus.pending.value),
              createdAt: Value(now),
              updatedAt: Value(now),
              version: const Value(1),
              deleted: const Value(false),
              isPinnedOffline: const Value(false),
            ),
          );

      await _syncQueue.enqueueOrCoalesce(
        SyncQueueItem(
          id: const Uuid().v7(),
          entityTable: 'attachments',
          entityId: id,
          operation: 'create',
          payload: jsonEncode(attachment.toJson()),
          version: attachment.version,
          updatedAt: now,
          createdAt: now,
        ),
      );
    });

    return attachment;
  }

  @override
  Future<Attachment?> getAttachment(String id) async {
    final row = await (_db.select(_db.attachments)
          ..where((t) => t.id.equals(id)))
        .getSingleOrNull();
    if (row == null || row.deleted) return null;
    return _mapRowToEntity(row);
  }

  @override
  Future<List<Attachment>> getAttachmentsForPage(String pageId) async {
    // We need to join with blocks to get attachments for a page
    final query = _db.select(_db.attachments).join([
      innerJoin(_db.blocks, _db.blocks.id.equalsExp(_db.attachments.blockId)),
    ])
      ..where(_db.blocks.pageId.equals(pageId))
      ..where(_db.attachments.deleted.equals(false));

    final rows = await query.get();
    return rows
        .map((row) => _mapRowToEntity(row.readTable(_db.attachments)))
        .toList();
  }

  @override
  Future<void> deleteAttachment(String id) async {
    Attachment? deletedAttachment;
    await _db.transaction(() async {
      final attachment = await getAttachment(id);
      if (attachment == null) return;
      deletedAttachment = attachment;

      final newVersion = attachment.version + 1;
      final now = DateTime.now().toUtc();

      // Soft delete in database
      final updatedRows = await (_db.update(_db.attachments)
            ..where((t) => t.id.equals(id)))
          .write(
        AttachmentsCompanion(
          deleted: const Value(true),
          version: Value(newVersion),
          updatedAt: Value(now),
        ),
      );

      if (updatedRows > 0) {
        await _syncQueue.enqueueOrCoalesce(
          SyncQueueItem(
            id: const Uuid().v7(),
            entityTable: 'attachments',
            entityId: id,
            operation: 'delete',
            payload: jsonEncode(
              attachment
                  .copyWith(
                    deleted: true,
                    version: newVersion,
                    updatedAt: now,
                  )
                  .toJson(),
            ),
            version: newVersion,
            updatedAt: now,
            createdAt: now,
          ),
        );
      }
    });

    // Delete physical files immediately when no other non-deleted attachment
    // references the same content-addressed path (preserving SHA-256 deduplication).
    final removed = deletedAttachment;
    if (removed == null) return;

    await _deleteIfUnreferenced(removed.localPath);
    await _deleteIfUnreferenced(removed.thumbnailPath);
  }

  Future<void> _deleteIfUnreferenced(String? relativePath) async {
    if (relativePath == null || relativePath.isEmpty) return;
    final normalizedTarget = relativePath.replaceAll('\\', '/');
    final activeRows = await (_db.select(_db.attachments)
          ..where((t) => t.deleted.equals(false)))
        .get();
    final stillReferenced = activeRows.any(
      (row) =>
          row.localPath?.replaceAll('\\', '/') == normalizedTarget ||
          row.thumbnailPath?.replaceAll('\\', '/') == normalizedTarget,
    );
    if (!stillReferenced) {
      await _storageService.deleteFile(normalizedTarget);
    }
  }

  @override
  Future<String> resolveAttachmentPath(Attachment attachment) async {
    if (attachment.localPath == null) return '';
    return _storageService.resolvePath(attachment.localPath!);
  }

  @override
  Future<void> garbageCollectOrphanedFiles() async {
    await reconcileDeletedBlockAttachments();

    final validPaths = <String>{};

    // Get all non-deleted attachments
    final rows = await (_db.select(_db.attachments)
          ..where((t) => t.deleted.equals(false)))
        .get();

    for (final row in rows) {
      if (row.localPath != null) {
        validPaths.add(row.localPath!.replaceAll('\\', '/'));
      }
    }

    await _storageService.garbageCollect(validPaths);
  }

  @override
  Future<void> reconcileDeletedBlockAttachments() async {
    final orphanedRows = <AttachmentData>[];
    final now = DateTime.now().toUtc();

    await _db.transaction(() async {
      final activeAttachments = await (_db.select(_db.attachments)
            ..where((t) => t.deleted.equals(false)))
          .get();
      if (activeAttachments.isEmpty) return;

      final blocks = await _db.select(_db.blocks).get();
      final blockById = {for (final b in blocks) b.id: b};

      final pages = await _db.select(_db.pages).get();
      final pageById = {for (final p in pages) p.id: p};

      for (final row in activeAttachments) {
        var shouldDelete = false;
        if (row.blockId.startsWith('page-cover:')) {
          final pageId = row.blockId.substring('page-cover:'.length);
          final page = pageById[pageId];
          // Only delete cover attachment if the owning page was permanently
          // removed or switched to a different cover image (keep while in Trash).
          if (page == null || page.coverImage != row.id) {
            shouldDelete = true;
          }
        } else {
          final block = blockById[row.blockId];
          // Only treat as orphaned when the owning block exists and is deleted
          // (leaves synthetic/test blockIds without a block row untouched).
          if (block != null && block.deleted) {
            shouldDelete = true;
          }
        }

        if (!shouldDelete) continue;

        final newVersion = row.version + 1;
        final updatedRows = await (_db.update(_db.attachments)
              ..where((t) => t.id.equals(row.id)))
            .write(
          AttachmentsCompanion(
            deleted: const Value(true),
            version: Value(newVersion),
            updatedAt: Value(now),
          ),
        );

        if (updatedRows > 0) {
          final domainEntity = _mapRowToEntity(row).copyWith(
            deleted: true,
            version: newVersion,
            updatedAt: now,
          );
          await _syncQueue.enqueueOrCoalesce(
            SyncQueueItem(
              id: const Uuid().v7(),
              entityTable: 'attachments',
              entityId: row.id,
              operation: 'delete',
              payload: jsonEncode(domainEntity.toJson()),
              version: newVersion,
              updatedAt: now,
              createdAt: now,
            ),
          );
          orphanedRows.add(row);
        }
      }
    });

    for (final row in orphanedRows) {
      await _deleteIfUnreferenced(row.localPath);
      await _deleteIfUnreferenced(row.thumbnailPath);
    }
  }

  @override
  Future<List<Attachment>> getPendingRemoteDeletions() async {
    final deletedRows = await (_db.select(_db.attachments)
          ..where(
            (t) => t.deleted.equals(true) & t.driveFileId.isNotNull(),
          ))
        .get();
    if (deletedRows.isEmpty) return const [];

    final activeRows = await (_db.select(_db.attachments)
          ..where((t) => t.deleted.equals(false)))
        .get();
    final activeDriveIds = activeRows
        .map((r) => r.driveFileId)
        .whereType<String>()
        .where((id) => id.isNotEmpty)
        .toSet();
    final activeChecksums = activeRows
        .map((r) => r.checksumSha256)
        .whereType<String>()
        .where((h) => h.isNotEmpty)
        .toSet();

    final seenDriveIds = <String>{};
    final result = <Attachment>[];
    for (final row in deletedRows) {
      final driveId = row.driveFileId;
      if (driveId == null || driveId.isEmpty) continue;
      if (activeDriveIds.contains(driveId)) continue;
      if (row.checksumSha256 != null &&
          row.checksumSha256!.isNotEmpty &&
          activeChecksums.contains(row.checksumSha256!)) {
        continue;
      }
      if (seenDriveIds.add(driveId)) {
        result.add(_mapRowToEntity(row));
      }
    }
    return result;
  }

  @override
  Future<void> clearDriveFileId(String id) async {
    await (_db.update(_db.attachments)..where((t) => t.id.equals(id))).write(
      const AttachmentsCompanion(
        driveFileId: Value(null),
      ),
    );
  }

  @override
  Future<void> updateAttachmentSyncStatus(
    String id,
    String uploadStatus, {
    String? driveFileId,
    String? localPath,
  }) async {
    await _db.transaction(() async {
      final now = DateTime.now().toUtc();
      final companion = AttachmentsCompanion(
        uploadStatus: Value(uploadStatus),
        updatedAt: Value(now),
        driveFileId:
            driveFileId != null ? Value(driveFileId) : const Value.absent(),
        localPath: localPath != null ? Value(localPath) : const Value.absent(),
      );

      final updatedRows = await (_db.update(_db.attachments)
            ..where((t) => t.id.equals(id)))
          .write(companion);

      // If we assigned a driveFileId, we need to sync this metadata to other devices
      if (updatedRows > 0 && driveFileId != null) {
        final attachment = await getAttachment(id);
        if (attachment != null) {
          final newVersion = attachment.version + 1;
          await (_db.update(_db.attachments)..where((t) => t.id.equals(id)))
              .write(
            AttachmentsCompanion(
              version: Value(newVersion),
              updatedAt: Value(now),
            ),
          );

          await _syncQueue.enqueueOrCoalesce(
            SyncQueueItem(
              id: const Uuid().v7(),
              entityTable: 'attachments',
              entityId: id,
              operation: 'update',
              payload: jsonEncode(
                attachment
                    .copyWith(
                      driveFileId: driveFileId,
                      version: newVersion,
                      updatedAt: now,
                    )
                    .toJson(),
              ),
              version: newVersion,
              updatedAt: now,
              createdAt: now,
            ),
          );
        }
      }
    });
  }

  @override
  Future<List<Attachment>> getPendingUploads() async {
    await reconcileDeletedBlockAttachments();
    final rows = await (_db.select(_db.attachments)
          ..where(
            (t) =>
                t.deleted.equals(false) &
                t.localPath.isNotNull() &
                t.uploadStatus.lower().isIn(['pending', 'failed', 'uploading']),
          ))
        .get();
    return rows.map(_mapRowToEntity).toList();
  }

  @override
  Future<List<Attachment>> getPendingDownloads() async {
    final rows = await (_db.select(_db.attachments)
          ..where(
            (t) =>
                t.deleted.equals(false) &
                t.driveFileId.isNotNull() &
                t.localPath.isNull(),
          ))
        .get();
    return rows.map(_mapRowToEntity).toList();
  }

  Attachment _mapRowToEntity(AttachmentData row) {
    return Attachment(
      id: row.id,
      blockId: row.blockId,
      driveFileId: row.driveFileId,
      localPath: row.localPath,
      mimeType: row.mimeType,
      checksumSha256: row.checksumSha256,
      fileSize: row.fileSize,
      originalFileSize: row.originalFileSize,
      compressedFileSize: row.compressedFileSize,
      width: row.width,
      height: row.height,
      duration: row.duration,
      thumbnailPath: row.thumbnailPath,
      uploadStatus: AttachmentUploadStatus.fromString(row.uploadStatus),
      createdAt: row.createdAt,
      updatedAt: row.updatedAt,
      version: row.version,
      deleted: row.deleted,
      isPinnedOffline: row.isPinnedOffline,
    );
  }
}

final attachmentRepositoryProvider = Provider<AttachmentRepository>((ref) {
  final db = ref.watch(appDatabaseProvider);
  final storageService = ref.watch(attachmentStorageServiceProvider);
  final syncQueue = ref.watch(syncQueueRepositoryProvider);
  return AttachmentRepositoryImpl(db, storageService, syncQueue);
});

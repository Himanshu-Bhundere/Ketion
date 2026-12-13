import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ketion/core/database/app_database.dart';
import 'package:ketion/features/media/data/repositories/attachment_repository_impl.dart';
import 'package:ketion/features/media/data/services/attachment_storage_service.dart';
import 'package:ketion/features/media/data/services/checksum_service.dart';
import 'package:ketion/features/sync/data/repositories/sync_queue_repository_impl.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:path/path.dart' as p;
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';

class MockPathProviderPlatform extends Fake
    with MockPlatformInterfaceMixin
    implements PathProviderPlatform {
  final Directory tempDir;

  MockPathProviderPlatform(this.tempDir);

  @override
  Future<String?> getApplicationSupportPath() async {
    return tempDir.path;
  }
}

void main() {
  late AppDatabase database;
  late ChecksumService checksumService;
  late AttachmentStorageService storageService;
  late AttachmentRepositoryImpl repository;
  late Directory tempDir;
  late File testFile;

  setUp(() async {
    // In-memory database for testing
    database = AppDatabase.forTesting(NativeDatabase.memory());

    // Mock file system
    tempDir = await Directory.systemTemp.createTemp('attachment_repo_test');
    PathProviderPlatform.instance = MockPathProviderPlatform(tempDir);

    checksumService = ChecksumService();
    storageService = AttachmentStorageService(checksumService);
    final syncQueue = SyncQueueRepositoryImpl(database);
    repository = AttachmentRepositoryImpl(database, storageService, syncQueue);

    testFile = File(p.join(tempDir.path, 'test_image.png'));
    await testFile.writeAsString('fake image content');

    // We need to insert a block first, because FTS triggers or foreign keys might require it.
    // However, blocks require a page. So let's insert a page and a block.
    final now = DateTime.now();
    await database.into(database.pages).insert(
          PagesCompanion.insert(
            id: 'page-1',
            title: const Value('Test Page'),
            createdAt: now,
            updatedAt: now,
          ),
        );
    await database.into(database.blocks).insert(
          BlocksCompanion.insert(
            id: 'block-1',
            pageId: 'page-1',
            data: 'test data',
            type: 'text',
            position: 0,
            createdAt: now,
            updatedAt: now,
          ),
        );
    await database.into(database.blocks).insert(
          BlocksCompanion.insert(
            id: 'block-2',
            pageId: 'page-1',
            data: 'test data',
            type: 'text',
            position: 1,
            createdAt: now,
            updatedAt: now,
          ),
        );
  });

  tearDown(() async {
    await database.close();
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('saveAttachment saves file and metadata to DB', () async {
    final attachment = await repository.saveAttachment(
      pageId: 'page-1',
      blockId: 'block-1',
      sourceFile: PlatformFile(
        name: p.basename(testFile.path),
        path: testFile.path,
        size: testFile.lengthSync(),
      ),
      mimeType: 'image/png',
    );

    expect(attachment.id, isNotEmpty);
    expect(attachment.blockId, 'block-1');
    expect(attachment.mimeType, 'image/png');
    expect(attachment.localPath, isNotNull);
    expect(attachment.deleted, isFalse);

    // Verify it's in the DB
    final savedAttachment = await repository.getAttachment(attachment.id);
    expect(savedAttachment, isNotNull);
    expect(savedAttachment?.id, attachment.id);

    // Verify file exists
    final resolvedPath = await repository.resolveAttachmentPath(attachment);
    expect(await File(resolvedPath).exists(), isTrue);
  });

  test('getAttachmentsForPage returns only non-deleted attachments', () async {
    await repository.saveAttachment(
      pageId: 'page-1',
      blockId: 'block-1',
      sourceFile: PlatformFile(
        name: p.basename(testFile.path),
        path: testFile.path,
        size: testFile.lengthSync(),
      ),
      mimeType: 'image/png',
    );

    final att2 = await repository.saveAttachment(
      pageId: 'page-1',
      blockId: 'block-2',
      sourceFile: PlatformFile(
        name: p.basename(testFile.path),
        path: testFile.path,
        size: testFile.lengthSync(),
      ),
      mimeType: 'image/png',
    );

    var attachments = await repository.getAttachmentsForPage('page-1');
    expect(attachments.length, 2);

    // Delete one
    await repository.deleteAttachment(att2.id);

    attachments = await repository.getAttachmentsForPage('page-1');
    expect(attachments.length, 1);
    expect(attachments.first.blockId, 'block-1');
  });

  test('getAttachment returns null for deleted attachment', () async {
    final attachment = await repository.saveAttachment(
      pageId: 'page-1',
      blockId: 'block-1',
      sourceFile: PlatformFile(
        name: p.basename(testFile.path),
        path: testFile.path,
        size: testFile.lengthSync(),
      ),
      mimeType: 'image/png',
    );

    await repository.deleteAttachment(attachment.id);

    final retrieved = await repository.getAttachment(attachment.id);
    expect(retrieved, isNull);
  });

  test('saveAttachment computes actual fileSize from disk when sourceFile.size is 0', () async {
    final pdfFile = File(p.join(tempDir.path, 'shared_sample.pdf'));
    const pdfBytes = '%PDF-1.4\n1 0 obj\n<<>>\nendobj\ntrailer\n<<>>\n%%EOF\n';
    await pdfFile.writeAsString(pdfBytes);

    final attachment = await repository.saveAttachment(
      pageId: 'page-1',
      blockId: 'block-1',
      sourceFile: PlatformFile(
        name: 'shared_sample.pdf',
        path: pdfFile.path,
        size: 0,
      ),
      mimeType: 'application/pdf',
    );

    expect(attachment.fileSize, pdfBytes.length);
    expect(attachment.originalFileSize, pdfBytes.length);
    expect(attachment.localPath, endsWith('.pdf'));
  });

  test('reconcileDeletedBlockAttachments removes file, prevents upload, and queues Drive deletion when owning block is deleted', () async {
    final attachment = await repository.saveAttachment(
      pageId: 'page-1',
      blockId: 'block-1',
      sourceFile: PlatformFile(
        name: p.basename(testFile.path),
        path: testFile.path,
        size: testFile.lengthSync(),
      ),
      mimeType: 'image/png',
    );
    await repository.updateAttachmentSyncStatus(
      attachment.id,
      'Uploaded',
      driveFileId: 'drive-img-99',
    );

    final resolvedPath = await repository.resolveAttachmentPath(attachment);
    expect(await File(resolvedPath).exists(), isTrue);

    // Simulate deleting the image block via Backspace/Delete key (blocks.deleted = true).
    await (database.update(database.blocks)
          ..where((t) => t.id.equals('block-1')))
        .write(const BlocksCompanion(deleted: Value(true)));

    final pendingUploads = await repository.getPendingUploads();
    expect(pendingUploads, isEmpty);

    expect(await repository.getAttachment(attachment.id), isNull);
    expect(await File(resolvedPath).exists(), isFalse);

    final pendingDeletions = await repository.getPendingRemoteDeletions();
    expect(pendingDeletions.map((a) => a.driveFileId), ['drive-img-99']);
  });
}

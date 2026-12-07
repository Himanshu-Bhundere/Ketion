import 'dart:io' as io;
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ketion/core/database/app_database.dart';
import 'package:ketion/core/database/connection/native.dart';
import 'package:ketion/features/settings/domain/services/backup_service.dart';
import 'package:path/path.dart' as p;

void main() {
  group('BackupService', () {
    late io.Directory rootTempDir;
    late io.Directory dbDir;
    late io.Directory docsDir;
    late io.Directory tempDir;

    setUp(() async {
      rootTempDir = await io.Directory.systemTemp.createTemp('ketion_backup_');
      dbDir = io.Directory(p.join(rootTempDir.path, 'support', 'Ketion'));
      docsDir = io.Directory(p.join(rootTempDir.path, 'documents'));
      tempDir = io.Directory(p.join(rootTempDir.path, 'tmp'));
      await dbDir.create(recursive: true);
      await docsDir.create(recursive: true);
      await tempDir.create(recursive: true);
    });

    tearDown(() async {
      if (await rootTempDir.exists()) {
        await rootTempDir.delete(recursive: true);
      }
    });

    BackupService createService({AppDatabase? database}) {
      return BackupService(
        database: database,
        databaseDirectoryResolver: () async => dbDir,
        documentsDirectoryResolver: () async => docsDir,
        temporaryDirectoryResolver: () async => tempDir,
        isWindowsOverride: true,
      );
    }

    test('exports WAL database and KetionStorage files then restores via pending restore', () async {
      final dbFile = io.File(p.join(dbDir.path, databaseFileName));
      final db = AppDatabase.forTesting(
        NativeDatabase(
          dbFile,
          setup: (rawDb) {
            rawDb.execute('PRAGMA journal_mode = WAL;');
          },
        ),
      );

      try {
        await db.into(db.tags).insert(
          TagsCompanion.insert(
            id: 'tag-backup-1',
            name: 'Backup Verification',
          ),
        );

        final storageFile = io.File(
          p.join(docsDir.path, 'KetionStorage', 'images', 'photo.bin'),
        );
        await storageFile.parent.create(recursive: true);
        final expectedBytes = Uint8List.fromList([1, 2, 3, 4, 5, 6]);
        await storageFile.writeAsBytes(expectedBytes, flush: true);

        final zipPath = p.join(tempDir.path, 'test_backup.zip');
        final service = createService(database: db);
        await service.exportBackupToPath(zipPath);

        final zipFile = io.File(zipPath);
        expect(await zipFile.exists(), isTrue);
        expect(await zipFile.length(), greaterThan(22));

        final archive = ZipDecoder().decodeBytes(await zipFile.readAsBytes());
        final entryNames = archive.map((e) => e.name).toList();
        expect(entryNames, contains('ketion.sqlite'));
        expect(entryNames, contains('KetionStorage/images/photo.bin'));

        // Mutate live DB and delete attachment before restoring.
        await db.into(db.tags).insert(
          TagsCompanion.insert(
            id: 'tag-after-backup',
            name: 'Should Not Persist After Restore',
          ),
        );
        await storageFile.delete();
        expect(await storageFile.exists(), isFalse);

        // Restoring with open database stages ketion.sqlite.pending_restore.
        await service.restoreFromZipFile(zipFile);
        final pendingFile = io.File(
          p.join(dbDir.path, pendingRestoreDatabaseFileName),
        );
        expect(await pendingFile.exists(), isTrue);
        expect(await storageFile.exists(), isTrue);
        expect(await storageFile.readAsBytes(), equals(expectedBytes));
      } finally {
        await db.close();
      }

      // Simulate restart swap before database opens.
      await applyPendingRestoreIfNeeded(dbDir);
      expect(
        await io.File(p.join(dbDir.path, pendingRestoreDatabaseFileName)).exists(),
        isFalse,
      );

      final reopenedDb = AppDatabase.forTesting(NativeDatabase(dbFile));
      try {
        final tags = await reopenedDb.select(reopenedDb.tags).get();
        expect(tags.map((t) => t.id), contains('tag-backup-1'));
        expect(tags.map((t) => t.id), isNot(contains('tag-after-backup')));
      } finally {
        await reopenedDb.close();
      }
    });

    test('throws when attempting to export when ketion.sqlite does not exist', () async {
      final service = createService();
      final zipPath = p.join(tempDir.path, 'missing_db.zip');

      await expectLater(
        () => service.exportBackupToPath(zipPath),
        throwsStateError,
      );
      expect(await io.File(zipPath).exists(), isFalse);
    });

    test('rejects empty 22-byte ZIP archive with clear error', () async {
      final emptyZipPath = p.join(tempDir.path, 'empty.zip');
      final encoder = ZipFileEncoder();
      encoder.create(emptyZipPath);
      await encoder.close();

      final service = createService();
      await expectLater(
        () => service.restoreFromZipFile(io.File(emptyZipPath)),
        throwsA(
          isA<Exception>().having(
            (e) => e.toString(),
            'message',
            contains('ketion.sqlite not found'),
          ),
        ),
      );
    });

    test('rejects archive containing invalid SQLite header', () async {
      final badZipPath = p.join(tempDir.path, 'bad_db.zip');
      final encoder = ZipFileEncoder();
      encoder.create(badZipPath);
      final fakeDb = io.File(p.join(tempDir.path, 'ketion.sqlite'));
      await fakeDb.writeAsString('not-a-sqlite-file', flush: true);
      await encoder.addFile(fakeDb, 'ketion.sqlite');
      await encoder.close();

      final service = createService();
      await expectLater(
        () => service.restoreFromZipFile(io.File(badZipPath)),
        throwsA(
          isA<Exception>().having(
            (e) => e.toString(),
            'message',
            contains('corrupted or invalid'),
          ),
        ),
      );
    });

    test('rejects archive containing path traversal entry', () async {
      final traversalZip = Archive();
      traversalZip.addFile(
        ArchiveFile('../evil.txt', 4, Uint8List.fromList([1, 2, 3, 4])),
      );
      final traversalBytes = ZipEncoder().encode(traversalZip);
      final zipFile = io.File(p.join(tempDir.path, 'traversal.zip'));
      await zipFile.writeAsBytes(traversalBytes, flush: true);

      final service = createService();
      await expectLater(
        () => service.restoreFromZipFile(zipFile),
        throwsFormatException,
      );
    });
  });
}

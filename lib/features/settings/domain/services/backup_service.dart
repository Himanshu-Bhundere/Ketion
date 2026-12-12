import 'dart:io' as io;

import 'package:archive/archive_io.dart';
import 'package:file_picker/file_picker.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart' as path_provider;
import 'package:share_plus/share_plus.dart';

import '../../../../core/database/app_database.dart';
import '../../../../core/database/connection/native.dart';

typedef DirectoryResolver = Future<io.Directory> Function();

class BackupService {
  BackupService({
    AppDatabase? database,
    DirectoryResolver? databaseDirectoryResolver,
    DirectoryResolver? documentsDirectoryResolver,
    DirectoryResolver? temporaryDirectoryResolver,
    bool? isWindowsOverride,
  })  : _database = database,
        _databaseDirectoryResolver =
            databaseDirectoryResolver ?? resolveDatabaseDirectory,
        _documentsDirectoryResolver =
            documentsDirectoryResolver ??
                path_provider.getApplicationDocumentsDirectory,
        _temporaryDirectoryResolver =
            temporaryDirectoryResolver ?? path_provider.getTemporaryDirectory,
        _isWindowsOverride = isWindowsOverride;

  static const String storageDirectoryName = 'KetionStorage';
  static const String legacyAttachmentsDirectoryName = 'Attachments';
  static const List<int> _sqliteMagicHeader = <int>[
    83, // S
    81, // Q
    76, // L
    105, // i
    116, // t
    101, // e
    32, // ' '
    102, // f
    111, // o
    114, // r
    109, // m
    97, // a
    116, // t
    32, // ' '
    51, // 3
    0, // \0
  ];

  final AppDatabase? _database;
  final DirectoryResolver _databaseDirectoryResolver;
  final DirectoryResolver _documentsDirectoryResolver;
  final DirectoryResolver _temporaryDirectoryResolver;
  final bool? _isWindowsOverride;

  bool get _isWindows =>
      _isWindowsOverride ?? (!kIsWeb && io.Platform.isWindows);

  Future<bool> exportBackup({
    void Function(double progress, String stage)? onProgress,
    Future<T> Function<T>(
      String title,
      Future<T> Function(void Function(double progress, String stage) report)
          task,
    )? runWithProgress,
  }) async {
    if (kIsWeb) {
      throw UnsupportedError('Backup export is not supported on the web');
    }

    final fileName =
        'ketion_backup_${DateTime.now().millisecondsSinceEpoch}.zip';
    final tempDir = await _temporaryDirectoryResolver();
    await tempDir.create(recursive: true);
    final tempZipPath = p.join(tempDir.path, fileName);

    if (_isWindows) {
      const typeGroup = XTypeGroup(
        label: 'ZIP Archive',
        extensions: ['zip'],
      );
      final saveLocation = await getSaveLocation(
        suggestedName: fileName,
        acceptedTypeGroups: const [typeGroup],
      );
      if (saveLocation == null) {
        return false;
      }

      var targetPath = saveLocation.path;
      if (!targetPath.toLowerCase().endsWith('.zip')) {
        targetPath = '$targetPath.zip';
      }

      try {
        Future<void> doExport(
          void Function(double progress, String stage)? report,
        ) async {
          await exportBackupToPath(tempZipPath, onProgress: report);
          report?.call(0.95, 'Writing backup file...');
          final targetFile = io.File(targetPath);
          await targetFile.parent.create(recursive: true);
          await io.File(tempZipPath).copy(targetFile.path);
          report?.call(1.0, 'Backup saved');
        }

        if (runWithProgress != null) {
          await runWithProgress(
            'Exporting backup...',
            (report) => doExport(report),
          );
        } else {
          await doExport(onProgress);
        }
        return true;
      } finally {
        final tempZip = io.File(tempZipPath);
        if (await tempZip.exists()) {
          await tempZip.delete();
        }
      }
    }

    if (runWithProgress != null) {
      await runWithProgress(
        'Exporting backup...',
        (report) => exportBackupToPath(tempZipPath, onProgress: report),
      );
    } else {
      await exportBackupToPath(tempZipPath, onProgress: onProgress);
    }
    await SharePlus.instance.share(
      ShareParams(
        files: [XFile(tempZipPath, mimeType: 'application/zip')],
        text: 'Ketion Backup',
      ),
    );
    return true;
  }

  Future<void> exportBackupToPath(
    String zipPath, {
    void Function(double progress, String stage)? onProgress,
  }) async {
    onProgress?.call(0.05, 'Preparing database snapshot...');
    final dbDir = await _databaseDirectoryResolver();
    final documentsDir = await _documentsDirectoryResolver();
    final tempDir = await _temporaryDirectoryResolver();
    await tempDir.create(recursive: true);

    io.File? snapshotFile;
    var deleteSnapshotAfterExport = false;

    try {
      final dbFile = io.File(p.join(dbDir.path, databaseFileName));
      final database = _database;

      if (database != null) {
        final snapshotPath = p.join(
          tempDir.path,
          'ketion_snapshot_${DateTime.now().microsecondsSinceEpoch}.sqlite',
        );
        final candidate = io.File(snapshotPath);
        if (await candidate.exists()) {
          await candidate.delete();
        }

        var vacuumSucceeded = false;
        try {
          await database.customStatement(
            "VACUUM INTO '${_escapeSqlString(snapshotPath)}'",
          );
          vacuumSucceeded =
              await candidate.exists() && await candidate.length() >= 100;
        } catch (_) {
          vacuumSucceeded = false;
        }

        if (!vacuumSucceeded && await dbFile.exists()) {
          try {
            await database.customStatement('PRAGMA wal_checkpoint(TRUNCATE);');
          } catch (_) {}
          await dbFile.copy(snapshotPath);
        }

        if (await candidate.exists() && await candidate.length() >= 100) {
          snapshotFile = candidate;
          deleteSnapshotAfterExport = true;
        }
      }

      if (snapshotFile == null &&
          await dbFile.exists() &&
          await dbFile.length() >= 100) {
        snapshotFile = dbFile;
      }

      if (snapshotFile == null) {
        throw StateError(
          'Cannot create backup: database file not found at ${dbFile.path}',
        );
      }

      final zipFile = io.File(zipPath);
      await zipFile.parent.create(recursive: true);
      if (await zipFile.exists()) {
        await zipFile.delete();
      }

      final encoder = ZipFileEncoder();
      encoder.create(zipPath);

      var entryCount = 0;
      onProgress?.call(0.25, 'Adding database to archive...');
      await encoder.addFile(snapshotFile, databaseFileName);
      entryCount++;

      onProgress?.call(0.45, 'Archiving local files...');
      final storageDir = io.Directory(
        p.join(documentsDir.path, storageDirectoryName),
      );
      entryCount += await _addDirectoryToEncoder(
        encoder,
        storageDir,
        storageDirectoryName,
      );

      onProgress?.call(0.70, 'Archiving attachments...');
      final legacyAttachmentsDir = io.Directory(
        p.join(documentsDir.path, legacyAttachmentsDirectoryName),
      );
      entryCount += await _addDirectoryToEncoder(
        encoder,
        legacyAttachmentsDir,
        legacyAttachmentsDirectoryName,
      );

      onProgress?.call(0.90, 'Finalizing backup archive...');
      await encoder.close();

      if (entryCount == 0 ||
          !await zipFile.exists() ||
          await zipFile.length() <= 22) {
        throw StateError('Generated backup archive is empty');
      }
      onProgress?.call(0.95, 'Backup archive ready');
    } finally {
      if (deleteSnapshotAfterExport && snapshotFile != null) {
        if (await snapshotFile.exists()) {
          await snapshotFile.delete();
        }
      }
    }
  }

  Future<bool> restoreBackup({
    void Function(double progress, String stage)? onProgress,
    Future<T> Function<T>(
      String title,
      Future<T> Function(void Function(double progress, String stage) report)
          task,
    )? runWithProgress,
  }) async {
    if (kIsWeb) {
      throw UnsupportedError('Backup restore is not supported on the web');
    }

    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['zip'],
    );

    if (result == null ||
        result.files.isEmpty ||
        result.files.single.path == null) {
      return false;
    }

    final zipFile = io.File(result.files.single.path!);
    if (runWithProgress != null) {
      await runWithProgress(
        'Restoring backup...',
        (report) => restoreFromZipFile(zipFile, onProgress: report),
      );
    } else {
      await restoreFromZipFile(zipFile, onProgress: onProgress);
    }
    return true;
  }

  Future<void> restoreFromZipFile(
    io.File zipFile, {
    void Function(double progress, String stage)? onProgress,
  }) async {
    onProgress?.call(0.05, 'Reading backup archive...');
    if (!await zipFile.exists()) {
      throw ArgumentError.value(
        zipFile.path,
        'zipFile',
        'Backup file does not exist',
      );
    }

    final bytes = await zipFile.readAsBytes();
    if (bytes.isEmpty) {
      throw const FormatException('Invalid backup file: archive is empty');
    }

    onProgress?.call(0.25, 'Extracting archive...');
    final Archive archive;
    try {
      archive = ZipDecoder().decodeBytes(bytes);
    } catch (e) {
      throw FormatException('Invalid backup archive: $e');
    }

    ArchiveFile? dbEntry;
    final storageEntries = <(ArchiveFile entry, io.Directory root, String relPath)>[];

    final dbDir = await _databaseDirectoryResolver();
    final documentsDir = await _documentsDirectoryResolver();
    final storageRoot = io.Directory(
      p.join(documentsDir.path, storageDirectoryName),
    );
    final attachmentsRoot = io.Directory(
      p.join(documentsDir.path, legacyAttachmentsDirectoryName),
    );

    for (final entry in archive) {
      final normalized = _normalizeArchivePath(entry.name);
      if (normalized.isEmpty) {
        continue;
      }
      _validateSafeRelativePath(normalized);

      if (!entry.isFile) {
        continue;
      }

      if (normalized == databaseFileName ||
          normalized.endsWith('/$databaseFileName')) {
        dbEntry ??= entry;
        continue;
      }

      if (normalized == '$databaseFileName-wal' ||
          normalized == '$databaseFileName-shm' ||
          normalized.endsWith('/$databaseFileName-wal') ||
          normalized.endsWith('/$databaseFileName-shm')) {
        continue;
      }

      if (normalized.startsWith('$storageDirectoryName/')) {
        final subPath =
            normalized.substring(storageDirectoryName.length + 1);
        if (subPath.isNotEmpty) {
          storageEntries.add((entry, storageRoot, subPath));
        }
      } else if (normalized.startsWith('$legacyAttachmentsDirectoryName/')) {
        final subPath =
            normalized.substring(legacyAttachmentsDirectoryName.length + 1);
        if (subPath.isNotEmpty) {
          storageEntries.add((entry, attachmentsRoot, subPath));
        }
      }
    }

    if (dbEntry == null) {
      throw Exception('Invalid backup file: $databaseFileName not found');
    }

    final dbBytes = dbEntry.content;
    if (!_isValidSqliteDatabase(dbBytes)) {
      throw Exception(
        'Invalid backup file: $databaseFileName is corrupted or invalid',
      );
    }

    onProgress?.call(0.50, 'Restoring database...');
    await dbDir.create(recursive: true);
    await _writeRestoredDatabase(dbDir, dbBytes);

    final totalEntries = storageEntries.length;
    for (var i = 0; i < totalEntries; i++) {
      final item = storageEntries[i];
      onProgress?.call(
        0.55 + (0.42 * ((i + 1) / (totalEntries > 0 ? totalEntries : 1))),
        'Restoring files (${i + 1}/$totalEntries)...',
      );
      final targetPath = _resolveSafeChildPath(item.$2, item.$3);
      final outFile = io.File(targetPath);
      await outFile.parent.create(recursive: true);
      await outFile.writeAsBytes(item.$1.content, flush: true);
    }
    onProgress?.call(1.0, 'Restore complete');
  }

  Future<void> _writeRestoredDatabase(
    io.Directory dbDir,
    Uint8List dbBytes,
  ) async {
    final dbFile = io.File(p.join(dbDir.path, databaseFileName));
    final pendingFile = io.File(
      p.join(dbDir.path, pendingRestoreDatabaseFileName),
    );

    if (_database != null) {
      await pendingFile.writeAsBytes(dbBytes, flush: true);
      return;
    }

    try {
      final walFile = io.File('${dbFile.path}-wal');
      final shmFile = io.File('${dbFile.path}-shm');
      if (await walFile.exists()) {
        await walFile.delete();
      }
      if (await shmFile.exists()) {
        await shmFile.delete();
      }
      if (await pendingFile.exists()) {
        await pendingFile.delete();
      }
      await dbFile.writeAsBytes(dbBytes, flush: true);
    } on io.FileSystemException {
      await pendingFile.writeAsBytes(dbBytes, flush: true);
    }
  }

  Future<int> _addDirectoryToEncoder(
    ZipFileEncoder encoder,
    io.Directory directory,
    String archivePrefix,
  ) async {
    if (!await directory.exists()) {
      return 0;
    }

    var count = 0;
    await for (final entity
        in directory.list(recursive: true, followLinks: false)) {
      if (entity is io.File) {
        final relative = p.relative(entity.path, from: directory.path);
        final posixRelative = p.posix.joinAll(p.split(relative));
        final archiveName = p.posix.join(archivePrefix, posixRelative);
        await encoder.addFile(entity, archiveName);
        count++;
      }
    }
    return count;
  }

  static String _escapeSqlString(String value) => value.replaceAll("'", "''");

  static String _normalizeArchivePath(String rawName) {
    return rawName.replaceAll('\\', '/').trim();
  }

  static void _validateSafeRelativePath(String normalizedPosixPath) {
    if (normalizedPosixPath.startsWith('/') ||
        normalizedPosixPath.contains(':')) {
      throw FormatException(
        'Unsafe path in backup archive: $normalizedPosixPath',
      );
    }

    final segments = normalizedPosixPath.split('/');
    for (final segment in segments) {
      if (segment == '..') {
        throw FormatException(
          'Path traversal detected in backup archive: $normalizedPosixPath',
        );
      }
    }
  }

  static String _resolveSafeChildPath(
    io.Directory rootDir,
    String relativePosixPath,
  ) {
    final segments = relativePosixPath
        .split('/')
        .where((s) => s.isNotEmpty && s != '.')
        .toList();
    if (segments.isEmpty || segments.contains('..')) {
      throw FormatException(
        'Invalid path in backup archive: $relativePosixPath',
      );
    }

    final canonicalRoot = p.canonicalize(rootDir.path);
    final candidatePath = p.joinAll([canonicalRoot, ...segments]);
    final canonicalCandidate = p.canonicalize(candidatePath);

    if (!p.isWithin(canonicalRoot, canonicalCandidate)) {
      throw FormatException(
        'Path escapes target directory: $relativePosixPath',
      );
    }

    return canonicalCandidate;
  }

  static bool _isValidSqliteDatabase(Uint8List bytes) {
    if (bytes.length < 100) {
      return false;
    }
    for (var i = 0; i < _sqliteMagicHeader.length; i++) {
      if (bytes[i] != _sqliteMagicHeader[i]) {
        return false;
      }
    }
    return true;
  }
}

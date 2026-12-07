import 'dart:io';
import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:path_provider/path_provider.dart';
import 'package:path/path.dart' as p;

const String databaseFileName = 'ketion.sqlite';
const String pendingRestoreDatabaseFileName = 'ketion.sqlite.pending_restore';

Future<Directory> resolveDatabaseDirectory() async {
  final documentsDir = await getApplicationDocumentsDirectory();

  if (Platform.isWindows) {
    final supportDir = await getApplicationSupportDirectory();
    final dbDirectory = Directory(p.join(supportDir.path, 'Ketion'));

    await dbDirectory.create(recursive: true);

    final newDatabase = File(p.join(dbDirectory.path, databaseFileName));
    final oldDatabase = File(p.join(documentsDir.path, databaseFileName));

    // Migrate the existing database only if the new location
    // does not already contain one.
    if (!await newDatabase.exists() && await oldDatabase.exists()) {
      await oldDatabase.copy(newDatabase.path);

      // Preserve uncheckpointed SQLite WAL transactions.
      final oldWal = File('${oldDatabase.path}-wal');

      if (await oldWal.exists()) {
        await oldWal.copy('${newDatabase.path}-wal');
      }
    }

    return dbDirectory;
  }

  return documentsDir;
}

Future<void> applyPendingRestoreIfNeeded(Directory dbDirectory) async {
  final pendingFile = File(
    p.join(dbDirectory.path, pendingRestoreDatabaseFileName),
  );
  if (!await pendingFile.exists()) {
    return;
  }

  final dbFile = File(p.join(dbDirectory.path, databaseFileName));
  final walFile = File('${dbFile.path}-wal');
  final shmFile = File('${dbFile.path}-shm');

  if (await walFile.exists()) {
    await walFile.delete();
  }
  if (await shmFile.exists()) {
    await shmFile.delete();
  }
  if (await dbFile.exists()) {
    await dbFile.delete();
  }

  await pendingFile.rename(dbFile.path);
}

QueryExecutor connect() {
  return LazyDatabase(() async {
    final dbDirectory = await resolveDatabaseDirectory();
    await applyPendingRestoreIfNeeded(dbDirectory);

    final file = File(p.join(dbDirectory.path, databaseFileName));

    return NativeDatabase.createInBackground(
      file,
      setup: (db) {
        db.execute('PRAGMA journal_mode = WAL;');
      },
    );
  });
}

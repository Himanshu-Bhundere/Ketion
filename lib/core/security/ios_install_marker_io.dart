import 'dart:io' as io;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:ketion/core/database/connection/native.dart';

Future<bool> hasInstallMarkerOrExistingDatabase(String markerFileName) async {
  final supportDir = await getApplicationSupportDirectory();
  await supportDir.create(recursive: true);
  final markerFile = io.File(p.join(supportDir.path, markerFileName));
  if (await markerFile.exists()) return true;

  final dbDir = await resolveDatabaseDirectory();
  final dbFile = io.File(p.join(dbDir.path, databaseFileName));
  return dbFile.exists();
}

Future<void> writeInstallMarker(String markerFileName) async {
  final supportDir = await getApplicationSupportDirectory();
  await supportDir.create(recursive: true);
  final markerFile = io.File(p.join(supportDir.path, markerFileName));
  await markerFile.writeAsString(DateTime.now().toUtc().toIso8601String());
}

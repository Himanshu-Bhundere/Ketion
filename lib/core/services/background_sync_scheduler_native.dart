import 'dart:io' show Platform;
import 'package:workmanager/workmanager.dart';
import 'background_sync_scheduler.dart';

class NativeBackgroundSyncScheduler implements BackgroundSyncScheduler {
  static const String periodicSyncTask = 'ketion.sync.periodic';

  bool get _isMobileSupported => Platform.isAndroid || Platform.isIOS;

  @override
  Future<void> schedulePeriodicSync({
    Duration frequency = const Duration(hours: 1),
  }) async {
    if (!_isMobileSupported) {
      // Windows/Linux desktop use in-app foreground/resume/connectivity sync.
      return;
    }

    final effectiveFrequency =
        frequency < const Duration(minutes: 15)
            ? const Duration(minutes: 15)
            : frequency;

    await Workmanager().registerPeriodicTask(
      periodicSyncTask,
      periodicSyncTask,
      frequency: effectiveFrequency,
      constraints: Constraints(
        networkType: NetworkType.connected,
      ),
      existingWorkPolicy: ExistingPeriodicWorkPolicy.update,
    );
  }

  @override
  Future<void> cancelSync() async {
    if (!_isMobileSupported) return;
    await Workmanager().cancelByUniqueName(periodicSyncTask);
  }
}

BackgroundSyncScheduler getBackgroundSyncScheduler() =>
    NativeBackgroundSyncScheduler();

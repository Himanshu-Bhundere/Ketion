import 'background_sync_scheduler.dart';

class WebBackgroundSyncScheduler implements BackgroundSyncScheduler {
  @override
  Future<void> schedulePeriodicSync({
    Duration frequency = const Duration(hours: 1),
  }) async {
    // Workmanager is not supported on web.
  }

  @override
  Future<void> cancelSync() async {
    // No-op for web
  }
}

BackgroundSyncScheduler getBackgroundSyncScheduler() =>
    WebBackgroundSyncScheduler();

abstract class BackgroundSyncScheduler {
  Future<void> schedulePeriodicSync({
    Duration frequency = const Duration(hours: 1),
  });
  Future<void> cancelSync();
}

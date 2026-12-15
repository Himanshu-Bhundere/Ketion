import 'dart:async';
import 'package:flutter/widgets.dart';
import 'package:ketion/core/errors/failures.dart';
import 'package:ketion/core/services/background_sync_scheduler.dart';
import 'package:ketion/core/services/connectivity_service.dart';
import 'package:ketion/core/utils/logger.dart';
import 'package:ketion/core/utils/result.dart';
import 'package:ketion/features/sync/domain/usecases/sync_now_usecase.dart';
import 'package:ketion/features/sync/domain/utils/sync_mutex.dart';

class SyncScheduler with WidgetsBindingObserver {
  final SyncMutex _syncMutex;
  final SyncNowUseCase _syncNowUseCase;
  final BackgroundSyncScheduler _backgroundScheduler;
  final ConnectivityService? _connectivityService;
  final Future<bool> Function()? _canAutoSync;

  DateTime? _lastSyncTime;
  Timer? _foregroundTimer;
  StreamSubscription<bool>? _connectivitySubscription;
  bool _wasConnected = true;

  static const Duration _syncCooldown = Duration(seconds: 45);
  static const Duration _foregroundInterval = Duration(minutes: 2);

  SyncScheduler(
    this._syncMutex,
    this._syncNowUseCase,
    this._backgroundScheduler, {
    ConnectivityService? connectivityService,
    Future<bool> Function()? canAutoSync,
  })  : _connectivityService = connectivityService,
        _canAutoSync = canAutoSync {
    WidgetsBinding.instance.addObserver(this);
    _startForegroundTimer();
    _listenConnectivity();
  }

  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _foregroundTimer?.cancel();
    _connectivitySubscription?.cancel();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      appLogger.i('App resumed, triggering sync...');
      unawaited(performImmediateSync());
    }
  }

  void _startForegroundTimer() {
    _foregroundTimer?.cancel();
    _foregroundTimer = Timer.periodic(_foregroundInterval, (_) {
      appLogger.d('Foreground timer triggered sync');
      unawaited(performImmediateSync());
    });
  }

  void _listenConnectivity() {
    final service = _connectivityService;
    if (service == null) return;

    _connectivitySubscription = service.onConnectivityChanged.listen(
      (isConnected) {
        final reconnected = !_wasConnected && isConnected;
        _wasConnected = isConnected;
        if (reconnected) {
          appLogger.i('Connectivity restored, triggering sync...');
          unawaited(performImmediateSync());
        }
      },
      onError: (Object error) {
        appLogger.w('Connectivity listener error: $error');
      },
    );
  }

  /// Schedules the background periodic sync using the platform abstraction.
  Future<void> scheduleBackgroundSync({
    Duration frequency = const Duration(hours: 1),
  }) async {
    await _backgroundScheduler.schedulePeriodicSync(frequency: frequency);
  }

  /// Cancels the background periodic sync.
  Future<void> cancelBackgroundSync() async {
    await _backgroundScheduler.cancelSync();
  }

  /// True while a foreground or background sync currently holds the lock.
  bool get isSyncing => _syncMutex.isSyncing;

  /// Requests graceful cancellation of the currently active sync cycle.
  void cancelActiveSync() {
    _syncMutex.requestCancel();
    _syncNowUseCase.cancelActiveTransfers();
  }

  /// Attempts to perform an immediate sync if no other sync is running.
  /// If [force] is true, bypasses cooldown and auto-sync preferences.
  Future<Result<void>> performImmediateSync({bool force = false}) async {
    if (!force) {
      if (_canAutoSync != null) {
        final allowed = await _canAutoSync!();
        if (!allowed) {
          return const Success(null);
        }
      }

      if (_lastSyncTime != null) {
        final now = DateTime.now().toUtc();
        if (now.difference(_lastSyncTime!) < _syncCooldown) {
          appLogger.d('Sync skipped: Cooldown period active.');
          return const Success(null);
        }
      }
    }

    if (!_syncMutex.tryAcquire()) {
      appLogger.w('Sync skipped: A sync operation is already in progress.');
      if (force) {
        return const Error(
          SyncFailure('Sync already in progress. Please wait for it to finish.'),
        );
      }
      return const Success(null);
    }

    try {
      final result = await _syncNowUseCase();
      if (result is Success) {
        _lastSyncTime = DateTime.now().toUtc();
      }
      return result;
    } finally {
      _syncMutex.release();
    }
  }
}

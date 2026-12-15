import 'dart:async';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Provides a global mechanism to prevent overlapping sync operations.
/// Essential for ensuring foreground and background syncs don't collide.
class SyncMutex {
  bool _isSyncing = false;
  bool _cancelRequested = false;
  final StreamController<bool> _stateController =
      StreamController<bool>.broadcast();

  /// Returns true if a sync is currently in progress.
  bool get isSyncing => _isSyncing;

  /// Returns true if cancellation has been requested for the active sync.
  bool get isCancelRequested => _cancelRequested;

  /// Broadcasts changes whenever a sync acquires or releases the mutex.
  Stream<bool> get isSyncingStream => _stateController.stream;

  /// Attempts to acquire the sync lock.
  /// Returns true if acquired successfully, false if already syncing.
  bool tryAcquire() {
    if (_isSyncing) return false;
    _isSyncing = true;
    _cancelRequested = false;
    if (!_stateController.isClosed) {
      _stateController.add(true);
    }
    return true;
  }

  /// Requests graceful cancellation of the currently running sync.
  void requestCancel() {
    if (_isSyncing) {
      _cancelRequested = true;
    }
  }

  /// Clears any pending cancellation flag.
  void clearCancel() {
    _cancelRequested = false;
  }

  /// Releases the sync lock.
  void release() {
    _isSyncing = false;
    _cancelRequested = false;
    if (!_stateController.isClosed) {
      _stateController.add(false);
    }
  }

  void dispose() {
    _stateController.close();
  }
}

final syncMutexProvider = Provider<SyncMutex>((ref) {
  final mutex = SyncMutex();
  ref.onDispose(mutex.dispose);
  return mutex;
});

/// Reactive indicator of whether any sync (foreground or background) is active.
final isSyncRunningProvider = StreamProvider<bool>((ref) async* {
  final mutex = ref.watch(syncMutexProvider);
  yield mutex.isSyncing;
  yield* mutex.isSyncingStream;
});

import 'dart:async';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:ketion/core/database/app_database.dart';
import 'package:ketion/core/errors/failures.dart';
import 'package:ketion/core/security/device_identity.dart';
import 'package:ketion/core/utils/logger.dart';
import 'package:ketion/core/utils/result.dart';
import 'package:ketion/features/auth/presentation/providers/auth_providers.dart';
import 'package:ketion/features/settings/presentation/providers/settings_providers.dart';
import 'package:ketion/features/sync/data/utils/drive_constants.dart';
import 'package:ketion/features/sync/domain/entities/sync_state_entity.dart';
import 'package:ketion/features/sync/presentation/providers/sync_providers.dart';

enum SyncUiStatus {
  savedLocally,
  syncPending,
  syncing,
  synced,
  offline,
  syncFailed,
  authenticationRequired,
}

class SyncUiState {
  final SyncUiStatus status;
  final DateTime? lastSyncedAt;
  final String? errorMessage;
  final String? accountEmail;
  final bool isAuthenticated;

  const SyncUiState({
    this.status = SyncUiStatus.savedLocally,
    this.lastSyncedAt,
    this.errorMessage,
    this.accountEmail,
    this.isAuthenticated = false,
  });

  SyncUiState copyWith({
    SyncUiStatus? status,
    DateTime? lastSyncedAt,
    String? errorMessage,
    bool clearError = false,
    String? accountEmail,
    bool clearEmail = false,
    bool? isAuthenticated,
  }) {
    return SyncUiState(
      status: status ?? this.status,
      lastSyncedAt: lastSyncedAt ?? this.lastSyncedAt,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
      accountEmail: clearEmail ? null : (accountEmail ?? this.accountEmail),
      isAuthenticated: isAuthenticated ?? this.isAuthenticated,
    );
  }
}

class SyncController extends StateNotifier<SyncUiState> {
  final Ref _ref;
  bool _operationInFlight = false;

  SyncController(this._ref) : super(const SyncUiState()) {
    unawaited(_init());
  }

  Future<void> _init() async {
    final authService = _ref.read(authServiceProvider);
    final isSignedIn = await authService.isSignedIn();
    final email = await authService.getAccountEmail();

    DateTime? lastSync;
    try {
      final deviceId = await DeviceIdentity.getDeviceId();
      final providerId = _ref.read(syncProviderInterfaceProvider).providerId;
      final stateRes = await _ref
          .read(syncStateRepositoryProvider)
          .getSyncState(deviceId, providerId);
      if (stateRes is Success<SyncStateEntity?> && stateRes.value != null) {
        lastSync = stateRes.value!.lastSyncTime;
      }
    } catch (e) {
      appLogger.w('Failed to load saved sync state: $e');
    }

    if (!isSignedIn) {
      state = state.copyWith(
        status: SyncUiStatus.authenticationRequired,
        isAuthenticated: false,
        clearEmail: true,
        lastSyncedAt: lastSync,
      );
      return;
    }

    state = state.copyWith(
      status: lastSync != null ? SyncUiStatus.synced : SyncUiStatus.savedLocally,
      isAuthenticated: true,
      accountEmail: email,
      lastSyncedAt: lastSync,
      clearError: true,
    );
  }

  void _clearProgress() {
    _ref.read(syncProgressProvider.notifier).state = null;
  }

  void cancelSync() {
    _ref.read(syncSchedulerProvider).cancelActiveSync();
  }

  Future<Result<void>> signIn() async {
    if (_operationInFlight || _ref.read(syncMutexProvider).isSyncing) {
      return const Error(SyncFailure('Sync already in progress'));
    }

    _operationInFlight = true;
    state = state.copyWith(status: SyncUiStatus.syncing, clearError: true);
    _ref.read(syncProgressProvider.notifier).state = const SyncProgressSnapshot(
      progress: 0.0,
      message: 'Signing in with Google...',
    );

    try {
      final authService = _ref.read(authServiceProvider);
      final result = await authService.signIn(DriveConstants.oauthScopes);

      if (result is Error<String>) {
        final failure = result.failure;
        state = state.copyWith(
          status: failure is NetworkFailure
              ? SyncUiStatus.offline
              : SyncUiStatus.authenticationRequired,
          isAuthenticated: false,
          errorMessage: failure.message,
        );
        return Error(failure);
      }

      final email = await authService.getAccountEmail();
      state = state.copyWith(
        isAuthenticated: true,
        accountEmail: email,
        clearError: true,
      );

      // Schedule periodic background sync on Android/iOS after sign-in.
      try {
        final settings =
            await _ref.read(settingsRepositoryProvider).getSettings();
        await _ref.read(appSettingsProvider.notifier).applySyncSchedule(
              settings.syncFrequency,
              autoSync: settings.autoSync,
            );
      } catch (e) {
        appLogger.w('Failed to apply sync schedule after sign-in: $e');
      }

      // Run initial sync directly without re-checking `_operationInFlight` / `SyncUiStatus.syncing`.
      return await _executeSync();
    } catch (e) {
      final failure = SyncFailure('Sign in failed: $e', error: e);
      state = state.copyWith(
        status: SyncUiStatus.authenticationRequired,
        isAuthenticated: false,
        errorMessage: failure.message,
      );
      return Error(failure);
    } finally {
      _clearProgress();
      _operationInFlight = false;
    }
  }

  Future<void> signOut() async {
    if (_operationInFlight || _ref.read(syncMutexProvider).isSyncing) {
      return;
    }
    final authService = _ref.read(authServiceProvider);
    await authService.signOut();
    await _ref.read(syncSchedulerProvider).cancelBackgroundSync();
    _clearProgress();
    _operationInFlight = false;
    state = const SyncUiState(
      status: SyncUiStatus.authenticationRequired,
      isAuthenticated: false,
    );
  }

  Future<Result<void>> syncNow() async {
    if (_operationInFlight || _ref.read(syncMutexProvider).isSyncing) {
      return const Error(SyncFailure('Sync already in progress'));
    }

    _operationInFlight = true;
    try {
      final authService = _ref.read(authServiceProvider);
      final isSignedIn = await authService.isSignedIn();
      if (!isSignedIn) {
        state = state.copyWith(
          status: SyncUiStatus.authenticationRequired,
          isAuthenticated: false,
          errorMessage: 'Please sign in to Google Drive to sync.',
        );
        return const Error(
          SyncFailure(
            'Please sign in to Google Drive to sync.',
            isAuthError: true,
          ),
        );
      }

      state = state.copyWith(status: SyncUiStatus.syncing, clearError: true);
      return await _executeSync();
    } catch (e) {
      final failure = SyncFailure('Sync failed: $e', error: e);
      state = state.copyWith(
        status: SyncUiStatus.syncFailed,
        errorMessage: failure.message,
      );
      return Error(failure);
    } finally {
      _clearProgress();
      _operationInFlight = false;
    }
  }

  Future<Result<void>> _executeSync() async {
    final authService = _ref.read(authServiceProvider);
    final result = await _ref
        .read(syncSchedulerProvider)
        .performImmediateSync(force: true);

    if (result is Success) {
      final email = await authService.getAccountEmail();
      state = state.copyWith(
        status: SyncUiStatus.synced,
        isAuthenticated: true,
        accountEmail: email ?? state.accountEmail,
        lastSyncedAt: DateTime.now().toUtc(),
        clearError: true,
      );
    } else if (result is Error) {
      final failure = result.failure;
      if (failure is SyncFailure && failure.isCancelled) {
        state = state.copyWith(
          status: state.lastSyncedAt != null
              ? SyncUiStatus.synced
              : SyncUiStatus.syncPending,
          clearError: true,
        );
        return result;
      }
      if (failure is SyncFailure &&
          failure.message.toLowerCase().contains('already in progress')) {
        // Keep active syncing UI instead of surfacing a red error.
        state = state.copyWith(status: SyncUiStatus.syncing, clearError: true);
        return result;
      }
      appLogger.e('Sync failed: ${failure.message}');
      if (failure is NetworkFailure) {
        state = state.copyWith(
          status: SyncUiStatus.offline,
          errorMessage: failure.message,
        );
      } else if (failure is SyncFailure && failure.isAuthError) {
        state = state.copyWith(
          status: SyncUiStatus.authenticationRequired,
          isAuthenticated: false,
          errorMessage: failure.message,
        );
      } else {
        state = state.copyWith(
          status: SyncUiStatus.syncFailed,
          errorMessage: failure.message,
        );
      }
    }

    return result;
  }

  Future<Result<void>> fullResync() async {
    if (_operationInFlight || _ref.read(syncMutexProvider).isSyncing) {
      return const Error(SyncFailure('Sync already in progress'));
    }

    _operationInFlight = true;
    try {
      final deviceId = await DeviceIdentity.getDeviceId();
      final providerId = _ref.read(syncProviderInterfaceProvider).providerId;
      // Clear processed batches so Full Resync re-applies any batch whose local
      // rows are missing/stale while ConflictResolver still guards newer edits.
      final db = _ref.read(appDatabaseProvider);
      await db.delete(db.processedBatches).go();
      await _ref.read(syncStateRepositoryProvider).saveSyncState(
            SyncStateEntity(
              deviceId: deviceId,
              provider: providerId,
              lastDriveCursor: null,
              lastSyncTime: state.lastSyncedAt,
            ),
          );
      state = state.copyWith(status: SyncUiStatus.syncing, clearError: true);
      return await _executeSync();
    } catch (e) {
      final failure = StorageFailure('Failed to reset sync cursor: $e');
      state = state.copyWith(
        status: SyncUiStatus.syncFailed,
        errorMessage: failure.message,
      );
      return Error(failure);
    } finally {
      _clearProgress();
      _operationInFlight = false;
    }
  }

  void markSyncPending() {
    if (!_operationInFlight &&
        state.status != SyncUiStatus.authenticationRequired &&
        state.status != SyncUiStatus.syncing) {
      state = state.copyWith(status: SyncUiStatus.syncPending);
    }
  }
}

final syncControllerProvider =
    StateNotifierProvider<SyncController, SyncUiState>((ref) {
  return SyncController(ref);
});

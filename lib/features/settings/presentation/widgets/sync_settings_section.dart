import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:ketion/core/errors/failures.dart';
import 'package:ketion/core/utils/result.dart';
import 'package:ketion/features/settings/domain/models/app_settings_model.dart';
import 'package:ketion/features/settings/presentation/providers/settings_providers.dart';
import 'package:ketion/features/sync/presentation/providers/sync_providers.dart';

class SyncSettingsSection extends ConsumerWidget {
  final AppSettingsModel settings;

  const SyncSettingsSection({
    super.key,
    required this.settings,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final syncState = ref.watch(syncControllerProvider);
    final isSyncRunning = ref.watch(isSyncRunningProvider).valueOrNull ?? false;
    final isSyncActive =
        syncState.status == SyncUiStatus.syncing || isSyncRunning;
    final syncProgress = ref.watch(syncProgressProvider);
    final pendingCountAsync = ref.watch(pendingSyncCountProvider);
    final pendingCount = pendingCountAsync.valueOrNull ?? 0;
    final theme = Theme.of(context);
    final showError = syncState.errorMessage != null &&
        !isSyncActive &&
        !syncState.errorMessage!.toLowerCase().contains('already in progress');

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Padding(
          padding: EdgeInsets.all(16.0),
          child: Text(
            'Google Drive Sync',
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.bold,
              color: Colors.grey,
            ),
          ),
        ),
        ListTile(
          leading: Icon(
            syncState.isAuthenticated ? Icons.cloud_done : Icons.cloud_off,
            color: syncState.isAuthenticated
                ? theme.colorScheme.primary
                : theme.colorScheme.onSurfaceVariant,
          ),
          title: Text(
            syncState.isAuthenticated
                ? (syncState.accountEmail ?? 'Connected to Google Drive')
                : 'Google Drive Account',
          ),
          subtitle: Text(
            _buildSubtitle(syncState, syncProgress, pendingCount, isSyncActive),
          ),
          trailing: syncState.isAuthenticated
              ? TextButton(
                  onPressed:
                      isSyncActive ? null : () => _handleSignOut(context, ref),
                  child: const Text('Sign Out'),
                )
              : ElevatedButton(
                  onPressed:
                      isSyncActive ? null : () => _handleSignIn(context, ref),
                  child: const Text('Sign In'),
                ),
        ),
        if (isSyncActive)
          Padding(
            padding: const EdgeInsets.only(
              left: 16.0,
              right: 16.0,
              bottom: 12.0,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                LinearProgressIndicator(
                  value: syncProgress != null && syncProgress.progress > 0
                      ? syncProgress.progress.clamp(0.0, 1.0)
                      : null,
                  minHeight: 6,
                  borderRadius: BorderRadius.circular(3),
                ),
                const SizedBox(height: 6),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        syncProgress?.message ?? 'Syncing...',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                    Text(
                      '${syncProgress?.percentage ?? 0}%',
                      style: theme.textTheme.bodySmall?.copyWith(
                        fontWeight: FontWeight.w600,
                        color: theme.colorScheme.primary,
                      ),
                    ),
                    const SizedBox(width: 8),
                    TextButton(
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        minimumSize: Size.zero,
                      ),
                      onPressed: () {
                        ref.read(syncControllerProvider.notifier).cancelSync();
                      },
                      child: const Text('Stop'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        if (showError)
          Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: 16.0,
              vertical: 4.0,
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  Icons.error_outline,
                  color: theme.colorScheme.error,
                  size: 16,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    syncState.errorMessage!,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.error,
                    ),
                  ),
                ),
              ],
            ),
          ),
        SwitchListTile(
          secondary: const Icon(Icons.sync_rounded),
          title: const Text('Auto Sync'),
          subtitle: const Text(
            'Sync automatically on launch, resume, and reconnect',
          ),
          value: settings.autoSync,
          onChanged: (bool value) {
            ref.read(appSettingsProvider.notifier).updateAutoSync(value);
          },
        ),
        ListTile(
          leading: const Icon(Icons.timer),
          title: const Text('Sync Frequency'),
          trailing: DropdownButton<String>(
            value: settings.syncFrequency,
            onChanged: (String? newValue) {
              if (newValue != null) {
                ref
                    .read(appSettingsProvider.notifier)
                    .updateSyncFrequency(newValue);
              }
            },
            items: <String>[
              'Manual',
              '15 minutes',
              '30 minutes',
              '1 hour',
              'Daily',
            ].map<DropdownMenuItem<String>>((String value) {
              return DropdownMenuItem<String>(
                value: value,
                child: Text(value),
              );
            }).toList(),
          ),
        ),
        ListTile(
          leading: const Icon(Icons.sync),
          title: const Text('Sync Now'),
          subtitle: const Text('Upload local changes and fetch remote updates'),
          enabled: !isSyncActive,
          onTap: isSyncActive ? null : () => _handleSyncNow(context, ref),
        ),
        ListTile(
          leading: const Icon(Icons.cloud_download_outlined),
          title: const Text('Full Resync'),
          subtitle: const Text(
            'Re-scan Google Drive history for missed changes',
          ),
          enabled: syncState.isAuthenticated && !isSyncActive,
          onTap: syncState.isAuthenticated && !isSyncActive
              ? () => _handleFullResync(context, ref)
              : null,
        ),
      ],
    );
  }

  String _buildSubtitle(
    SyncUiState syncState,
    SyncProgressSnapshot? syncProgress,
    int pendingCount,
    bool isSyncActive,
  ) {
    final statusText = isSyncActive
        ? (syncProgress != null
            ? 'Syncing... ${syncProgress.percentage}%'
            : 'Syncing...')
        : _getStatusText(syncState.status);
    final parts = <String>[statusText];
    if (pendingCount > 0) {
      parts.add('$pendingCount pending');
    }
    if (syncState.lastSyncedAt != null) {
      final local = syncState.lastSyncedAt!.toLocal();
      final formatted =
          '${local.year}-${_two(local.month)}-${_two(local.day)} ${_two(local.hour)}:${_two(local.minute)}';
      parts.add('Last: $formatted');
    }
    return parts.join(' • ');
  }

  String _two(int value) => value.toString().padLeft(2, '0');

  String _getStatusText(SyncUiStatus status) {
    switch (status) {
      case SyncUiStatus.savedLocally:
        return 'Saved locally';
      case SyncUiStatus.syncPending:
        return 'Sync pending';
      case SyncUiStatus.syncing:
        return 'Syncing...';
      case SyncUiStatus.synced:
        return 'Synced';
      case SyncUiStatus.offline:
        return 'Offline';
      case SyncUiStatus.syncFailed:
        return 'Sync failed';
      case SyncUiStatus.authenticationRequired:
        return 'Sign in required';
    }
  }

  Future<void> _handleSignIn(BuildContext context, WidgetRef ref) async {
    final result = await ref.read(syncControllerProvider.notifier).signIn();
    if (!context.mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    if (result is Success) {
      messenger.showSnackBar(
        const SnackBar(
          content: Text('Connected to Google Drive and synced successfully.'),
        ),
      );
    } else if (result is Error) {
      messenger.showSnackBar(
        SnackBar(content: Text(result.failure.message)),
      );
    }
  }

  Future<void> _handleSignOut(BuildContext context, WidgetRef ref) async {
    await ref.read(syncControllerProvider.notifier).signOut();
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Signed out of Google Drive.')),
    );
  }

  Future<void> _handleSyncNow(BuildContext context, WidgetRef ref) async {
    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(const SnackBar(content: Text('Syncing...')));

    final result = await ref.read(syncControllerProvider.notifier).syncNow();
    if (!context.mounted) return;
    messenger.hideCurrentSnackBar();
    if (result is Success) {
      messenger.showSnackBar(
        const SnackBar(content: Text('Sync completed successfully')),
      );
    } else if (result is Error) {
      final failure = result.failure;
      if (failure is SyncFailure &&
          (failure.isCancelled ||
              failure.message.toLowerCase().contains('already in progress'))) {
        return;
      }
      messenger.showSnackBar(
        SnackBar(content: Text('Sync failed: ${failure.message}')),
      );
    }
  }

  Future<void> _handleFullResync(BuildContext context, WidgetRef ref) async {
    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      const SnackBar(content: Text('Running full resync...')),
    );

    final result =
        await ref.read(syncControllerProvider.notifier).fullResync();
    if (!context.mounted) return;
    messenger.hideCurrentSnackBar();
    if (result is Success) {
      messenger.showSnackBar(
        const SnackBar(content: Text('Full resync completed successfully')),
      );
    } else if (result is Error) {
      final failure = result.failure;
      if (failure is SyncFailure &&
          (failure.isCancelled ||
              failure.message.toLowerCase().contains('already in progress'))) {
        return;
      }
      messenger.showSnackBar(
        SnackBar(content: Text('Full resync failed: ${failure.message}')),
      );
    }
  }
}

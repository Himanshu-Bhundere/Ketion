import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:ketion/features/sync/presentation/providers/sync_providers.dart';

/// Modal shown when the user attempts a destructive deletion (attachment or
/// note) while a sync operation is actively running.
///
/// Users can wait until sync finishes (the dialog auto-closes and returns
/// `true`), stop the active sync (returns `true` once it exits), or cancel the
/// deletion (returns `false`).
class SyncGuardDialog extends ConsumerStatefulWidget {
  final String actionDescription;

  const SyncGuardDialog({
    super.key,
    required this.actionDescription,
  });

  /// Checks whether sync is currently running and, if so, prompts the user to
  /// wait for it to finish, stop sync, or cancel the action.
  ///
  /// Returns `true` when it is safe to proceed with the action, or `false` if
  /// the user cancelled (or the widget unmounted before proceeding).
  static Future<bool> ensureNotSyncing(
    BuildContext context,
    WidgetRef ref, {
    required String actionDescription,
  }) async {
    final isMutexSyncing = ref.read(syncMutexProvider).isSyncing;
    final isControllerSyncing =
        ref.read(syncControllerProvider).status == SyncUiStatus.syncing;
    if (!isMutexSyncing && !isControllerSyncing) {
      return true;
    }
    if (!context.mounted) return false;

    final result = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => SyncGuardDialog(actionDescription: actionDescription),
    );
    return result ?? false;
  }

  @override
  ConsumerState<SyncGuardDialog> createState() => _SyncGuardDialogState();
}

class _SyncGuardDialogState extends ConsumerState<SyncGuardDialog> {
  bool _stopping = false;
  bool _didPop = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _popIfIdle());
  }

  void _popIfIdle() {
    if (_didPop || !mounted) return;
    final mutexBusy = ref.read(syncMutexProvider).isSyncing;
    final controllerBusy =
        ref.read(syncControllerProvider).status == SyncUiStatus.syncing;
    if (!mutexBusy && !controllerBusy) {
      _didPop = true;
      Navigator.of(context).pop(true);
    }
  }

  Future<void> _handleStopSync() async {
    setState(() => _stopping = true);
    ref.read(syncControllerProvider.notifier).cancelSync();
    for (var i = 0; i < 100 && mounted && !_didPop; i++) {
      _popIfIdle();
      if (_didPop) return;
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    _popIfIdle();
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<AsyncValue<bool>>(isSyncRunningProvider, (_, __) => _popIfIdle());
    ref.listen<SyncUiState>(syncControllerProvider, (_, __) => _popIfIdle());

    final syncProgress = ref.watch(syncProgressProvider);
    final theme = Theme.of(context);

    return PopScope(
      canPop: false,
      child: AlertDialog(
        title: const Row(
          children: [
            Icon(Icons.sync),
            SizedBox(width: 8),
            Text('Sync in progress'),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Please wait for sync to finish before you '
              '${widget.actionDescription}, or stop the current sync to avoid '
              'sync errors.',
            ),
            const SizedBox(height: 16),
            LinearProgressIndicator(
              value: syncProgress != null && syncProgress.progress > 0
                  ? syncProgress.progress.clamp(0.0, 1.0)
                  : null,
              minHeight: 6,
              borderRadius: BorderRadius.circular(3),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: Text(
                    _stopping
                        ? 'Stopping sync...'
                        : (syncProgress?.message ?? 'Syncing...'),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  '${syncProgress?.percentage ?? 0}%',
                  style: theme.textTheme.bodySmall?.copyWith(
                    fontWeight: FontWeight.w600,
                    color: theme.colorScheme.primary,
                  ),
                ),
              ],
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () {
              if (!_didPop) {
                _didPop = true;
                Navigator.of(context).pop(false);
              }
            },
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: _stopping ? null : _handleStopSync,
            child: Text(_stopping ? 'Stopping...' : 'Stop Sync'),
          ),
        ],
      ),
    );
  }
}

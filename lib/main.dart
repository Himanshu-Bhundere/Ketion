import 'dart:async';
import 'dart:io' as io;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:desktop_drop/desktop_drop.dart';
import 'package:ketion/core/bootstrap/app_bootstrap.dart';
import 'package:ketion/core/utils/mime_type_utils.dart';
import 'package:ketion/core/theme/app_theme.dart';
import 'package:ketion/core/theme/app_colors.dart';
import 'package:ketion/core/router/app_router.dart';
import 'package:ketion/core/router/routes.dart';
import 'package:ketion/features/settings/presentation/providers/settings_providers.dart';
import 'package:ketion/features/reminders/domain/models/reminder_kind.dart';
import 'package:ketion/features/reminders/presentation/providers/reminder_providers.dart';
import 'package:ketion/features/reminders/presentation/services/ios_alarmkit_service.dart';
import 'package:ketion/core/bootstrap/notification_bootstrap.dart';
import 'package:ketion/features/assistive_ball/presentation/widgets/root_assistive_ball_overlay.dart';
import 'package:ketion/features/incoming_share/data/services/incoming_share_service.dart';
import 'package:ketion/features/incoming_share/domain/models/incoming_share_item.dart';
import 'package:ketion/features/incoming_share/presentation/providers/incoming_share_provider.dart';
import 'package:ketion/features/auth/presentation/providers/auth_providers.dart';
import 'package:ketion/features/media/data/repositories/attachment_repository_impl.dart';
import 'package:ketion/features/media/presentation/providers/attachment_provider.dart';
import 'package:ketion/features/sync/presentation/providers/sync_providers.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  try {
    await AppBootstrap.initialize();
  } catch (error, stackTrace) {
    debugPrint('Ketion startup failed: $error');
    debugPrintStack(stackTrace: stackTrace);
  }

  runApp(
    const ProviderScope(
      child: KetionApp(),
    ),
  );
}

class KetionApp extends ConsumerStatefulWidget {
  const KetionApp({super.key});

  @override
  ConsumerState<KetionApp> createState() => _KetionAppState();
}

class _KetionAppState extends ConsumerState<KetionApp>
    with WidgetsBindingObserver {
  Timer? _reminderCleanupTimer;
  Timer? _alarmWatchTimer;
  final Set<String> _triggeredAlarmKeys = {};
  bool _isReminderCleanupRunning = false;
  bool _isAlarmCheckRunning = false;
  StreamSubscription<List<IncomingShareItem>>? _shareSubscription;

  Future<void> _restoreReminderSchedules() async {
    if (kIsWeb) return;

    try {
      final reminders = await ref
          .read(reminderRepositoryProvider)
          .watchAllActiveReminders()
          .first;

      final scheduler = ref.read(reminderSchedulerProvider);

      for (final reminder in reminders) {
        if (reminder.completed || reminder.deleted) {
          continue;
        }

        final effectiveTime =
            reminder.snoozeUntil != null &&
                    reminder.snoozeUntil!.isAfter(DateTime.now())
                ? reminder.snoozeUntil!
                : reminder.reminderTime;

        if (!effectiveTime.isAfter(DateTime.now())) {
          continue;
        }

        final reminderToSchedule = reminder.copyWith(
          reminderTime: effectiveTime,
        );

        try {
          await scheduler.scheduleReminder(reminderToSchedule);
        } catch (error, stackTrace) {
          debugPrint(
            'Failed to restore reminder ${reminder.id}: $error',
          );
          debugPrintStack(stackTrace: stackTrace);
        }
      }
    } catch (error, stackTrace) {
      debugPrint('Reminder schedule restoration failed: $error');
      debugPrintStack(stackTrace: stackTrace);
    }
  }

  Future<void> _checkForegroundAlarms() async {
    final lifecycleState = WidgetsBinding.instance.lifecycleState;
    final canRing = lifecycleState == null ||
        lifecycleState == AppLifecycleState.resumed ||
        (!kIsWeb &&
            defaultTargetPlatform == TargetPlatform.windows &&
            lifecycleState == AppLifecycleState.inactive);
    if (_isAlarmCheckRunning || !mounted || !canRing) {
      return;
    }

    _isAlarmCheckRunning = true;
    try {
      final reminders = await ref
          .read(reminderRepositoryProvider)
          .watchAllActiveReminders()
          .first;
      final syncState = await IosAlarmKitService.getSyncState();
      final now = DateTime.now();

      for (final reminder in reminders) {
        if (reminder.kind != ReminderKind.alarm ||
            reminder.completed ||
            reminder.deleted) {
          continue;
        }

        final fireTime = (reminder.snoozeUntil != null &&
                reminder.snoozeUntil!.isAfter(reminder.reminderTime))
            ? reminder.snoozeUntil!
            : reminder.reminderTime;
        final key = '${reminder.id}_${fireTime.toUtc().millisecondsSinceEpoch}';
        if (_triggeredAlarmKeys.contains(key)) {
          continue;
        }

        final diff = now.difference(fireTime);
        if (!diff.isNegative && diff < const Duration(minutes: 5)) {
          final normalizedId = reminder.id.toLowerCase();
          if (syncState != null &&
              syncState.scheduledIds.contains(normalizedId) &&
              !syncState.activeIds.contains(normalizedId)) {
            _triggeredAlarmKeys.add(key);
            await _applyAlarmKitAction(
              PendingAlarmKitAction(
                action: 'dismiss',
                reminderId: reminder.id,
                occurrenceTime: fireTime,
              ),
            );
            continue;
          }

          _triggeredAlarmKeys.add(key);
          final currentPath = appRouter
              .routerDelegate.currentConfiguration.lastOrNull?.matchedLocation;
          if (currentPath != '/alarm-ringing/${reminder.id}') {
            await NotificationBootstrap.bringWindowsAppToFront();
            await appRouter.pushNamed(
              Routes.alarmRingingName,
              pathParameters: {'reminderId': reminder.id},
              extra: {'occurrenceTime': fireTime},
            );
          }
          break;
        }
      }
    } catch (error, stackTrace) {
      debugPrint('Foreground alarm check failed: $error');
      debugPrintStack(stackTrace: stackTrace);
    } finally {
      _isAlarmCheckRunning = false;
    }
  }

  Future<void> _applyAlarmKitAction(PendingAlarmKitAction item) async {
    if (item.action == 'dismiss') {
      final repo = ref.read(reminderRepositoryProvider);
      final reminder = await repo.getReminder(item.reminderId);
      if (reminder == null || reminder.deleted || reminder.completed) {
        return;
      }

      final fireTime = (reminder.snoozeUntil != null &&
              reminder.snoozeUntil!.isAfter(reminder.reminderTime))
          ? reminder.snoozeUntil!
          : reminder.reminderTime;
      if (item.occurrenceTime == null &&
          reminder.recurrenceRule != null &&
          fireTime.isAfter(DateTime.now())) {
        return;
      }

      _triggeredAlarmKeys.add(
        '${reminder.id}_${fireTime.toUtc().millisecondsSinceEpoch}',
      );
      await ref.read(notificationActionDispatcherProvider).handleAction(
            actionId: 'dismiss',
            payload: item.reminderId,
            occurrenceTime: item.occurrenceTime ?? fireTime,
          );
    } else if (item.action == 'snooze') {
      final repo = ref.read(reminderRepositoryProvider);
      final reminder = await repo.getReminder(item.reminderId);
      if (reminder != null && item.occurrenceTime != null) {
        await repo.updateReminder(
          reminder.copyWith(
            snoozeUntil: item.occurrenceTime,
            updatedAt: DateTime.now().toUtc(),
          ),
        );
      }
    }
  }

  Future<void> _consumePendingAlarmKitActions() async {
    final actions = await IosAlarmKitService.consumePendingActions();
    for (final item in actions) {
      await _applyAlarmKitAction(item);
    }
  }

  Future<void> _syncOnResume() async {
    await _consumePendingAlarmKitActions();
    await _cleanupExpiredReminders();
    await _checkForegroundAlarms();
  }

  Future<void> _cleanupExpiredReminders() async {
    if (_isReminderCleanupRunning) return;

    _isReminderCleanupRunning = true;

    try {
      await ref
          .read(reminderExpiryServiceProvider)
          .cleanupExpiredReminders();
    } catch (error, stackTrace) {
      debugPrint('Reminder expiry cleanup failed: $error');
      debugPrintStack(stackTrace: stackTrace);
    } finally {
      _isReminderCleanupRunning = false;
    }
  }

  Future<void> _openPendingAlarm(
    PendingNotificationNavigation pending, {
    int remainingAttempts = 20,
  }) async {
    if (!mounted) return;
    final ctx = rootNavigatorKey.currentContext;
    if (ctx != null && ctx.mounted) {
      final currentPath = appRouter
          .routerDelegate.currentConfiguration.lastOrNull?.matchedLocation;
      if (currentPath != '/alarm-ringing/${pending.reminderId}') {
        await NotificationBootstrap.bringWindowsAppToFront();
        await appRouter.pushNamed(
          Routes.alarmRingingName,
          pathParameters: {'reminderId': pending.reminderId},
          extra: {'occurrenceTime': pending.occurrenceTime},
        );
      }
      return;
    }

    if (remainingAttempts <= 0) return;
    Future.delayed(const Duration(milliseconds: 50), () {
      if (!mounted) return;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        unawaited(
          _openPendingAlarm(
            pending,
            remainingAttempts: remainingAttempts - 1,
          ),
        );
      });
    });
  }

  Future<void> _dispatchIncomingShares(
    List<IncomingShareItem> items, {
    int remainingAttempts = 20,
  }) async {
    if (!mounted || items.isEmpty) return;

    final ctx = rootNavigatorKey.currentContext;
    if (ctx != null && ctx.mounted) {
      await ref
          .read(incomingShareCoordinatorProvider)
          .handleIncomingItems(ctx, items);
      return;
    }

    if (remainingAttempts <= 0) return;
    Future.delayed(const Duration(milliseconds: 50), () {
      if (!mounted) return;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        unawaited(
          _dispatchIncomingShares(
            items,
            remainingAttempts: remainingAttempts - 1,
          ),
        );
      });
    });
  }

  Future<void> _consumePendingShares(IncomingShareService shareService) async {
    final pendingShares = await shareService.getPendingShares();
    if (pendingShares.isEmpty || !mounted) return;
    await shareService.clearPendingShares();
    await _dispatchIncomingShares(pendingShares);
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    IosAlarmKitService.setPendingActionsHandler(() {
      if (mounted) {
        unawaited(_consumePendingAlarmKitActions());
      }
    });

    _reminderCleanupTimer = Timer.periodic(
      const Duration(seconds: 15),
      (_) => _cleanupExpiredReminders(),
    );
    _alarmWatchTimer = Timer.periodic(
      const Duration(seconds: 5),
      (_) => unawaited(_checkForegroundAlarms()),
    );

    // Eagerly connect notification action dispatcher to Riverpod
    Future.microtask(() async {
      ref.read(notificationActionDispatcherProvider);

      // Initialize sync scheduler for foreground timer, resume & connectivity sync
      final syncScheduler = ref.read(syncSchedulerProvider);
      try {
        final isSignedIn = await ref.read(authServiceProvider).isSignedIn();
        if (isSignedIn) {
          final settings =
              await ref.read(settingsRepositoryProvider).getSettings();
          await ref.read(appSettingsProvider.notifier).applySyncSchedule(
                settings.syncFrequency,
                autoSync: settings.autoSync,
              );
          unawaited(syncScheduler.performImmediateSync());
        }
      } catch (error, stackTrace) {
        debugPrint('Initial sync setup failed: $error');
        debugPrintStack(stackTrace: stackTrace);
      }

      await _consumePendingAlarmKitActions();

      await _restoreReminderSchedules();

      await _cleanupExpiredReminders();

      // Remove orphaned physical files (e.g. deleted videos locked in a prior session
      // or legacy unused `_thumb.jpg` duplicates).
      if (!kIsWeb) {
        try {
          await ref
              .read(attachmentRepositoryProvider)
              .garbageCollectOrphanedFiles();
        } catch (error) {
          debugPrint('Attachment orphan cleanup failed: $error');
        }
      }

      // Handle pending cold-start notification action (e.g. Complete/Snooze)
      final pendingAction = NotificationBootstrap.pendingAction;
      if (pendingAction != null) {
        NotificationBootstrap.pendingAction = null;
        await ref.read(notificationActionDispatcherProvider).handleAction(
              actionId: pendingAction.actionId,
              payload: pendingAction.reminderId,
              occurrenceTime: pendingAction.occurrenceTime,
            );
      }

      // Handle pending cold-start navigation
      final pending = NotificationBootstrap.pendingNavigation;
      if (pending != null && pending.type == 'alarm') {
        NotificationBootstrap.pendingNavigation = null;
        unawaited(_openPendingAlarm(pending));
      }
    });

    // Listen for incoming share intents (Android/iOS/Windows)
    final shareService = ref.read(incomingShareServiceProvider);
    _shareSubscription = shareService.onShareReceived.listen((items) {
      unawaited(_dispatchIncomingShares(items));
    });

    // Check for pending cold-start shares
    Future.delayed(const Duration(milliseconds: 600), () {
      if (!mounted) return;
      unawaited(_consumePendingShares(shareService));
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_syncOnResume());

      final shareService = ref.read(incomingShareServiceProvider);
      unawaited(_consumePendingShares(shareService));
    }
  }

  @override
  void dispose() {
    _shareSubscription?.cancel();
    _reminderCleanupTimer?.cancel();
    _alarmWatchTimer?.cancel();
    IosAlarmKitService.setPendingActionsHandler(null);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final settingsAsync = ref.watch(appSettingsProvider);

    return settingsAsync.when(
      data: (settings) {
        ThemeMode themeMode = ThemeMode.system;
        if (settings.themeMode == 'Light') {
          themeMode = ThemeMode.light;
        } else if (settings.themeMode == 'Dark') {
          themeMode = ThemeMode.dark;
        }

        return MaterialApp.router(
          title: 'Ketion',
          theme: AppTheme.getLightTheme(
            primaryColor: AppColors.getAccentColor(settings.accentColor.name),
            fontSizePreference: settings.fontSize,
          ),
          darkTheme: AppTheme.getDarkTheme(
            primaryColor: AppColors.getAccentColor(settings.accentColor.name),
            fontSizePreference: settings.fontSize,
          ),
          themeMode: themeMode,
          routerConfig: appRouter,
          builder: (context, child) {
            final isDragging = ref.watch(isDraggingFilesProvider);
            final activeUploads = ref.watch(activeAttachmentUploadsProvider);
            final currentUpload =
                activeUploads.isNotEmpty ? activeUploads.values.first : null;

            return DropTarget(
              onDragEntered: (_) {
                ref.read(isDraggingFilesProvider.notifier).state = true;
              },
              onDragExited: (_) {
                ref.read(isDraggingFilesProvider.notifier).state = false;
              },
              onDragDone: (detail) async {
                ref.read(isDraggingFilesProvider.notifier).state = false;
                if (detail.files.isEmpty) return;

                final items = <IncomingShareItem>[];
                for (final file in detail.files) {
                  if (!kIsWeb && await io.FileSystemEntity.isDirectory(file.path)) {
                    continue;
                  }
                  final length = await file.length();
                  final mimeType = MimeTypeUtils.resolve(
                    mimeType: file.mimeType,
                    filename: file.name,
                  );
                  items.add(
                    IncomingShareItem(
                      type: IncomingShareType.file,
                      name: file.name,
                      localPath: file.path,
                      mimeType: mimeType,
                      size: length,
                    ),
                  );
                }

                final targetContext =
                    rootNavigatorKey.currentContext ?? context;
                if (targetContext.mounted && items.isNotEmpty) {
                  await ref
                      .read(incomingShareCoordinatorProvider)
                      .handleIncomingItems(targetContext, items);
                }
              },
              child: Stack(
                children: [
                  RootAssistiveBallOverlay(
                    child: child ?? const SizedBox.shrink(),
                  ),
                  if (currentUpload != null)
                    Positioned(
                      left: 16,
                      right: 16,
                      bottom: 92,
                      child: SafeArea(
                        top: false,
                        child: IgnorePointer(
                          child: Center(
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 420),
                              child: Material(
                                elevation: 6,
                                borderRadius: BorderRadius.circular(12),
                                color: Theme.of(context)
                                    .colorScheme
                                    .surfaceContainerHighest,
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 14,
                                    vertical: 10,
                                  ),
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Row(
                                        children: [
                                          Icon(
                                            currentUpload.isDownload
                                                ? Icons.cloud_download_outlined
                                                : Icons.cloud_upload_outlined,
                                            size: 16,
                                            color: Theme.of(context)
                                                .colorScheme
                                                .primary,
                                          ),
                                          const SizedBox(width: 8),
                                          Expanded(
                                            child: Text(
                                              activeUploads.length > 1
                                                  ? '${currentUpload.label} (${activeUploads.length} active)...'
                                                  : '${currentUpload.label}...',
                                              style: Theme.of(context)
                                                  .textTheme
                                                  .bodySmall
                                                  ?.copyWith(
                                                    fontWeight: FontWeight.w600,
                                                  ),
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                            ),
                                          ),
                                          Text(
                                            '${currentUpload.percentage}%',
                                            style: Theme.of(context)
                                                .textTheme
                                                .bodySmall
                                                ?.copyWith(
                                                  fontWeight: FontWeight.bold,
                                                  color: Theme.of(context)
                                                      .colorScheme
                                                      .primary,
                                                ),
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 6),
                                      LinearProgressIndicator(
                                        value: currentUpload.progress > 0
                                            ? currentUpload.progress
                                                .clamp(0.0, 1.0)
                                            : null,
                                        minHeight: 4,
                                        borderRadius: BorderRadius.circular(2),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  if (isDragging)
                    Positioned.fill(
                      child: IgnorePointer(
                        child: Container(
                          color: Theme.of(context)
                              .colorScheme
                              .primary
                              .withValues(alpha: 0.15),
                          child: Center(
                            child: Card(
                              elevation: 8,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(16),
                                side: BorderSide(
                                  color: Theme.of(context).colorScheme.primary,
                                  width: 2,
                                ),
                              ),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 24,
                                  vertical: 20,
                                ),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      Icons.file_download_outlined,
                                      size: 48,
                                      color:
                                          Theme.of(context).colorScheme.primary,
                                    ),
                                    const SizedBox(height: 12),
                                    Text(
                                      'Drop files to attach to Ketion',
                                      style: Theme.of(context)
                                          .textTheme
                                          .titleMedium
                                          ?.copyWith(
                                            fontWeight: FontWeight.bold,
                                          ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            );
          },
        );
      },
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (err, stack) =>
          Center(child: Text('Failed to load settings: $err')),
    );
  }
}

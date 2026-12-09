import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:timezone/data/latest_all.dart' as tz;
import 'package:timezone/timezone.dart' as tz;
import 'package:ketion/core/utils/logger.dart';
import 'package:ketion/features/reminders/presentation/services/notification_action_dispatcher.dart';
import 'package:ketion/core/router/app_router.dart';
import 'package:ketion/core/router/routes.dart';

class PendingNotificationNavigation {
  final String reminderId;
  final String type;
  final DateTime? occurrenceTime;

  PendingNotificationNavigation({
    required this.reminderId,
    required this.type,
    this.occurrenceTime,
  });
}

class PendingNotificationAction {
  final String? actionId;
  final String reminderId;
  final DateTime? occurrenceTime;

  const PendingNotificationAction({
    required this.actionId,
    required this.reminderId,
    this.occurrenceTime,
  });
}

class ParsedNotificationResponse {
  final String reminderId;
  final String type;
  final DateTime? occurrenceTime;
  final String? actionId;

  const ParsedNotificationResponse({
    required this.reminderId,
    required this.type,
    this.occurrenceTime,
    this.actionId,
  });
}

class NotificationBootstrap {
  static final FlutterLocalNotificationsPlugin plugin =
      FlutterLocalNotificationsPlugin();
  static const MethodChannel _windowsChannel =
      MethodChannel('com.ketion.app/windows_notifications');

  static PendingNotificationNavigation? pendingNavigation;
  static PendingNotificationAction? pendingAction;
  static bool isInitialized = false;
  static String? initializationError;
  static bool _windowsProvisioned = false;

  static bool get isReady => isInitialized && initializationError == null;

  static Future<void> ensureWindowsToastProvisioned() async {
    if (kIsWeb ||
        defaultTargetPlatform != TargetPlatform.windows ||
        _windowsProvisioned) {
      return;
    }

    try {
      await _windowsChannel.invokeMethod<void>('ensureToastProvisioned');
      _windowsProvisioned = true;
    } on MissingPluginException {
      // Ignored in tests or environments without the Windows runner channel.
    } catch (e) {
      appLogger.w('Windows toast provisioning warning: $e');
    }
  }

  static Future<void> bringWindowsAppToFront() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.windows) {
      return;
    }

    try {
      await _windowsChannel.invokeMethod<void>('bringToFront');
    } on MissingPluginException {
      // Ignored in tests or environments without the Windows runner channel.
    } catch (e) {
      appLogger.w('Failed to bring Windows app to front: $e');
    }
  }

  static ParsedNotificationResponse parseNotificationResponse(
    NotificationResponse response,
  ) {
    String reminderId = response.payload ?? '';
    DateTime? occurrenceTime;
    String type = 'reminder';
    String? actionId;

    final rawPayload = response.payload;
    if (rawPayload != null && rawPayload.startsWith('{')) {
      try {
        final data = jsonDecode(rawPayload) as Map<String, dynamic>;
        reminderId = (data['id'] as String?) ?? '';
        occurrenceTime = data['occurrenceTime'] != null
            ? DateTime.tryParse(data['occurrenceTime'] as String)
            : null;
        type = data['type'] as String? ?? 'reminder';
        final jsonAction = data['action'] as String?;
        if (jsonAction != null && jsonAction.isNotEmpty) {
          actionId = jsonAction;
        }
      } catch (e) {
        appLogger.w('Failed to parse notification payload: $e');
      }
    }

    if (actionId == null &&
        response.actionId != null &&
        response.actionId!.isNotEmpty &&
        response.actionId != rawPayload &&
        response.notificationResponseType ==
            NotificationResponseType.selectedNotificationAction) {
      actionId = response.actionId;
    }

    return ParsedNotificationResponse(
      reminderId: reminderId,
      type: type,
      occurrenceTime: occurrenceTime,
      actionId: actionId,
    );
  }

  static Future<void> initialize() async {
    isInitialized = false;
    initializationError = null;
    _windowsProvisioned = false;
    try {
      tz.initializeTimeZones();
      String currentTimeZone = 'UTC';
      try {
        final timezoneInfo = await FlutterTimezone.getLocalTimezone();
        currentTimeZone = timezoneInfo.identifier;
        if (currentTimeZone.isNotEmpty && currentTimeZone != 'Etc/Unknown') {
          tz.setLocalLocation(tz.getLocation(currentTimeZone));
        }
      } catch (e) {
        appLogger.w(
          'Failed to resolve local timezone "$currentTimeZone", falling back to default: $e',
        );
      }

      if (kIsWeb ||
          (defaultTargetPlatform != TargetPlatform.android &&
              defaultTargetPlatform != TargetPlatform.iOS &&
              defaultTargetPlatform != TargetPlatform.windows)) {
        return;
      }

      const initializationSettingsAndroid =
          AndroidInitializationSettings('@mipmap/ic_launcher');
      final initializationSettingsDarwin = DarwinInitializationSettings(
        requestAlertPermission: true,
        requestBadgePermission: true,
        requestSoundPermission: true,
        notificationCategories: [
          DarwinNotificationCategory(
            'reminder_actions',
            actions: <DarwinNotificationAction>[
              DarwinNotificationAction.plain('complete', 'Complete'),
              DarwinNotificationAction.plain('snooze', 'Snooze'),
            ],
          ),
          DarwinNotificationCategory(
            'alarm_actions',
            actions: <DarwinNotificationAction>[
              DarwinNotificationAction.plain(
                'open_alarm',
                'Open Alarm',
                options: <DarwinNotificationActionOption>{
                  DarwinNotificationActionOption.foreground,
                },
              ),
              DarwinNotificationAction.plain('snooze', 'Snooze'),
              DarwinNotificationAction.plain(
                'complete',
                'Stop',
                options: <DarwinNotificationActionOption>{
                  DarwinNotificationActionOption.destructive,
                },
              ),
            ],
          ),
        ],
      );
      const initializationSettingsWindows = WindowsInitializationSettings(
        appName: 'Ketion',
        appUserModelId: 'com.ketion.app',
        guid: '2663b06e-8217-48f1-8318-77f6b7c0d297',
      );
      final initializationSettings = InitializationSettings(
        android: initializationSettingsAndroid,
        iOS: initializationSettingsDarwin,
        windows: initializationSettingsWindows,
      );

      await plugin.initialize(
        settings: initializationSettings,
        onDidReceiveNotificationResponse: _onNotificationResponse,
      );

      await ensureWindowsToastProvisioned();

      isInitialized = true;
      initializationError = null;
      appLogger.i(
        'Notification service initialized successfully. '
        'Platform: ${defaultTargetPlatform.name}, '
        'Timezone: $currentTimeZone',
      );

      final notificationAppLaunchDetails =
          await plugin.getNotificationAppLaunchDetails();
      if (notificationAppLaunchDetails?.didNotificationLaunchApp ?? false) {
        final response = notificationAppLaunchDetails!.notificationResponse;
        if (response != null) {
          _handleInitialResponse(response);
        }
      }
    } catch (error, stackTrace) {
      isInitialized = false;
      initializationError = error.toString();
      appLogger.e('Notification initialization failed: $error');
      debugPrintStack(stackTrace: stackTrace);
      rethrow;
    }
  }

  static void _onNotificationResponse(NotificationResponse response) {
    final parsed = parseNotificationResponse(response);
    if (parsed.reminderId.isEmpty) return;

    if ((parsed.actionId == null || parsed.actionId == 'open_alarm') &&
        parsed.type == 'alarm') {
      unawaited(bringWindowsAppToFront());
      if (rootNavigatorKey.currentContext == null) {
        pendingNavigation = PendingNotificationNavigation(
          reminderId: parsed.reminderId,
          type: parsed.type,
          occurrenceTime: parsed.occurrenceTime,
        );
        return;
      }

      final currentPath =
          appRouter.routerDelegate.currentConfiguration.lastOrNull?.matchedLocation;
      if (currentPath != '/alarm-ringing/${parsed.reminderId}') {
        unawaited(
          appRouter.pushNamed(
            Routes.alarmRingingName,
            pathParameters: {'reminderId': parsed.reminderId},
            extra: {'occurrenceTime': parsed.occurrenceTime},
          ),
        );
      }
      return;
    }

    if (parsed.actionId == null) return;

    final dispatcher = NotificationActionDispatcher.instance;
    if (dispatcher == null) {
      pendingAction = PendingNotificationAction(
        actionId: parsed.actionId,
        reminderId: parsed.reminderId,
        occurrenceTime: parsed.occurrenceTime,
      );
      return;
    }

    unawaited(
      dispatcher.handleAction(
        actionId: parsed.actionId,
        payload: parsed.reminderId,
        occurrenceTime: parsed.occurrenceTime,
      ),
    );
  }

  static void _handleInitialResponse(NotificationResponse response) {
    final parsed = parseNotificationResponse(response);
    if (parsed.reminderId.isEmpty) return;

    if (parsed.actionId != null && parsed.actionId != 'open_alarm') {
      pendingAction = PendingNotificationAction(
        actionId: parsed.actionId,
        reminderId: parsed.reminderId,
        occurrenceTime: parsed.occurrenceTime,
      );
      return;
    }

    pendingNavigation = PendingNotificationNavigation(
      reminderId: parsed.reminderId,
      type: parsed.type,
      occurrenceTime: parsed.occurrenceTime,
    );
  }
}

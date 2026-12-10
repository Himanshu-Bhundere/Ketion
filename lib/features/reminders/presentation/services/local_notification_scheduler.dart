import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:ketion/features/reminders/domain/entities/reminder.dart';
import 'package:ketion/features/reminders/domain/models/reminder_notification_content.dart';
import 'package:ketion/features/reminders/presentation/services/reminder_scheduler.dart';
import 'dart:convert';
import 'package:ketion/features/reminders/domain/models/reminder_kind.dart';
import 'package:ketion/features/reminders/presentation/services/ios_alarmkit_service.dart';
import 'package:ketion/features/reminders/presentation/utils/reminder_display_formatter.dart';
import 'package:timezone/timezone.dart' as tz;
import 'package:ketion/core/bootstrap/notification_bootstrap.dart';

int notificationIdFor(String id) {
  // Stable FNV-1a hash
  int hash = 0x811c9dc5;
  for (int i = 0; i < id.length; i++) {
    hash ^= id.codeUnitAt(i);
    hash = (hash * 0x01000193) & 0xFFFFFFFF;
  }
  return hash & 0x7FFFFFFF;
}

class LocalNotificationScheduler implements ReminderScheduler {
  static const int _iosAlarmRepeatCount = 2;

  static int _iosAlarmPulseId(String id, int index) =>
      notificationIdFor('${id}_ring_$index');

  final FlutterLocalNotificationsPlugin flutterLocalNotificationsPlugin;

  LocalNotificationScheduler(this.flutterLocalNotificationsPlugin);

  static String buildWindowsActionPayload(
    String action,
    ReminderEntity reminder,
  ) {
    return jsonEncode({
      'action': action,
      'id': reminder.id,
      'type': reminder.kind.name,
      'occurrenceTime': reminder.reminderTime.toIso8601String(),
    });
  }

  @override
  Future<void> scheduleReminder(
    ReminderEntity reminder, {
    ReminderNotificationContent? content,
  }) async {
    if (!NotificationBootstrap.isReady) {
      throw StateError(
        NotificationBootstrap.initializationError ??
            'Local notifications are not initialized. Check NotificationBootstrap logs.',
      );
    }

    await NotificationBootstrap.ensureWindowsToastProvisioned();

    final scheduledTime = tz.TZDateTime.from(
      reminder.reminderTime,
      tz.local,
    );

    if (!scheduledTime.isAfter(tz.TZDateTime.now(tz.local))) {
      debugPrint(
        'Skipping reminder ${reminder.id}: '
        'scheduled time is not in the future.',
      );
      return;
    }

    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      final androidPlugin =
          flutterLocalNotificationsPlugin.resolvePlatformSpecificImplementation<
              AndroidFlutterLocalNotificationsPlugin>();
      if (androidPlugin != null) {
        // Request permissions for Android 13+
        await androidPlugin.requestNotificationsPermission();
        await androidPlugin.requestExactAlarmsPermission();

        // Request full-screen intent permission for Android 14+
        try {
          await androidPlugin.requestFullScreenIntentPermission();
        } catch (e) {
          // Method might not be available or fails on older Android versions/plugins.
        }
      }
    } else if (!kIsWeb && defaultTargetPlatform == TargetPlatform.iOS) {
      final iosPlugin =
          flutterLocalNotificationsPlugin.resolvePlatformSpecificImplementation<
              IOSFlutterLocalNotificationsPlugin>();
      if (iosPlugin != null) {
        await iosPlugin.requestPermissions(
          alert: true,
          badge: true,
          sound: true,
        );
      }
    }

    const reminderAndroidDetails = AndroidNotificationDetails(
      'reminders_channel_id',
      'Reminders',
      channelDescription: 'Notifications for your reminders',
      importance: Importance.max,
      priority: Priority.max,
      playSound: true,
      actions: <AndroidNotificationAction>[
        AndroidNotificationAction('complete', 'Complete'),
        AndroidNotificationAction('snooze', 'Snooze'),
      ],
    );

    const alarmAndroidDetails = AndroidNotificationDetails(
      'ketion_alarms_v3',
      'Alarms',
      channelDescription: 'Full-screen alarms',
      importance: Importance.max,
      priority: Priority.max,
      playSound: true,
      sound: RawResourceAndroidNotificationSound('alarm'),
      audioAttributesUsage: AudioAttributesUsage.alarm,
      fullScreenIntent: true,
      category: AndroidNotificationCategory.alarm,
      actions: <AndroidNotificationAction>[
        AndroidNotificationAction('snooze', 'Snooze'),
      ],
    );

    final isAlarm = reminder.kind == ReminderKind.alarm;
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.iOS && isAlarm) {
      await cancelReminder(reminder.id);
      final scheduledWithAlarmKit = await IosAlarmKitService.scheduleAlarm(
        reminder,
        title: content?.title,
      );
      if (scheduledWithAlarmKit) {
        return;
      }
    }

    final iOSDetails = DarwinNotificationDetails(
      categoryIdentifier: isAlarm ? 'alarm_actions' : 'reminder_actions',
      sound: isAlarm ? 'alarm.caf' : null,
      presentAlert: true,
      presentBanner: true,
      presentList: true,
      presentSound: true,
      interruptionLevel: isAlarm
          ? InterruptionLevel.timeSensitive
          : InterruptionLevel.active,
    );

    final windowsDetails = WindowsNotificationDetails(
      scenario: reminder.kind == ReminderKind.alarm
          ? WindowsNotificationScenario.alarm
          : WindowsNotificationScenario.reminder,
      audio: reminder.kind == ReminderKind.alarm
          ? WindowsNotificationAudio.preset(
              sound: WindowsNotificationSound.alarm1,
              shouldLoop: true,
            )
          : WindowsNotificationAudio.preset(
              sound: WindowsNotificationSound.reminder,
            ),
      actions: <WindowsAction>[
        if (reminder.kind != ReminderKind.alarm)
          WindowsAction(
            content: 'Complete',
            arguments: buildWindowsActionPayload('complete', reminder),
          ),
        WindowsAction(
          content: 'Snooze',
          arguments: buildWindowsActionPayload('snooze', reminder),
        ),
      ],
    );

    final notificationDetails = NotificationDetails(
      android: reminder.kind == ReminderKind.alarm
          ? alarmAndroidDetails
          : reminderAndroidDetails,
      iOS: iOSDetails,
      windows: windowsDetails,
    );

    final payload = jsonEncode({
      'id': reminder.id,
      'type': reminder.kind.name,
      'occurrenceTime': reminder.reminderTime.toIso8601String(),
    });

    await flutterLocalNotificationsPlugin.zonedSchedule(
      id: notificationIdFor(reminder.id),
      title: content?.title ??
          (reminder.title.isEmpty ? 'Ketion Reminder' : reminder.title),
      body: content?.body ??
          ReminderDisplayFormatter.formatNotificationBody(
            reminder.reminderTime,
            recurrenceRule: reminder.recurrenceRule,
          ),
      payload: payload,
      scheduledDate: scheduledTime,
      notificationDetails: notificationDetails,
      androidScheduleMode: reminder.kind == ReminderKind.alarm
          ? AndroidScheduleMode.alarmClock
          : AndroidScheduleMode.exactAllowWhileIdle,
    );

    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.iOS && isAlarm) {
      for (int i = 1; i <= _iosAlarmRepeatCount; i++) {
        await flutterLocalNotificationsPlugin.zonedSchedule(
          id: _iosAlarmPulseId(reminder.id, i),
          title: content?.title ??
              (reminder.title.isEmpty ? 'Ketion Alarm' : reminder.title),
          body: content?.body ??
              ReminderDisplayFormatter.formatNotificationBody(
                reminder.reminderTime,
                recurrenceRule: reminder.recurrenceRule,
              ),
          payload: payload,
          scheduledDate: scheduledTime.add(Duration(seconds: 30 * i)),
          notificationDetails: NotificationDetails(iOS: iOSDetails),
          androidScheduleMode: AndroidScheduleMode.alarmClock,
        );
      }
    }
  }

  Future<void> showWindowsDiagnosticNotification() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.windows) {
      throw UnsupportedError(
        'This diagnostic is only for Windows.',
      );
    }

    if (!NotificationBootstrap.isReady) {
      throw StateError(
        NotificationBootstrap.initializationError ??
            'Notifications are not initialized.',
      );
    }

    await NotificationBootstrap.ensureWindowsToastProvisioned();

    await flutterLocalNotificationsPlugin.show(
      id: 900001,
      title: 'Ketion notification test',
      body: 'Windows notification delivery is available.',
      notificationDetails: const NotificationDetails(
        windows: WindowsNotificationDetails(
          scenario: WindowsNotificationScenario.reminder,
        ),
      ),
    );
  }

  Future<void> verifyWindowsScheduling() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.windows) {
      throw UnsupportedError(
        'Windows only.',
      );
    }
    if (!NotificationBootstrap.isReady) {
      throw StateError(
        NotificationBootstrap.initializationError ??
            'Notifications are not initialized.',
      );
    }
    await NotificationBootstrap.ensureWindowsToastProvisioned();
    final testTime = tz.TZDateTime.now(tz.local)
        .add(const Duration(minutes: 2));
    await flutterLocalNotificationsPlugin.zonedSchedule(
      id: 900002,
      title: 'Ketion scheduled notification test',
      body: 'Windows scheduling verification.',
      scheduledDate: testTime,
      notificationDetails: const NotificationDetails(
        windows: WindowsNotificationDetails(
          scenario: WindowsNotificationScenario.reminder,
        ),
      ),
      androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
    );
    final pending = await flutterLocalNotificationsPlugin
        .pendingNotificationRequests();
    final found = pending.any(
      (notification) => notification.id == 900002,
    );
    if (!found) {
      throw StateError(
        'Windows notification was not found in pending requests.',
      );
    }
  }

  @override
  Future<void> cancelReminder(String id) async {
    await IosAlarmKitService.cancelAlarm(id);
    await flutterLocalNotificationsPlugin.cancel(id: notificationIdFor(id));
    for (int i = 1; i <= _iosAlarmRepeatCount; i++) {
      await flutterLocalNotificationsPlugin.cancel(
        id: _iosAlarmPulseId(id, i),
      );
    }
  }

  @override
  Future<void> cancelAllReminders() async {
    await IosAlarmKitService.cancelAllAlarms();
    await flutterLocalNotificationsPlugin.cancelAll();
  }
}

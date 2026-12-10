import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:ketion/features/reminders/domain/entities/reminder.dart';

class PendingAlarmKitAction {
  final String action;
  final String reminderId;
  final DateTime? occurrenceTime;

  const PendingAlarmKitAction({
    required this.action,
    required this.reminderId,
    this.occurrenceTime,
  });
}

class IosAlarmKitService {
  static const MethodChannel _channel =
      MethodChannel('com.ketion.app/alarmkit');

  static bool get _isIos =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;

  static Future<bool> isAvailable() async {
    if (!_isIos) return false;
    try {
      return await _channel.invokeMethod<bool>('isAvailable') ?? false;
    } on MissingPluginException {
      return false;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> scheduleAlarm(
    ReminderEntity reminder, {
    String? title,
  }) async {
    if (!_isIos) return false;
    try {
      final scheduled = await _channel.invokeMethod<bool>('scheduleAlarm', {
        'id': reminder.id,
        'title': (title != null && title.isNotEmpty)
            ? title
            : (reminder.title.isEmpty ? 'Alarm' : reminder.title),
        'timestampMs': reminder.reminderTime.millisecondsSinceEpoch,
        'occurrenceIso': reminder.reminderTime.toIso8601String(),
        'recurrenceRule': reminder.recurrenceRule,
      });
      return scheduled ?? false;
    } on MissingPluginException {
      return false;
    } catch (_) {
      return false;
    }
  }

  static Future<void> cancelAlarm(String id) async {
    if (!_isIos) return;
    try {
      await _channel.invokeMethod<void>('cancelAlarm', {'id': id});
    } on MissingPluginException {
      // Ignored on non-iOS or older runner builds.
    } catch (_) {}
  }

  static Future<void> cancelAllAlarms() async {
    if (!_isIos) return;
    try {
      await _channel.invokeMethod<void>('cancelAllAlarms');
    } on MissingPluginException {
      // Ignored on non-iOS or older runner builds.
    } catch (_) {}
  }

  static Future<List<PendingAlarmKitAction>> consumePendingActions() async {
    if (!_isIos) return const [];
    try {
      final raw = await _channel
          .invokeListMethod<Map<dynamic, dynamic>>('consumePendingActions');
      if (raw == null || raw.isEmpty) return const [];
      return raw
          .map((item) {
            final id = item['id'] as String? ?? '';
            final action = item['action'] as String? ?? '';
            final iso = item['occurrenceTime'] as String?;
            return PendingAlarmKitAction(
              action: action,
              reminderId: id,
              occurrenceTime: iso != null ? DateTime.tryParse(iso) : null,
            );
          })
          .where((a) => a.reminderId.isNotEmpty && a.action.isNotEmpty)
          .toList();
    } on MissingPluginException {
      return const [];
    } catch (_) {
      return const [];
    }
  }
}

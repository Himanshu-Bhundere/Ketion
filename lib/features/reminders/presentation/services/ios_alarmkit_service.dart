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

class AlarmKitSyncState {
  final Set<String> activeIds;
  final Set<String> scheduledIds;

  const AlarmKitSyncState({
    required this.activeIds,
    required this.scheduledIds,
  });
}

class IosAlarmKitService {
  static const MethodChannel _channel =
      MethodChannel('com.ketion.app/alarmkit');

  static bool get _isIos =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;

  static void setPendingActionsHandler(VoidCallback? handler) {
    if (!_isIos) return;
    if (handler == null) {
      _channel.setMethodCallHandler(null);
      return;
    }
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'onPendingActionsAvailable') {
        handler();
      }
    });
  }

  static Future<AlarmKitSyncState?> getSyncState() async {
    if (!_isIos) return null;
    try {
      final raw =
          await _channel.invokeMapMethod<String, dynamic>('getAlarmSyncState');
      if (raw == null) return null;
      final active = ((raw['activeIds'] as List<dynamic>?) ?? const [])
          .whereType<String>()
          .map((e) => e.toLowerCase())
          .toSet();
      final scheduled = ((raw['scheduledIds'] as List<dynamic>?) ?? const [])
          .whereType<String>()
          .map((e) => e.toLowerCase())
          .toSet();
      return AlarmKitSyncState(activeIds: active, scheduledIds: scheduled);
    } on MissingPluginException {
      return null;
    } catch (_) {
      return null;
    }
  }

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
            final id = (item['id'] as String? ?? '').toLowerCase();
            final action = item['action'] as String? ?? '';
            final iso = item['occurrenceTime'] as String?;
            return PendingAlarmKitAction(
              action: action,
              reminderId: id,
              occurrenceTime: (iso != null && iso.isNotEmpty)
                  ? DateTime.tryParse(iso)
                  : null,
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

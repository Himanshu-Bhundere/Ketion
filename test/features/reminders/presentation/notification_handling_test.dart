import 'dart:convert';
import 'package:drift/native.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ketion/core/bootstrap/notification_bootstrap.dart';
import 'package:ketion/core/database/app_database.dart' hide Page;
import 'package:ketion/core/utils/logger.dart';
import 'package:ketion/features/pages/data/repositories/page_repository_impl.dart';
import 'package:ketion/features/pages/domain/entities/page.dart';
import 'package:ketion/features/reminders/data/repositories/reminder_repository_impl.dart';
import 'package:ketion/features/reminders/domain/entities/reminder.dart';
import 'package:ketion/features/reminders/domain/models/reminder_kind.dart';
import 'package:ketion/features/reminders/domain/models/reminder_notification_content.dart';
import 'package:ketion/features/reminders/domain/services/recurrence_calculator.dart';
import 'package:ketion/features/reminders/domain/usecases/delete_reminder_usecase.dart';
import 'package:ketion/features/reminders/domain/usecases/resolve_reminder_usecase.dart';
import 'package:ketion/features/reminders/domain/usecases/update_reminder_usecase.dart';
import 'package:ketion/features/reminders/presentation/services/local_notification_scheduler.dart';
import 'package:ketion/features/reminders/presentation/services/notification_action_dispatcher.dart';
import 'package:ketion/features/reminders/presentation/services/reminder_scheduler.dart';
import 'package:ketion/features/sync/data/repositories/sync_queue_repository_impl.dart';

class _RecordingReminderScheduler implements ReminderScheduler {
  final List<ReminderEntity> scheduled = [];
  final List<String> cancelledIds = [];

  @override
  Future<void> scheduleReminder(
    ReminderEntity reminder, {
    ReminderNotificationContent? content,
  }) async {
    scheduled.add(reminder);
  }

  @override
  Future<void> cancelReminder(String id) async {
    cancelledIds.add(id);
  }

  @override
  Future<void> cancelAllReminders() async {}
}

void main() {
  group('NotificationBootstrap.parseNotificationResponse', () {
    test('treats Windows alarm body tap as null actionId when actionId equals payload',
        () {
      final occurrence = DateTime(2026, 12, 18, 15, 30);
      final rawPayload = jsonEncode({
        'id': 'alarm-1',
        'type': 'alarm',
        'occurrenceTime': occurrence.toIso8601String(),
      });

      final parsed = NotificationBootstrap.parseNotificationResponse(
        NotificationResponse(
          notificationResponseType:
              NotificationResponseType.selectedNotification,
          payload: rawPayload,
          actionId: rawPayload,
        ),
      );

      expect(parsed.reminderId, 'alarm-1');
      expect(parsed.type, 'alarm');
      expect(parsed.actionId, isNull);
      expect(parsed.occurrenceTime, isNotNull);
      expect(parsed.occurrenceTime!.isAtSameMomentAs(occurrence), isTrue);
    });

    test('parses Windows action payload built by LocalNotificationScheduler', () {
      final occurrence = DateTime(2026, 12, 18, 16, 0);
      final reminder = ReminderEntity(
        id: 'rem-42',
        pageId: 'page-1',
        title: 'Standup',
        reminderTime: occurrence,
        kind: ReminderKind.reminder,
        createdAt: occurrence,
        updatedAt: occurrence,
      );

      final completeArgs =
          LocalNotificationScheduler.buildWindowsActionPayload(
        'complete',
        reminder,
      );
      final parsedComplete = NotificationBootstrap.parseNotificationResponse(
        NotificationResponse(
          notificationResponseType:
              NotificationResponseType.selectedNotificationAction,
          payload: completeArgs,
          actionId: completeArgs,
        ),
      );

      expect(parsedComplete.reminderId, 'rem-42');
      expect(parsedComplete.type, 'reminder');
      expect(parsedComplete.actionId, 'complete');
      expect(
        parsedComplete.occurrenceTime!.isAtSameMomentAs(occurrence),
        isTrue,
      );
    });

    test('parses Android/iOS action button tap cleanly', () {
      final occurrence = DateTime.utc(2026, 12, 18, 10, 0);
      final rawPayload = jsonEncode({
        'id': 'alarm-2',
        'type': 'alarm',
        'occurrenceTime': occurrence.toIso8601String(),
      });

      final parsed = NotificationBootstrap.parseNotificationResponse(
        NotificationResponse(
          notificationResponseType:
              NotificationResponseType.selectedNotificationAction,
          payload: rawPayload,
          actionId: 'snooze',
        ),
      );

      expect(parsed.reminderId, 'alarm-2');
      expect(parsed.type, 'alarm');
      expect(parsed.actionId, 'snooze');
    });
  });

  group('NotificationActionDispatcher & ResolveReminderUseCase', () {
    late AppDatabase database;
    late SyncQueueRepositoryImpl syncQueue;
    late ReminderRepositoryImpl reminderRepo;
    late PageRepositoryImpl pageRepo;
    late _RecordingReminderScheduler scheduler;
    late ResolveReminderUseCase resolveUseCase;
    late NotificationActionDispatcher dispatcher;

    setUp(() async {
      database = AppDatabase.forTesting(NativeDatabase.memory());
      syncQueue = SyncQueueRepositoryImpl(database);
      reminderRepo = ReminderRepositoryImpl(database, syncQueue);
      pageRepo = PageRepositoryImpl(database, syncQueue, appLogger);
      scheduler = _RecordingReminderScheduler();
      final recurrenceCalculator = RecurrenceCalculator();
      final deleteUseCase = DeleteReminderUseCase(reminderRepo, scheduler);
      final updateUseCase = UpdateReminderUseCase(
        reminderRepo,
        scheduler,
        pageRepo,
        recurrenceCalculator,
      );
      resolveUseCase = ResolveReminderUseCase(
        repository: reminderRepo,
        scheduler: scheduler,
        recurrenceCalculator: recurrenceCalculator,
        deleteUseCase: deleteUseCase,
        updateUseCase: updateUseCase,
      );
      dispatcher = NotificationActionDispatcher();

      final now = DateTime.now().toUtc();
      await pageRepo.createPage(
        Page(
          id: 'page-1',
          title: 'Test Page',
          createdAt: now,
          updatedAt: now,
        ),
      );
    });

    tearDown(() async {
      await database.close();
    });

    test('replays queued pending action including occurrenceTime on connect',
        () async {
      final localTime = DateTime(2026, 12, 18, 17, 0);
      final reminder = ReminderEntity(
        id: 'rem-queued',
        pageId: 'page-1',
        title: 'Queued Reminder',
        reminderTime: localTime,
        createdAt: localTime.toUtc(),
        updatedAt: localTime.toUtc(),
      );
      await reminderRepo.addReminder(reminder);

      await dispatcher.handleAction(
        actionId: 'complete',
        payload: 'rem-queued',
        occurrenceTime: localTime.toUtc(),
      );

      dispatcher.connect(
        resolveUseCase: resolveUseCase,
        repository: reminderRepo,
        scheduler: scheduler,
      );

      await Future<void>.delayed(const Duration(milliseconds: 50));
      final updated = await reminderRepo.getReminder('rem-queued');
      expect(updated?.completed, isTrue);
      expect(scheduler.cancelledIds, contains('rem-queued'));
    });

    test('snooze and resolve accept snoozeUntil occurrenceTime', () async {
      final originalTime = DateTime(2026, 12, 18, 17, 0);
      final snoozeTime = DateTime(2026, 12, 18, 17, 10);
      final alarm = ReminderEntity(
        id: 'alarm-snoozed',
        pageId: 'page-1',
        title: 'Snoozed Alarm',
        reminderTime: originalTime,
        snoozeUntil: snoozeTime,
        kind: ReminderKind.alarm,
        createdAt: originalTime.toUtc(),
        updatedAt: originalTime.toUtc(),
      );
      await reminderRepo.addReminder(alarm);

      dispatcher.connect(
        resolveUseCase: resolveUseCase,
        repository: reminderRepo,
        scheduler: scheduler,
      );

      await dispatcher.handleAction(
        actionId: 'snooze',
        payload: 'alarm-snoozed',
        occurrenceTime: snoozeTime.toUtc(),
      );
      expect(scheduler.scheduled.length, 1);

      final snoozedAgain = await reminderRepo.getReminder('alarm-snoozed');
      expect(snoozedAgain?.snoozeUntil, isNotNull);

      await resolveUseCase.execute(
        reminderId: 'alarm-snoozed',
        action: ReminderResolutionAction.dismiss,
        occurrenceTime: snoozedAgain!.snoozeUntil!.toUtc(),
      );

      final resolved = await reminderRepo.getReminder('alarm-snoozed');
      expect(resolved?.completed, isTrue);
    });
  });
}

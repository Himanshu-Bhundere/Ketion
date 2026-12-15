import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ketion/core/errors/failures.dart';
import 'package:ketion/core/utils/result.dart';
import 'package:ketion/features/auth/domain/services/auth_service.dart';
import 'package:ketion/features/auth/presentation/providers/auth_providers.dart';
import 'package:ketion/features/media/domain/services/attachment_sync_service.dart';
import 'package:ketion/features/settings/domain/models/app_settings_model.dart';
import 'package:ketion/features/settings/presentation/widgets/sync_settings_section.dart';
import 'package:ketion/features/sync/domain/entities/sync_state_entity.dart';
import 'package:ketion/features/sync/domain/providers/sync_provider.dart';
import 'package:ketion/features/sync/domain/repositories/sync_engine_repository.dart';
import 'package:ketion/features/sync/domain/repositories/sync_state_repository.dart';
import 'package:ketion/features/sync/domain/usecases/sync_now_usecase.dart';
import 'package:ketion/features/sync/presentation/providers/sync_providers.dart';
import 'package:ketion/features/sync/presentation/widgets/sync_guard_dialog.dart';

class _FakeAuthService implements AuthService {
  @override
  Future<bool> isSignedIn() async => true;

  @override
  Future<String?> getAccountEmail() async => 'user@example.com';

  @override
  Future<Result<String>> getAccessToken(
    List<String> scopes, {
    bool forceRefresh = false,
  }) async =>
      const Success('token');

  @override
  Future<Result<String>> signIn(List<String> scopes) async =>
      const Success('token');

  @override
  Future<Result<void>> signOut() async => const Success(null);
}

class _FakeSyncProvider implements SyncProvider {
  @override
  String get providerId => 'fake_provider';

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeSyncStateRepository implements SyncStateRepository {
  @override
  Future<Result<SyncStateEntity?>> getSyncState(
    String deviceId,
    String provider,
  ) async =>
      const Success(null);

  @override
  Future<Result<void>> saveSyncState(SyncStateEntity state) async =>
      const Success(null);
}

class _FakeSyncEngineRepository implements SyncEngineRepository {
  @override
  Future<Result<void>> syncNow() async => const Success(null);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeAttachmentSyncService implements AttachmentSyncService {
  final Future<void> Function()? onSync;

  _FakeAttachmentSyncService({this.onSync});

  @override
  Future<void> syncPendingAttachments() async {
    await onSync?.call();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeSyncScheduler extends Fake implements SyncScheduler {
  final SyncMutex mutex;
  int cancelCalls = 0;

  _FakeSyncScheduler(this.mutex);

  @override
  bool get isSyncing => mutex.isSyncing;

  @override
  void cancelActiveSync() {
    cancelCalls++;
    mutex.requestCancel();
    mutex.release();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  FlutterSecureStorage.setMockInitialValues({'ketion_device_id': 'device-1'});

  group('SyncMutex', () {
    test('broadcasts active state and manages cancel flag', () async {
      final mutex = SyncMutex();
      addTearDown(mutex.dispose);

      final events = <bool>[];
      final sub = mutex.isSyncingStream.listen(events.add);
      addTearDown(sub.cancel);

      expect(mutex.isSyncing, isFalse);
      expect(mutex.isCancelRequested, isFalse);

      expect(mutex.tryAcquire(), isTrue);
      expect(mutex.isSyncing, isTrue);
      expect(mutex.tryAcquire(), isFalse);

      mutex.requestCancel();
      expect(mutex.isCancelRequested, isTrue);

      mutex.clearCancel();
      expect(mutex.isCancelRequested, isFalse);

      mutex.requestCancel();
      mutex.release();
      expect(mutex.isSyncing, isFalse);
      expect(mutex.isCancelRequested, isFalse);

      await Future<void>.delayed(Duration.zero);
      expect(events, equals([true, false]));
    });
  });

  group('SyncNowUseCase cancellation', () {
    test('returns cancelled SyncFailure before syncing attachments', () async {
      var cancelled = true;
      var attachmentsCalled = false;

      final useCase = SyncNowUseCase(
        _FakeSyncEngineRepository(),
        _FakeAttachmentSyncService(
          onSync: () async {
            attachmentsCalled = true;
          },
        ),
        isCancelRequested: () => cancelled,
      );

      final result = await useCase();
      expect(attachmentsCalled, isFalse);
      expect(result, isA<Error<void>>());
      final failure = (result as Error<void>).failure;
      expect(failure, isA<SyncFailure>());
      expect((failure as SyncFailure).isCancelled, isTrue);

      cancelled = false;
      final okResult = await useCase();
      expect(attachmentsCalled, isTrue);
      expect(okResult, isA<Success<void>>());
    });

    test('returns cancelled SyncFailure after attachment sync', () async {
      var cancelled = false;
      final useCase = SyncNowUseCase(
        _FakeSyncEngineRepository(),
        _FakeAttachmentSyncService(
          onSync: () async {
            cancelled = true;
          },
        ),
        isCancelRequested: () => cancelled,
      );

      final result = await useCase();
      expect(result, isA<Error<void>>());
      final failure = (result as Error<void>).failure;
      expect(failure, isA<SyncFailure>());
      expect((failure as SyncFailure).isCancelled, isTrue);
    });
  });

  group('SyncSettingsSection active sync UI', () {
    testWidgets(
      'disables Sign Out, Sync Now, and Full Resync and hides red error while sync mutex is held',
      (tester) async {
        final mutex = SyncMutex();
        addTearDown(mutex.dispose);
        mutex.tryAcquire();
        final scheduler = _FakeSyncScheduler(mutex);

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              syncMutexProvider.overrideWithValue(mutex),
              syncSchedulerProvider.overrideWithValue(scheduler),
              authServiceProvider.overrideWithValue(_FakeAuthService()),
              syncProviderInterfaceProvider
                  .overrideWithValue(_FakeSyncProvider()),
              syncStateRepositoryProvider
                  .overrideWithValue(_FakeSyncStateRepository()),
              pendingSyncCountProvider
                  .overrideWith((ref) => Stream.value(0)),
            ],
            child: const MaterialApp(
              home: Scaffold(
                body: SingleChildScrollView(
                  child: SyncSettingsSection(
                    settings: AppSettingsModel(),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        await tester.pump(const Duration(milliseconds: 200));

        final signOutButton = tester.widget<TextButton>(
          find.widgetWithText(TextButton, 'Sign Out'),
        );
        expect(signOutButton.onPressed, isNull);

        final syncNowTile = tester.widget<ListTile>(
          find.widgetWithText(ListTile, 'Sync Now'),
        );
        expect(syncNowTile.enabled, isFalse);
        expect(syncNowTile.onTap, isNull);

        final fullResyncTile = tester.widget<ListTile>(
          find.widgetWithText(ListTile, 'Full Resync'),
        );
        expect(fullResyncTile.enabled, isFalse);
        expect(fullResyncTile.onTap, isNull);

        expect(find.widgetWithText(TextButton, 'Stop'), findsOneWidget);
        expect(find.byIcon(Icons.error_outline), findsNothing);
        expect(find.textContaining('already in progress'), findsNothing);

        await tester.tap(find.widgetWithText(TextButton, 'Stop'));
        await tester.pumpAndSettle();
        expect(scheduler.cancelCalls, equals(1));
      },
    );
  });

  group('SyncGuardDialog', () {
    testWidgets('returns false when user cancels deletion during sync', (
      tester,
    ) async {
      final mutex = SyncMutex();
      addTearDown(mutex.dispose);
      mutex.tryAcquire();
      final scheduler = _FakeSyncScheduler(mutex);
      bool? dialogResult;

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            syncMutexProvider.overrideWithValue(mutex),
            syncSchedulerProvider.overrideWithValue(scheduler),
            authServiceProvider.overrideWithValue(_FakeAuthService()),
            syncProviderInterfaceProvider
                .overrideWithValue(_FakeSyncProvider()),
            syncStateRepositoryProvider
                .overrideWithValue(_FakeSyncStateRepository()),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: Consumer(
                builder: (context, ref, _) => ElevatedButton(
                  onPressed: () async {
                    dialogResult = await SyncGuardDialog.ensureNotSyncing(
                      context,
                      ref,
                      actionDescription: 'delete this image',
                    );
                  },
                  child: const Text('Delete'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      await tester.tap(find.text('Delete'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Sync in progress'), findsOneWidget);

      await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
      await tester.pumpAndSettle();
      expect(dialogResult, isFalse);
      expect(scheduler.cancelCalls, equals(0));
    });

    testWidgets('stops sync and returns true when user taps Stop Sync', (
      tester,
    ) async {
      final mutex = SyncMutex();
      addTearDown(mutex.dispose);
      mutex.tryAcquire();
      final scheduler = _FakeSyncScheduler(mutex);
      bool? dialogResult;

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            syncMutexProvider.overrideWithValue(mutex),
            syncSchedulerProvider.overrideWithValue(scheduler),
            authServiceProvider.overrideWithValue(_FakeAuthService()),
            syncProviderInterfaceProvider
                .overrideWithValue(_FakeSyncProvider()),
            syncStateRepositoryProvider
                .overrideWithValue(_FakeSyncStateRepository()),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: Consumer(
                builder: (context, ref, _) => ElevatedButton(
                  onPressed: () async {
                    dialogResult = await SyncGuardDialog.ensureNotSyncing(
                      context,
                      ref,
                      actionDescription: 'delete this video',
                    );
                  },
                  child: const Text('Delete'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      await tester.tap(find.text('Delete'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      await tester.tap(find.widgetWithText(FilledButton, 'Stop Sync'));
      await tester.pumpAndSettle();
      expect(scheduler.cancelCalls, equals(1));
      expect(dialogResult, isTrue);
    });
  });
}

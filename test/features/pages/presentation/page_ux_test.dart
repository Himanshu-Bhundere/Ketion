import 'package:flutter/material.dart' hide Page;
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:drift/native.dart';
import 'package:go_router/go_router.dart';

import 'package:ketion/core/database/app_database.dart' hide Page;
import 'package:ketion/core/router/routes.dart';
import 'package:ketion/features/pages/data/repositories/page_repository_impl.dart';
import 'package:ketion/features/pages/domain/entities/page.dart';
import 'package:ketion/features/sync/data/repositories/sync_queue_repository_impl.dart';
import 'package:ketion/features/sync/presentation/providers/sync_providers.dart';
import 'package:ketion/features/pages/presentation/pages/notes_page.dart';
import 'package:ketion/features/pages/presentation/providers/page_providers.dart';
import 'package:ketion/features/publish/presentation/providers/publish_providers.dart';
import 'package:ketion/core/utils/logger.dart';

class _RecordingPublishController extends PublishController {
  final List<String> unpublishedPageIds = [];
  bool shouldFail;

  _RecordingPublishController(super.ref, {this.shouldFail = false});

  @override
  Future<void> unpublish(String pageId) async {
    unpublishedPageIds.add(pageId);
    if (shouldFail) {
      throw StateError('offline');
    }
  }
}

void main() {
  late AppDatabase database;
  late PageRepositoryImpl pageRepo;
  late SyncQueueRepositoryImpl syncQueue;

  setUp(() {
    database = AppDatabase.forTesting(NativeDatabase.memory());
    syncQueue = SyncQueueRepositoryImpl(database);
    final logger = AppLogger();
    pageRepo = PageRepositoryImpl(database, syncQueue, logger);
  });

  tearDown(() {
    database.close();
  });

  Future<void> pumpNotesPage(WidgetTester tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(database),
          syncQueueRepositoryProvider.overrideWithValue(syncQueue),
          pageRepositoryProvider.overrideWithValue(pageRepo),
        ],
        child: const MaterialApp(
          home: NotesPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  group('Page UX Stabilization', () {
    testWidgets('Empty page behavior', (tester) async {
      await pumpNotesPage(tester);

      expect(find.text('No notes yet'), findsOneWidget);
      expect(find.text('New Note'), findsOneWidget);
    });

    testWidgets(
      'Desktop width tap opens editor route instead of only setting state',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final now = DateTime.now().toUtc();
        await pageRepo.createPage(
          Page(
            id: 'win-note-1',
            title: 'Windows Click Note',
            createdAt: now,
            updatedAt: now,
          ),
        );

        final router = GoRouter(
          initialLocation: Routes.notes,
          routes: [
            GoRoute(
              path: Routes.notes,
              builder: (context, state) => const NotesPage(),
            ),
            GoRoute(
              name: Routes.editorName,
              path: Routes.editor,
              builder: (context, state) => Scaffold(
                body: Text('Editor: ${state.pathParameters['pageId']}'),
              ),
            ),
          ],
        );

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              appDatabaseProvider.overrideWithValue(database),
              syncQueueRepositoryProvider.overrideWithValue(syncQueue),
              pageRepositoryProvider.overrideWithValue(pageRepo),
            ],
            child: MaterialApp.router(
              routerConfig: router,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Windows Click Note'), findsOneWidget);
        await tester.tap(find.text('Windows Click Note'));
        await tester.pumpAndSettle();

        expect(find.text('Editor: win-note-1'), findsOneWidget);
      },
    );

    testWidgets(
      'Multi-select deletes selected notes and leaves unselected notes intact',
      (tester) async {
        final now = DateTime.now().toUtc();
        for (var i = 1; i <= 3; i++) {
          await pageRepo.createPage(
            Page(
              id: 'ms-$i',
              title: 'Note $i',
              createdAt: now.add(Duration(minutes: i)),
              updatedAt: now.add(Duration(minutes: i)),
            ),
          );
        }

        await pumpNotesPage(tester);
        expect(find.text('Note 1'), findsOneWidget);
        expect(find.text('Note 2'), findsOneWidget);
        expect(find.text('Note 3'), findsOneWidget);

        await tester.tap(find.byTooltip('Select notes'));
        await tester.pumpAndSettle();
        expect(find.text('0 selected'), findsOneWidget);

        await tester.tap(find.text('Note 1'));
        await tester.tap(find.text('Note 3'));
        await tester.pumpAndSettle();
        expect(find.text('2 selected'), findsOneWidget);
        expect(find.text('Delete (2)'), findsOneWidget);

        await tester.tap(find.text('Delete (2)'));
        await tester.pumpAndSettle();
        expect(find.text('Delete 2 notes?'), findsOneWidget);

        await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
        await tester.pumpAndSettle();

        expect(find.text('Note 1'), findsNothing);
        expect(find.text('Note 2'), findsOneWidget);
        expect(find.text('Note 3'), findsNothing);
        expect(find.text('All Notes'), findsOneWidget);
      },
    );

    testWidgets(
      'Long-press selects note, Select all toggles, and deleting all empties list',
      (tester) async {
        final now = DateTime.now().toUtc();
        for (var i = 1; i <= 2; i++) {
          await pageRepo.createPage(
            Page(
              id: 'all-$i',
              title: 'Bulk $i',
              createdAt: now.add(Duration(minutes: i)),
              updatedAt: now.add(Duration(minutes: i)),
            ),
          );
        }

        await pumpNotesPage(tester);

        await tester.longPress(find.text('Bulk 1'));
        await tester.pumpAndSettle();
        expect(find.text('1 selected'), findsOneWidget);

        await tester.tap(find.text('Select all'));
        await tester.pumpAndSettle();
        expect(find.text('2 selected'), findsOneWidget);
        expect(find.text('Deselect all'), findsOneWidget);

        await tester.tap(find.text('Deselect all'));
        await tester.pumpAndSettle();
        expect(find.text('0 selected'), findsOneWidget);

        await tester.tap(find.text('Select all'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Delete (2)'));
        await tester.pumpAndSettle();
        expect(find.text('Delete all 2 notes?'), findsOneWidget);

        await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
        await tester.pumpAndSettle();

        expect(find.text('No notes yet'), findsOneWidget);
      },
    );

    testWidgets(
      'Grid view supports multi-select deletion',
      (tester) async {
        final now = DateTime.now().toUtc();
        for (var i = 1; i <= 2; i++) {
          await pageRepo.createPage(
            Page(
              id: 'grid-$i',
              title: 'Grid Note $i',
              createdAt: now.add(Duration(minutes: i)),
              updatedAt: now.add(Duration(minutes: i)),
            ),
          );
        }

        await pumpNotesPage(tester);
        await tester.tap(find.byIcon(Icons.grid_view));
        await tester.pumpAndSettle();

        await tester.tap(find.byTooltip('Select notes'));
        await tester.pumpAndSettle();
        expect(find.byType(Checkbox), findsNWidgets(2));

        await tester.tap(find.text('Grid Note 1'));
        await tester.pumpAndSettle();
        expect(find.text('1 selected'), findsOneWidget);

        await tester.tap(find.text('Delete (1)'));
        await tester.pumpAndSettle();
        expect(find.text('Delete 1 note?'), findsOneWidget);

        await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
        await tester.pumpAndSettle();

        expect(find.text('Grid Note 1'), findsNothing);
        expect(find.text('Grid Note 2'), findsOneWidget);
      },
    );

    testWidgets(
      'Multi-select delete unpublishes published notes and warns if unpublish fails',
      (tester) async {
        final now = DateTime.now().toUtc();
        await pageRepo.createPage(
          Page(
            id: 'pub-1',
            title: 'Published Note',
            createdAt: now,
            updatedAt: now,
            publishedSlug: 's' * 43,
            publishedUrl: 'https://example.com/p/${'s' * 43}',
            publishedAt: now,
          ),
        );

        late _RecordingPublishController recordingController;
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              appDatabaseProvider.overrideWithValue(database),
              syncQueueRepositoryProvider.overrideWithValue(syncQueue),
              pageRepositoryProvider.overrideWithValue(pageRepo),
              publishControllerProvider.overrideWith((ref) {
                recordingController =
                    _RecordingPublishController(ref, shouldFail: true);
                return recordingController;
              }),
            ],
            child: const MaterialApp(
              home: NotesPage(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byTooltip('Select notes'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Published Note'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Delete (1)'));
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
        await tester.pumpAndSettle();

        expect(recordingController.unpublishedPageIds, equals(['pub-1']));
        expect(find.text('No notes yet'), findsOneWidget);
        expect(
          find.textContaining('could not remove 1 published web link'),
          findsOneWidget,
        );
      },
    );
  });
}

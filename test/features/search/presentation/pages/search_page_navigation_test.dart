import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:ketion/core/database/app_database.dart';
import 'package:ketion/core/presentation/widgets/app_shell.dart';
import 'package:ketion/core/router/routes.dart';
import 'package:ketion/features/editor/presentation/pages/editor_page.dart';
import 'package:ketion/features/home/presentation/pages/home_page.dart';
import 'package:ketion/features/pages/presentation/providers/page_providers.dart';
import 'package:ketion/features/reminders/presentation/providers/reminder_providers.dart';
import 'package:ketion/features/search/presentation/pages/search_page.dart';

void main() {
  late AppDatabase database;

  setUp(() {
    database = AppDatabase.forTesting(NativeDatabase.memory());
  });

  tearDown(() async {
    await database.close();
  });

  GoRouter buildTestRouter() {
    final rootKey = GlobalKey<NavigatorState>();
    return GoRouter(
      navigatorKey: rootKey,
      initialLocation: Routes.home,
      routes: [
        StatefulShellRoute.indexedStack(
          builder: (context, state, navigationShell) {
            return AppShell(navigationShell: navigationShell);
          },
          branches: [
            StatefulShellBranch(
              routes: [
                GoRoute(
                  path: Routes.home,
                  builder: (context, state) => const HomePage(),
                ),
              ],
            ),
            StatefulShellBranch(
              routes: [
                GoRoute(
                  path: Routes.search,
                  builder: (context, state) => const SearchPage(),
                ),
              ],
            ),
            StatefulShellBranch(
              routes: [
                GoRoute(
                  path: Routes.notes,
                  builder: (context, state) => const Scaffold(
                    body: Center(child: Text('Notes Stub')),
                  ),
                ),
              ],
            ),
            StatefulShellBranch(
              routes: [
                GoRoute(
                  path: Routes.reminders,
                  builder: (context, state) => const Scaffold(
                    body: Center(child: Text('Reminders Stub')),
                  ),
                ),
              ],
            ),
            StatefulShellBranch(
              routes: [
                GoRoute(
                  path: Routes.settings,
                  builder: (context, state) => const Scaffold(
                    body: Center(child: Text('Settings Stub')),
                  ),
                ),
              ],
            ),
          ],
        ),
        GoRoute(
          name: Routes.editorName,
          parentNavigatorKey: rootKey,
          path: Routes.editor,
          builder: (context, state) => Scaffold(
            appBar: AppBar(title: const Text('Editor Stub')),
            body: Text('Editor: ${state.pathParameters['pageId']}'),
          ),
        ),
        GoRoute(
          name: Routes.trashName,
          parentNavigatorKey: rootKey,
          path: Routes.trash,
          builder: (context, state) => Scaffold(
            appBar: AppBar(title: const Text('Trash Stub')),
            body: const Text('Trash Page'),
          ),
        ),
      ],
    );
  }

  Future<void> pumpShellApp(
    WidgetTester tester, {
    required Size size,
    required GoRouter router,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(database),
          todayRemindersProvider.overrideWith((ref) => Stream.value(const [])),
          recentPagesProvider.overrideWith((ref) async => const []),
        ],
        child: MaterialApp.router(
          routerConfig: router,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets(
      'Desktop sidebar navigation clears Search text area when leaving Search',
      (tester) async {
    final router = buildTestRouter();
    addTearDown(router.dispose);

    await pumpShellApp(
      tester,
      size: const Size(1280, 800),
      router: router,
    );

    await tester.tap(find.text('Search'));
    await tester.pumpAndSettle();

    final searchFieldFinder = find.byType(TextField);
    await tester.enterText(searchFieldFinder, 'quarterly');
    await tester.pump(const Duration(milliseconds: 650));
    await tester.pumpAndSettle();

    expect(
      tester.widget<TextField>(searchFieldFinder).controller?.text,
      'quarterly',
    );

    // Navigate from Search to Notes via Desktop sidebar.
    await tester.tap(find.text('Notes'));
    await tester.pumpAndSettle();
    expect(find.text('Notes Stub'), findsOneWidget);

    // Navigate back to Search: text area must be cleared.
    await tester.tap(find.text('Search'));
    await tester.pumpAndSettle();

    expect(
      tester.widget<TextField>(searchFieldFinder).controller?.text,
      isEmpty,
    );
  });

  testWidgets(
      'Mobile bottom navigation clears Search text area when leaving Search',
      (tester) async {
    final router = buildTestRouter();
    addTearDown(router.dispose);

    await pumpShellApp(
      tester,
      size: const Size(400, 800),
      router: router,
    );

    await tester.tap(find.text('Search'));
    await tester.pumpAndSettle();

    final searchFieldFinder = find.byType(TextField);
    await tester.enterText(searchFieldFinder, 'mobile query');
    await tester.pump(const Duration(milliseconds: 650));
    await tester.pumpAndSettle();

    expect(
      tester.widget<TextField>(searchFieldFinder).controller?.text,
      'mobile query',
    );

    await tester.tap(find.text('Home'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Search'));
    await tester.pumpAndSettle();

    expect(
      tester.widget<TextField>(searchFieldFinder).controller?.text,
      isEmpty,
    );
  });

  testWidgets('Navigating from Search to Trash clears Search text area',
      (tester) async {
    final router = buildTestRouter();
    addTearDown(router.dispose);

    await pumpShellApp(
      tester,
      size: const Size(1280, 800),
      router: router,
    );

    await tester.tap(find.text('Search'));
    await tester.pumpAndSettle();

    final searchFieldFinder = find.byType(TextField);
    await tester.enterText(searchFieldFinder, 'trash check');
    await tester.pump(const Duration(milliseconds: 650));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Trash'));
    await tester.pumpAndSettle();
    expect(find.text('Trash Page'), findsOneWidget);

    router.pop();
    await tester.pumpAndSettle();

    expect(
      tester.widget<TextField>(searchFieldFinder).controller?.text,
      isEmpty,
    );
  });

  testWidgets(
      'Navigating from Search result to Editor clears Search text area',
      (tester) async {
    final now = DateTime.now().toUtc();
    await database.into(database.pages).insert(
          PagesCompanion.insert(
            id: 'note-1',
            title: const drift.Value('Quarterly Review'),
            createdAt: now,
            updatedAt: now,
          ),
        );

    final router = buildTestRouter();
    addTearDown(router.dispose);

    await pumpShellApp(
      tester,
      size: const Size(1280, 800),
      router: router,
    );

    await tester.tap(find.text('Search'));
    await tester.pumpAndSettle();

    final searchFieldFinder = find.byType(TextField);
    await tester.enterText(searchFieldFinder, 'Quarterly');
    await tester.pump(const Duration(milliseconds: 650));
    await tester.pumpAndSettle();

    final searchResultFinder = find.descendant(
      of: find.byType(SearchPage),
      matching: find.text('Quarterly Review'),
    );
    expect(searchResultFinder, findsOneWidget);
    await tester.tap(searchResultFinder);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.byType(EditorPage), findsOneWidget);
    expect(find.byTooltip('Close tab'), findsOneWidget);

    await tester.tap(find.text('Search'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(
      tester.widget<TextField>(searchFieldFinder).controller?.text,
      isEmpty,
    );
  });

  testWidgets('Mobile Search result pushes full-page Editor and clears text',
      (tester) async {
    final now = DateTime.now();
    await database.into(database.pages).insert(
          PagesCompanion.insert(
            id: 'note-mobile-1',
            title: const drift.Value('Mobile Review'),
            createdAt: now,
            updatedAt: now,
          ),
        );

    final router = buildTestRouter();
    addTearDown(router.dispose);

    await pumpShellApp(
      tester,
      size: const Size(430, 900),
      router: router,
    );

    await tester.tap(find.text('Search'));
    await tester.pumpAndSettle();

    final searchFieldFinder = find.byType(TextField);
    await tester.enterText(searchFieldFinder, 'Mobile');
    await tester.pump(const Duration(milliseconds: 650));
    await tester.pumpAndSettle();

    expect(find.text('Mobile Review'), findsOneWidget);
    await tester.tap(find.text('Mobile Review'));
    await tester.pumpAndSettle();

    expect(find.text('Editor: note-mobile-1'), findsOneWidget);

    router.pop();
    await tester.pumpAndSettle();

    expect(
      tester.widget<TextField>(searchFieldFinder).controller?.text,
      isEmpty,
    );
  });

  testWidgets('Opening Tag dropdown on Search does not clear text area',
      (tester) async {
    await database.into(database.tags).insert(
          TagsCompanion.insert(
            id: 'tag-1',
            name: 'work',
          ),
        );

    final router = buildTestRouter();
    addTearDown(router.dispose);

    await pumpShellApp(
      tester,
      size: const Size(1280, 800),
      router: router,
    );

    await tester.tap(find.text('Search'));
    await tester.pumpAndSettle();

    final searchFieldFinder = find.byType(TextField);
    await tester.enterText(searchFieldFinder, 'meeting');
    await tester.pump(const Duration(milliseconds: 650));
    await tester.pumpAndSettle();

    await tester.tap(find.text('All Tags'));
    await tester.pumpAndSettle();

    expect(find.text('#work'), findsWidgets);
    await tester.tap(find.text('#work').last);
    await tester.pump(const Duration(milliseconds: 650));
    await tester.pumpAndSettle();

    expect(
      tester.widget<TextField>(searchFieldFinder).controller?.text,
      'meeting',
    );
  });
}

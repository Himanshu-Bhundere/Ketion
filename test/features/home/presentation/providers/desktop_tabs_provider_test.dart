import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ketion/core/presentation/widgets/desktop_workspace.dart';
import 'package:ketion/core/router/app_router.dart';
import 'package:ketion/features/collections/domain/entities/collection.dart';
import 'package:ketion/features/collections/presentation/providers/collection_providers.dart';
import 'package:ketion/features/home/presentation/providers/desktop_tabs_provider.dart';
import 'package:ketion/features/pages/domain/entities/page.dart' as entity;
import 'package:ketion/features/pages/presentation/widgets/page_tree_section.dart';
import 'package:ketion/features/reminders/presentation/providers/reminder_providers.dart';

void main() {
  group('DesktopEditorTabsNotifier', () {
    test('opens, deduplicates, replaces, switches to shell, and closes tabs', () {
      final notifier = DesktopEditorTabsNotifier();

      notifier.openTab('page-a');
      expect(notifier.state.tabs.map((t) => t.pageId).toList(), ['page-a']);
      expect(notifier.state.activeTabId, 'page-a');

      notifier.openTab('page-b');
      expect(
        notifier.state.tabs.map((t) => t.pageId).toList(),
        ['page-a', 'page-b'],
      );
      expect(notifier.state.activeTabId, 'page-b');

      notifier.openTab('page-a');
      expect(
        notifier.state.tabs.map((t) => t.pageId).toList(),
        ['page-a', 'page-b'],
      );
      expect(notifier.state.activeTabId, 'page-a');

      notifier.openTab('page-c', replaceTabPageId: 'page-a');
      expect(
        notifier.state.tabs.map((t) => t.pageId).toList(),
        ['page-c', 'page-b'],
      );
      expect(notifier.state.activeTabId, 'page-c');

      notifier.showShellBranch();
      expect(notifier.state.activeTabId, isNull);
      expect(notifier.state.tabs.length, 2);

      notifier.activateTab('page-b');
      notifier.closeTab('page-b');
      expect(notifier.state.tabs.map((t) => t.pageId).toList(), ['page-c']);
      expect(notifier.state.activeTabId, 'page-c');

      notifier.closeTab('page-c');
      expect(notifier.state.tabs, isEmpty);
      expect(notifier.state.activeTabId, isNull);
    });

    test('reorders tabs forward and backward while preserving activeTabId', () {
      final notifier = DesktopEditorTabsNotifier();
      notifier.openTab('a');
      notifier.openTab('b');
      notifier.openTab('c');
      expect(notifier.state.activeTabId, 'c');

      // Move 'a' (index 0) past 'b' and 'c' (ReorderableListView newIndex = 3).
      notifier.reorderTab(0, 3);
      expect(notifier.state.tabs.map((t) => t.pageId).toList(), ['b', 'c', 'a']);
      expect(notifier.state.activeTabId, 'c');

      // Move 'a' (index 2) to front (index 0).
      notifier.reorderTab(2, 0);
      expect(notifier.state.tabs.map((t) => t.pageId).toList(), ['a', 'b', 'c']);
      expect(notifier.state.activeTabId, 'c');
    });
  });

  group('DesktopWorkspace sidebar toggle and tab bar', () {
    testWidgets('toggles list tree under Home inside the desktop sidebar',
        (tester) async {
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final now = DateTime(2026, 12, 15, 10, 0);
      final collections = [
        Collection(
          id: 'c-1',
          name: 'Project Hub',
          createdAt: now,
          updatedAt: now,
        ),
      ];
      final listMap = <String, List<entity.Page>>{
        'c-1': [
          entity.Page(
            id: 'p-1',
            title: 'Roadmap',
            createdAt: now,
            updatedAt: now,
          ),
        ],
      };

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            collectionsFutureProvider.overrideWith((ref) async => collections),
            listPagesMapProvider.overrideWith((ref) async => listMap),
            todayRemindersProvider.overrideWith((ref) => Stream.value(const [])),
          ],
          child: MaterialApp.router(
            routerConfig: appRouter,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final treeProjectHub = find.descendant(
        of: find.byType(PageTreeSection),
        matching: find.text('Project Hub'),
      );
      expect(find.byType(DesktopWorkspace), findsOneWidget);
      expect(treeProjectHub, findsAtLeastNWidgets(2));
      expect(find.text('Recently Viewed'), findsNothing);

      // Collapse the Home toggle in the sidebar -> Homepage Pages stays open.
      await tester.tap(find.byTooltip('Collapse pages'));
      await tester.pumpAndSettle();

      expect(find.byTooltip('Expand pages'), findsOneWidget);
      expect(treeProjectHub, findsOneWidget);

      // Re-expand to bring the sidebar list back too.
      await tester.tap(find.byTooltip('Expand pages'));
      await tester.pumpAndSettle();
      expect(treeProjectHub, findsAtLeastNWidgets(2));
    });
  });
}

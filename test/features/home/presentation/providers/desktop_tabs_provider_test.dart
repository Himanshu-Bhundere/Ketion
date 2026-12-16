import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ketion/core/presentation/widgets/desktop_workspace.dart';
import 'package:ketion/core/router/app_router.dart';
import 'package:ketion/features/home/presentation/providers/desktop_tabs_provider.dart';
import 'package:ketion/features/pages/domain/entities/page.dart' as entity;
import 'package:ketion/features/pages/presentation/providers/page_providers.dart';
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

      // Reopening an existing tab activates it instead of duplicating.
      notifier.openTab('page-a');
      expect(
        notifier.state.tabs.map((t) => t.pageId).toList(),
        ['page-a', 'page-b'],
      );
      expect(notifier.state.activeTabId, 'page-a');

      // Replacing a tab swaps it in place.
      notifier.openTab('page-c', replaceTabPageId: 'page-a');
      expect(
        notifier.state.tabs.map((t) => t.pageId).toList(),
        ['page-c', 'page-b'],
      );
      expect(notifier.state.activeTabId, 'page-c');

      // Switching back to a shell branch keeps tabs open.
      notifier.showShellBranch();
      expect(notifier.state.activeTabId, isNull);
      expect(notifier.state.tabs.length, 2);

      // Closing active tab selects neighbor; closing last clears activeTabId.
      notifier.activateTab('page-b');
      notifier.closeTab('page-b');
      expect(notifier.state.tabs.map((t) => t.pageId).toList(), ['page-c']);
      expect(notifier.state.activeTabId, 'page-c');

      notifier.closeTab('page-c');
      expect(notifier.state.tabs, isEmpty);
      expect(notifier.state.activeTabId, isNull);
    });
  });

  group('DesktopWorkspace sidebar toggle and tab bar', () {
    testWidgets('toggles page tree under Home inside the desktop sidebar',
        (tester) async {
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final now = DateTime(2026, 12, 15, 10, 0);
      final pages = [
        entity.Page(
          id: 'p-1',
          title: 'Project Hub',
          createdAt: now,
          updatedAt: now,
        ),
      ];

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            allPagesProvider.overrideWith((ref) async => pages),
            recentPagesProvider.overrideWith((ref) async => pages),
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
      // Both the sidebar tree and the Home body show the note initially.
      expect(treeProjectHub, findsAtLeastNWidgets(2));

      // Collapse the Home toggle in the sidebar.
      await tester.tap(find.byTooltip('Collapse pages'));
      await tester.pumpAndSettle();

      expect(find.byTooltip('Expand pages'), findsOneWidget);
      expect(treeProjectHub, findsNothing);

      // Re-expand to bring the page list back.
      await tester.tap(find.byTooltip('Expand pages'));
      await tester.pumpAndSettle();
      expect(treeProjectHub, findsAtLeastNWidgets(2));
    });
  });
}

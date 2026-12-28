import 'package:flutter/cupertino.dart';
import 'package:go_router/go_router.dart';
import 'package:ketion/core/router/routes.dart';
import 'package:ketion/core/presentation/widgets/app_shell.dart';
import 'package:ketion/features/home/presentation/pages/home_page.dart';
import 'package:ketion/features/editor/presentation/pages/editor_page.dart';
import 'package:ketion/features/search/presentation/pages/search_page.dart';
import 'package:ketion/features/settings/presentation/pages/settings_page.dart';
import 'package:ketion/features/pages/presentation/pages/notes_page.dart';
import 'package:ketion/features/reminders/presentation/pages/reminders_page.dart';
import 'package:ketion/features/reminders/presentation/pages/alarm_ringing_page.dart';
import 'package:ketion/features/pages/presentation/pages/trash_page.dart';
import 'package:ketion/features/editor/domain/models/editor_open_target.dart';

final _rootNavigatorKey = GlobalKey<NavigatorState>();
GlobalKey<NavigatorState> get rootNavigatorKey => _rootNavigatorKey;

final GoRouter appRouter = GoRouter(
  navigatorKey: _rootNavigatorKey,
  initialLocation: Routes.home,
  redirect: (context, state) {
    final uriStr = state.uri.toString();
    if (state.uri.scheme.startsWith('com.googleusercontent.apps.') ||
        uriStr.startsWith('com.googleusercontent.apps.')) {
      return '${Routes.settings}/sync';
    }
    if (state.uri.scheme == 'file' ||
        uriStr.startsWith('file:') ||
        state.uri.scheme == 'ketion' ||
        uriStr.startsWith('ketion:') ||
        state.uri.path == '/share') {
      return Routes.home;
    }
    if (state.uri.path == Routes.root) {
      // If an editor note is active, preserve it instead of resetting to home
      if (state.uri.pathSegments.contains('editor')) {
        return null;
      }
      return Routes.home;
    }
    return null;
  },
  errorBuilder: (context, state) => const HomePage(),
  routes: [
    GoRoute(
      path: Routes.root,
      redirect: (context, state) => Routes.home,
    ),
    StatefulShellRoute.indexedStack(
      builder: (context, state, navigationShell) {
        return AppShell(navigationShell: navigationShell);
      },
      branches: [
        // Home Branch
        StatefulShellBranch(
          routes: [
            GoRoute(
              path: Routes.home,
              builder: (context, state) => const HomePage(),
            ),
          ],
        ),
        // Search Branch
        StatefulShellBranch(
          routes: [
            GoRoute(
              path: Routes.search,
              builder: (context, state) => const SearchPage(),
            ),
          ],
        ),
        // Notes Branch
        StatefulShellBranch(
          routes: [
            GoRoute(
              path: Routes.notes,
              builder: (context, state) => const NotesPage(),
            ),
          ],
        ),
        // Reminders Branch
        StatefulShellBranch(
          routes: [
            GoRoute(
              path: Routes.reminders,
              builder: (context, state) => const RemindersPage(),
            ),
          ],
        ),
        // Settings Branch
        StatefulShellBranch(
          routes: [
            GoRoute(
              path: Routes.settings,
              builder: (context, state) => const SettingsPage(),
              routes: [
                GoRoute(
                  path: 'sync',
                  builder: (context, state) =>
                      const SettingsPage(scrollToSync: true),
                ),
              ],
            ),
          ],
        ),
      ],
    ),
    // Routes outside the shell, or independent
    GoRoute(
      name: Routes.editorName,
      parentNavigatorKey: _rootNavigatorKey,
      path: Routes.editor,
      pageBuilder: (context, state) {
        final pageId = state.pathParameters['pageId']!;
        final extra = state.extra as Map<String, dynamic>?;
        final focusTitle = extra?['focusTitle'] as bool? ?? false;
        final openTarget = extra?['openTarget'] as EditorOpenTarget?;
        return CupertinoPage(
          key: state.pageKey,
          child: EditorPage(
            pageId: pageId,
            focusTitle: focusTitle,
            openTarget: openTarget,
          ),
        );
      },
    ),
    GoRoute(
      name: Routes.alarmRingingName,
      parentNavigatorKey: _rootNavigatorKey,
      path: Routes.alarmRinging,
      pageBuilder: (context, state) {
        final reminderId = state.pathParameters['reminderId']!;
        final extra = state.extra as Map<String, dynamic>?;
        final occurrenceTime = extra?['occurrenceTime'] as DateTime?;
        return CupertinoPage(
          key: state.pageKey,
          child: AlarmRingingPage(
            reminderId: reminderId,
            occurrenceTime: occurrenceTime,
          ),
        );
      },
    ),
    GoRoute(
      name: Routes.trashName,
      parentNavigatorKey: _rootNavigatorKey,
      path: Routes.trash,
      pageBuilder: (context, state) => CupertinoPage(
        key: state.pageKey,
        child: const TrashPage(),
      ),
    ),
  ],
);

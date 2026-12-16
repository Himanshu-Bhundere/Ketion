import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:ketion/core/presentation/widgets/create_action_sheet.dart';
import 'package:ketion/core/theme/breakpoints.dart';
import 'package:ketion/features/home/presentation/providers/desktop_tabs_provider.dart';
import 'mobile_navigation.dart';
import 'tablet_workspace.dart';
import 'desktop_workspace.dart';
import 'global_overlay_layer.dart';

class AppShell extends ConsumerWidget {
  final StatefulNavigationShell navigationShell;

  const AppShell({
    super.key,
    required this.navigationShell,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final width = MediaQuery.sizeOf(context).width;

    Widget shell;
    if (usesDesktopWorkspace(context)) {
      shell = DesktopWorkspace(
        navigationShell: navigationShell,
        onCreateNote: () => _createNote(context, ref),
      );
    } else if (width >= AppBreakpoints.medium) {
      // Two pane layout
      shell = TabletWorkspace(
        navigationShell: navigationShell,
        onCreateNote: () => _createNote(context, ref),
      );
    } else {
      // Compact layout
      shell = MobileNavigation(navigationShell: navigationShell);
    }

    return GlobalOverlayLayer(
      child: shell,
    );
  }

  Future<void> _createNote(BuildContext context, WidgetRef ref) async {
    try {
      final page = await CreateActionSheet.show(context);
      if (page == null || !context.mounted) return;

      openEditorNote(context, ref, page.id, focusTitle: true);
    } catch (error, stackTrace) {
      debugPrint('New Note failed: $error');
      debugPrintStack(stackTrace: stackTrace);

      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content:
                Text('Unable to create a note. Check the application logs.'),
          ),
        );
      }
    }
  }
}

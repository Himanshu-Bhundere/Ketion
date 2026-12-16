import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'dart:async';
import 'package:ketion/core/router/routes.dart';
import 'package:ketion/core/presentation/widgets/create_action_sheet.dart';

class MobileNavigation extends StatelessWidget {
  final StatefulNavigationShell navigationShell;

  const MobileNavigation({super.key, required this.navigationShell});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: navigationShell,
      bottomNavigationBar: NavigationBar(
        selectedIndex: navigationShell.currentIndex,
        onDestinationSelected: (index) {
          navigationShell.goBranch(
            index,
            initialLocation: index == navigationShell.currentIndex,
          );
        },
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.home_outlined),
            selectedIcon: Icon(Icons.home),
            label: 'Home',
          ),
          NavigationDestination(
            icon: Icon(Icons.search_outlined),
            selectedIcon: Icon(Icons.search),
            label: 'Search',
          ),
          NavigationDestination(
            icon: Icon(Icons.description_outlined),
            selectedIcon: Icon(Icons.description),
            label: 'Notes',
          ),
          NavigationDestination(
            icon: Icon(Icons.notifications_outlined),
            selectedIcon: Icon(Icons.notifications),
            label: 'Reminders',
          ),
          NavigationDestination(
            icon: Icon(Icons.settings_outlined),
            selectedIcon: Icon(Icons.settings),
            label: 'Settings',
          ),
        ],
      ),
      floatingActionButton: (navigationShell.currentIndex == 0 ||
              navigationShell.currentIndex == 3)
          ? null
          : FloatingActionButton(
              heroTag: 'mobile_nav_fab',
              onPressed: () async {
                final page = await CreateActionSheet.show(context);
                if (page != null && context.mounted) {
                  unawaited(
                    context.pushNamed(
                      Routes.editorName,
                      pathParameters: {'pageId': page.id},
                      extra: const {'focusTitle': true},
                    ),
                  );
                }
              },
              child: const Icon(Icons.add),
            ),
    );
  }
}

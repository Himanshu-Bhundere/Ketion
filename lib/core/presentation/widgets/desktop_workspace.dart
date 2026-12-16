import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:ketion/core/presentation/widgets/create_action_sheet.dart';
import 'package:ketion/core/router/routes.dart';
import 'package:ketion/features/editor/presentation/pages/editor_page.dart';
import 'package:ketion/features/home/presentation/providers/desktop_tabs_provider.dart';
import 'package:ketion/features/home/presentation/providers/home_providers.dart';
import 'package:ketion/features/pages/presentation/providers/page_providers.dart';
import 'package:ketion/features/pages/presentation/widgets/page_tree_section.dart';

class DesktopWorkspace extends ConsumerStatefulWidget {
  final StatefulNavigationShell navigationShell;
  final VoidCallback onCreateNote;

  const DesktopWorkspace({
    super.key,
    required this.navigationShell,
    required this.onCreateNote,
  });

  static const _destinations = <_DesktopDestination>[
    _DesktopDestination(
      label: 'Home',
      icon: Icons.home_outlined,
      selectedIcon: Icons.home,
    ),
    _DesktopDestination(
      label: 'Search',
      icon: Icons.search,
      selectedIcon: Icons.search,
    ),
    _DesktopDestination(
      label: 'Notes',
      icon: Icons.description_outlined,
      selectedIcon: Icons.description,
    ),
    _DesktopDestination(
      label: 'Reminders',
      icon: Icons.notifications_outlined,
      selectedIcon: Icons.notifications,
    ),
    _DesktopDestination(
      label: 'Settings',
      icon: Icons.settings_outlined,
      selectedIcon: Icons.settings,
    ),
  ];

  @override
  ConsumerState<DesktopWorkspace> createState() => _DesktopWorkspaceState();
}

class _DesktopWorkspaceState extends ConsumerState<DesktopWorkspace> {
  final Map<String, Future<bool> Function()> _closeGuards = {};
  final Set<String> _closingTabIds = {};

  void _navigateBranch(int index) {
    final currentIndex = widget.navigationShell.currentIndex;
    FocusManager.instance.primaryFocus?.unfocus();
    ref.read(desktopEditorTabsProvider.notifier).showShellBranch();
    widget.navigationShell.goBranch(
      index,
      initialLocation: index == currentIndex,
    );
  }

  void _activateTab(String pageId) {
    FocusManager.instance.primaryFocus?.unfocus();
    ref.read(desktopEditorTabsProvider.notifier).activateTab(pageId);
  }

  Future<void> _requestCloseTab(String pageId) async {
    if (_closingTabIds.contains(pageId)) return;
    _closingTabIds.add(pageId);
    try {
      final guard = _closeGuards[pageId];
      if (guard != null) {
        final canClose = await guard();
        if (!canClose || !mounted) return;
      }
      _closeTabImmediate(pageId);
    } finally {
      _closingTabIds.remove(pageId);
    }
  }

  void _closeTabImmediate(String pageId) {
    _closeGuards.remove(pageId);
    ref.read(desktopEditorTabsProvider.notifier).closeTab(pageId);
  }

  Future<void> _createNoteFromTabBar() async {
    final page = await CreateActionSheet.show(context);
    if (page == null || !mounted) return;
    ref.read(homePagesSectionExpandedProvider.notifier).state = true;
    openEditorNote(context, ref, page.id, focusTitle: true);
  }

  @override
  Widget build(BuildContext context) {
    final selectedIndex = widget.navigationShell.currentIndex;
    final tabsState = ref.watch(desktopEditorTabsProvider);
    final homeExpanded = ref.watch(homePagesSectionExpandedProvider);
    final theme = Theme.of(context);
    final activeTabIndex = tabsState.activeTabId == null
        ? -1
        : tabsState.tabs.indexWhere(
            (tab) => tab.pageId == tabsState.activeTabId,
          );
    final stackIndex = activeTabIndex >= 0 ? activeTabIndex + 1 : 0;

    return DesktopWorkspaceScope(
      child: Scaffold(
        body: Row(
        children: [
          SizedBox(
            width: 260,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: ElevatedButton.icon(
                    onPressed: widget.onCreateNote,
                    icon: const Icon(Icons.add),
                    label: const Text('New Note'),
                  ),
                ),
                Expanded(
                  child: ListView(
                    padding: EdgeInsets.zero,
                    children: [
                      for (var index = 0;
                          index < DesktopWorkspace._destinations.length;
                          index++) ...[
                        if (index == 0)
                          _buildHomeToggleItem(
                            context,
                            selected: tabsState.activeTabId == null &&
                                selectedIndex == 0,
                            expanded: homeExpanded,
                          )
                        else
                          _buildNavItem(
                            DesktopWorkspace._destinations[index],
                            selected: tabsState.activeTabId == null &&
                                selectedIndex == index,
                            onTap: () => _navigateBranch(index),
                          ),
                        if (index == 0 && homeExpanded)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 6),
                            child: PageTreeSection(
                              compact: true,
                              showHeader: false,
                              selectedPageId: tabsState.activeTabId,
                            ),
                          ),
                      ],
                    ],
                  ),
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.delete_outline),
                  title: const Text('Trash'),
                  onTap: () {
                    context.push(Routes.trash);
                  },
                ),
                const SizedBox(height: 8),
              ],
            ),
          ),
          const VerticalDivider(width: 1, thickness: 1),
          Expanded(
            child: Column(
              children: [
                if (tabsState.tabs.isNotEmpty)
                  _DesktopTabBar(
                    tabs: tabsState.tabs,
                    activeTabId: tabsState.activeTabId,
                    onSelectTab: _activateTab,
                    onCloseTab: (pageId) => unawaited(_requestCloseTab(pageId)),
                    onNewTab: () => unawaited(_createNoteFromTabBar()),
                    theme: theme,
                  ),
                Expanded(
                  child: IndexedStack(
                    index: stackIndex,
                    children: [
                      widget.navigationShell,
                      for (final tab in tabsState.tabs)
                        EditorPage(
                          key: ValueKey('desktop_tab_${tab.pageId}'),
                          pageId: tab.pageId,
                          focusTitle: tab.focusTitle,
                          openTarget: tab.openTarget,
                          isEmbeddedInTab: true,
                          isActiveTab: tabsState.activeTabId == tab.pageId,
                          onCloseTab: () => _closeTabImmediate(tab.pageId),
                          onReplaceTab: (newPageId) {
                            _closeGuards.remove(tab.pageId);
                            ref
                                .read(desktopEditorTabsProvider.notifier)
                                .openTab(
                                  newPageId,
                                  replaceTabPageId: tab.pageId,
                                );
                          },
                          onRegisterCloseGuard: (guard) {
                            if (guard == null) {
                              _closeGuards.remove(tab.pageId);
                            } else {
                              _closeGuards[tab.pageId] = guard;
                            }
                          },
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
      ),
    );
  }

  Widget _buildHomeToggleItem(
    BuildContext context, {
    required bool selected,
    required bool expanded,
  }) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      child: Material(
        color: selected
            ? theme.colorScheme.secondaryContainer.withValues(alpha: 0.7)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(8),
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: () => _navigateBranch(0),
          child: SizedBox(
            height: 44,
            child: Row(
              children: [
                const SizedBox(width: 4),
                InkWell(
                  borderRadius: BorderRadius.circular(4),
                  onTap: () {
                    ref
                        .read(homePagesSectionExpandedProvider.notifier)
                        .state = !expanded;
                  },
                  child: Tooltip(
                    message: expanded ? 'Collapse pages' : 'Expand pages',
                    child: SizedBox(
                      width: 24,
                      height: 32,
                      child: Icon(
                        expanded
                            ? Icons.keyboard_arrow_down
                            : Icons.keyboard_arrow_right,
                        size: 18,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 4),
                Icon(
                  selected ? Icons.home : Icons.home_outlined,
                  size: 20,
                  color: selected
                      ? theme.colorScheme.onSecondaryContainer
                      : theme.colorScheme.onSurfaceVariant,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    'Home',
                    style: theme.textTheme.bodyLarge?.copyWith(
                      fontWeight:
                          selected ? FontWeight.w600 : FontWeight.normal,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: 'New page',
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(
                    minWidth: 28,
                    minHeight: 28,
                  ),
                  icon: Icon(
                    Icons.add,
                    size: 18,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                  onPressed: () => unawaited(_createNoteFromTabBar()),
                ),
                const SizedBox(width: 4),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildNavItem(
    _DesktopDestination destination, {
    required bool selected,
    required VoidCallback onTap,
  }) {
    return ListTile(
      selected: selected,
      leading: Icon(selected ? destination.selectedIcon : destination.icon),
      title: Text(destination.label),
      onTap: onTap,
    );
  }
}

class _DesktopTabBar extends StatelessWidget {
  final List<DesktopEditorTab> tabs;
  final String? activeTabId;
  final ValueChanged<String> onSelectTab;
  final ValueChanged<String> onCloseTab;
  final VoidCallback onNewTab;
  final ThemeData theme;

  const _DesktopTabBar({
    required this.tabs,
    required this.activeTabId,
    required this.onSelectTab,
    required this.onCloseTab,
    required this.onNewTab,
    required this.theme,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 40,
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerLow,
        border: Border(
          bottom: BorderSide(color: theme.colorScheme.outlineVariant),
        ),
      ),
      child: Row(
        children: [
          Expanded(
            child: ListView.builder(
              scrollDirection: Axis.horizontal,
              itemCount: tabs.length,
              itemBuilder: (context, index) {
                final tab = tabs[index];
                final isActive = tab.pageId == activeTabId;
                return _DesktopTabItem(
                  pageId: tab.pageId,
                  isActive: isActive,
                  onSelect: () => onSelectTab(tab.pageId),
                  onClose: () => onCloseTab(tab.pageId),
                );
              },
            ),
          ),
          IconButton(
            tooltip: 'Open new note tab',
            icon: const Icon(Icons.add, size: 18),
            visualDensity: VisualDensity.compact,
            onPressed: onNewTab,
          ),
          const SizedBox(width: 4),
        ],
      ),
    );
  }
}

class _DesktopTabItem extends ConsumerWidget {
  final String pageId;
  final bool isActive;
  final VoidCallback onSelect;
  final VoidCallback onClose;

  const _DesktopTabItem({
    required this.pageId,
    required this.isActive,
    required this.onSelect,
    required this.onClose,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final page = ref.watch(pageProvider(pageId)).valueOrNull;
    final hasIcon = page?.icon != null && page!.icon!.isNotEmpty;
    final title = (page == null || page.title.isEmpty) ? 'Untitled' : page.title;

    return Container(
      constraints: const BoxConstraints(minWidth: 120, maxWidth: 220),
      decoration: BoxDecoration(
        color: isActive
            ? theme.scaffoldBackgroundColor
            : Colors.transparent,
        border: Border(
          right: BorderSide(color: theme.colorScheme.outlineVariant),
          bottom: BorderSide(
            color: isActive ? theme.colorScheme.primary : Colors.transparent,
            width: 2,
          ),
        ),
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onSelect,
          child: Padding(
            padding: const EdgeInsets.only(left: 10, right: 4),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (hasIcon)
                  Text(
                    page.icon!,
                    style: const TextStyle(fontSize: 13, height: 1),
                  )
                else
                  Icon(
                    Icons.description_outlined,
                    size: 14,
                    color: isActive
                        ? theme.colorScheme.onSurface
                        : theme.colorScheme.onSurfaceVariant,
                  ),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontWeight:
                          isActive ? FontWeight.w600 : FontWeight.normal,
                      color: isActive
                          ? theme.colorScheme.onSurface
                          : theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
                const SizedBox(width: 4),
                InkWell(
                  borderRadius: BorderRadius.circular(4),
                  onTap: onClose,
                  child: Tooltip(
                    message: 'Close tab',
                    child: Padding(
                      padding: const EdgeInsets.all(4),
                      child: Icon(
                        Icons.close,
                        size: 14,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _DesktopDestination {
  final String label;
  final IconData icon;
  final IconData selectedIcon;

  const _DesktopDestination({
    required this.label,
    required this.icon,
    required this.selectedIcon,
  });
}

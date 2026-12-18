import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:ketion/core/router/routes.dart';
import 'package:ketion/features/editor/presentation/pages/editor_page.dart';
import 'package:ketion/features/home/presentation/providers/desktop_tabs_provider.dart';
import 'package:ketion/features/home/presentation/providers/home_providers.dart';
import 'package:ketion/features/pages/presentation/providers/page_providers.dart';
import 'package:ketion/features/pages/presentation/widgets/list_dialogs.dart';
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

  void _openInTab(String pageId, {bool focusTitle = false}) {
    FocusManager.instance.primaryFocus?.unfocus();
    ref.read(activePageIdProvider.notifier).state = pageId;
    ref
        .read(desktopEditorTabsProvider.notifier)
        .openTab(pageId, focusTitle: focusTitle);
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

  /// Creates a list named after the note, puts the new note inside it, and
  /// opens the note directly in a desktop tab (never full-screen).
  Future<void> _createNoteWithList() async {
    final page = await showCreateListAndNoteDialog(
      context,
      ref,
      expandSidebar: true,
    );
    if (page == null || !mounted) return;
    _openInTab(page.id);
  }

  @override
  Widget build(BuildContext context) {
    final selectedIndex = widget.navigationShell.currentIndex;
    final tabsState = ref.watch(desktopEditorTabsProvider);
    final homeExpanded = ref.watch(desktopSidebarHomeExpandedProvider);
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
              width: 268,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(14, 14, 14, 12),
                    child: FilledButton.icon(
                      style: FilledButton.styleFrom(
                        minimumSize: const Size.fromHeight(42),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                      onPressed: () => unawaited(_createNoteWithList()),
                      icon: const Icon(Icons.add_rounded, size: 18),
                      label: const Text(
                        'New Note',
                        style: TextStyle(fontWeight: FontWeight.w600),
                      ),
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
                                useSidebarExpansion: true,
                                selectedPageId: tabsState.activeTabId,
                                onOpenPage: (page, {bool focusTitle = false}) =>
                                    _openInTab(page.id, focusTitle: focusTitle),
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
                      onCloseTab: (pageId) =>
                          unawaited(_requestCloseTab(pageId)),
                      onReorderTab: (oldIndex, newIndex) {
                        ref
                            .read(desktopEditorTabsProvider.notifier)
                            .reorderTab(oldIndex, newIndex);
                      },
                      onNewTab: () => unawaited(_createNoteWithList()),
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
            ? theme.colorScheme.primary.withValues(alpha: 0.14)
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
                        .read(desktopSidebarHomeExpandedProvider.notifier)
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
                        color: selected
                            ? theme.colorScheme.primary
                            : theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 4),
                Icon(
                  selected ? Icons.home : Icons.home_outlined,
                  size: 20,
                  color: selected
                      ? theme.colorScheme.primary
                      : theme.colorScheme.onSurfaceVariant,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    'Home',
                    style: theme.textTheme.bodyLarge?.copyWith(
                      fontWeight:
                          selected ? FontWeight.w600 : FontWeight.normal,
                      color: selected ? theme.colorScheme.primary : null,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: 'New list',
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(
                    minWidth: 28,
                    minHeight: 28,
                  ),
                  icon: Icon(
                    Icons.add,
                    size: 18,
                    color: selected
                        ? theme.colorScheme.primary
                        : theme.colorScheme.onSurfaceVariant,
                  ),
                  onPressed: () => unawaited(
                    showCreateListDialog(
                      context,
                      ref,
                      expandSidebar: true,
                    ),
                  ),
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
  final void Function(int oldIndex, int newIndex) onReorderTab;
  final VoidCallback onNewTab;
  final ThemeData theme;

  const _DesktopTabBar({
    required this.tabs,
    required this.activeTabId,
    required this.onSelectTab,
    required this.onCloseTab,
    required this.onReorderTab,
    required this.onNewTab,
    required this.theme,
  });

  @override
  Widget build(BuildContext context) {
    final colorScheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final barBg = isDark
        ? colorScheme.surfaceContainerLowest
        : colorScheme.surfaceContainerLow;

    return Container(
      height: 44,
      decoration: BoxDecoration(
        color: barBg,
        border: Border(
          bottom: BorderSide(
            color: colorScheme.outlineVariant.withValues(alpha: 0.7),
          ),
        ),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 6),
      child: Row(
        children: [
          Expanded(
            child: ReorderableListView.builder(
              scrollDirection: Axis.horizontal,
              buildDefaultDragHandles: false,
              onReorder: onReorderTab,
              proxyDecorator: (child, index, animation) {
                return Material(
                  color: Colors.transparent,
                  elevation: 4,
                  borderRadius: BorderRadius.circular(8),
                  child: child,
                );
              },
              itemCount: tabs.length,
              itemBuilder: (context, index) {
                final tab = tabs[index];
                final isActive = tab.pageId == activeTabId;
                final nextIsActive = index + 1 < tabs.length &&
                    tabs[index + 1].pageId == activeTabId;
                return ReorderableDragStartListener(
                  key: ValueKey('desktop_tab_bar_${tab.pageId}'),
                  index: index,
                  child: _DesktopTabItem(
                    pageId: tab.pageId,
                    isActive: isActive,
                    showTrailingDivider:
                        !isActive && !nextIsActive && index < tabs.length - 1,
                    onSelect: () => onSelectTab(tab.pageId),
                    onClose: () => onCloseTab(tab.pageId),
                  ),
                );
              },
            ),
          ),
          const SizedBox(width: 4),
          Tooltip(
            message: 'New note in tab',
            child: InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: onNewTab,
              child: Container(
                width: 30,
                height: 30,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(8),
                  color: colorScheme.surfaceContainerHigh
                      .withValues(alpha: isDark ? 0.45 : 0.6),
                ),
                child: Icon(
                  Icons.add_rounded,
                  size: 18,
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ),
          const SizedBox(width: 2),
        ],
      ),
    );
  }
}

class _DesktopTabItem extends ConsumerStatefulWidget {
  final String pageId;
  final bool isActive;
  final bool showTrailingDivider;
  final VoidCallback onSelect;
  final VoidCallback onClose;

  const _DesktopTabItem({
    required this.pageId,
    required this.isActive,
    required this.showTrailingDivider,
    required this.onSelect,
    required this.onClose,
  });

  @override
  ConsumerState<_DesktopTabItem> createState() => _DesktopTabItemState();
}

class _DesktopTabItemState extends ConsumerState<_DesktopTabItem> {
  bool _hovered = false;
  bool _closeHovered = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final page = ref.watch(pageProvider(widget.pageId)).valueOrNull;
    final hasIcon = page?.icon != null && page!.icon!.isNotEmpty;
    final title = (page == null || page.title.isEmpty) ? 'Untitled' : page.title;

    final bgColor = widget.isActive
        ? colorScheme.surfaceContainerHigh
        : (_hovered
            ? colorScheme.surfaceContainer.withValues(alpha: 0.7)
            : Colors.transparent);

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        MouseRegion(
          onEnter: (_) => setState(() => _hovered = true),
          onExit: (_) => setState(() => _hovered = false),
          child: Tooltip(
            message: title,
            waitDuration: const Duration(milliseconds: 500),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 120),
              height: 32,
              margin: const EdgeInsets.symmetric(horizontal: 2, vertical: 6),
              constraints: const BoxConstraints(minWidth: 130, maxWidth: 230),
              decoration: BoxDecoration(
                color: bgColor,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: widget.isActive
                      ? colorScheme.outlineVariant.withValues(alpha: 0.9)
                      : Colors.transparent,
                ),
                boxShadow: widget.isActive
                    ? [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.12),
                          blurRadius: 4,
                          offset: const Offset(0, 1),
                        ),
                      ]
                    : null,
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: Stack(
                  children: [
                    if (widget.isActive)
                      Positioned(
                        left: 10,
                        right: 10,
                        bottom: 0,
                        height: 2,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: colorScheme.primary,
                            borderRadius: BorderRadius.circular(2),
                          ),
                        ),
                      ),
                    Material(
                      color: Colors.transparent,
                      child: InkWell(
                        onTap: widget.onSelect,
                        child: Padding(
                          padding: const EdgeInsets.only(left: 10, right: 6),
                          child: Center(
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (hasIcon)
                                  Text(
                                    page.icon!,
                                    style: const TextStyle(
                                      fontSize: 13,
                                      height: 1,
                                    ),
                                  )
                                else
                                  Icon(
                                    Icons.description_outlined,
                                    size: 14,
                                    color: widget.isActive
                                        ? colorScheme.primary
                                        : colorScheme.onSurfaceVariant,
                                  ),
                                const SizedBox(width: 7),
                                Flexible(
                                  child: Text(
                                    title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.textTheme.bodySmall?.copyWith(
                                      fontSize: 12.5,
                                      fontWeight: widget.isActive
                                          ? FontWeight.w600
                                          : FontWeight.w500,
                                      color: widget.isActive
                                          ? colorScheme.onSurface
                                          : colorScheme.onSurfaceVariant,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 6),
                                MouseRegion(
                                  onEnter: (_) =>
                                      setState(() => _closeHovered = true),
                                  onExit: (_) =>
                                      setState(() => _closeHovered = false),
                                  child: InkWell(
                                    borderRadius: BorderRadius.circular(6),
                                    onTap: widget.onClose,
                                    child: Tooltip(
                                      message: 'Close tab',
                                      child: Container(
                                        width: 20,
                                        height: 20,
                                        decoration: BoxDecoration(
                                          borderRadius:
                                              BorderRadius.circular(6),
                                          color: _closeHovered
                                              ? colorScheme
                                                  .surfaceContainerHighest
                                              : Colors.transparent,
                                        ),
                                        child: Icon(
                                          Icons.close_rounded,
                                          size: 13,
                                          color: widget.isActive ||
                                                  _closeHovered
                                              ? colorScheme.onSurface
                                              : colorScheme.onSurfaceVariant,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        if (widget.showTrailingDivider)
          Container(
            width: 1,
            height: 16,
            color: colorScheme.outlineVariant.withValues(alpha: 0.5),
          ),
      ],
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

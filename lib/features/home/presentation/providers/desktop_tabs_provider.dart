import 'package:flutter/foundation.dart' show defaultTargetPlatform, kIsWeb, TargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:ketion/core/router/routes.dart';
import 'package:ketion/core/theme/breakpoints.dart';
import 'package:ketion/features/editor/domain/models/editor_open_target.dart';
import 'package:ketion/features/home/presentation/providers/home_providers.dart';

/// Represents one open note editor tab in the desktop workspace.
class DesktopEditorTab {
  final String pageId;
  final bool focusTitle;
  final EditorOpenTarget? openTarget;

  const DesktopEditorTab({
    required this.pageId,
    this.focusTitle = false,
    this.openTarget,
  });

  DesktopEditorTab copyWith({
    String? pageId,
    bool? focusTitle,
    EditorOpenTarget? openTarget,
    bool clearOpenTarget = false,
  }) {
    return DesktopEditorTab(
      pageId: pageId ?? this.pageId,
      focusTitle: focusTitle ?? this.focusTitle,
      openTarget: clearOpenTarget ? null : (openTarget ?? this.openTarget),
    );
  }
}

class DesktopEditorTabsState {
  final List<DesktopEditorTab> tabs;
  final String? activeTabId;

  const DesktopEditorTabsState({
    this.tabs = const [],
    this.activeTabId,
  });

  DesktopEditorTabsState copyWith({
    List<DesktopEditorTab>? tabs,
    String? activeTabId,
    bool clearActiveTab = false,
  }) {
    return DesktopEditorTabsState(
      tabs: tabs ?? this.tabs,
      activeTabId: clearActiveTab ? null : (activeTabId ?? this.activeTabId),
    );
  }
}

class DesktopEditorTabsNotifier extends StateNotifier<DesktopEditorTabsState> {
  DesktopEditorTabsNotifier() : super(const DesktopEditorTabsState());

  void openTab(
    String pageId, {
    bool focusTitle = false,
    EditorOpenTarget? openTarget,
    String? replaceTabPageId,
  }) {
    final nextTabs = List<DesktopEditorTab>.from(state.tabs);
    final existingIndex = nextTabs.indexWhere((tab) => tab.pageId == pageId);

    if (replaceTabPageId != null && replaceTabPageId != pageId) {
      final replaceIndex =
          nextTabs.indexWhere((tab) => tab.pageId == replaceTabPageId);
      if (replaceIndex != -1) {
        if (existingIndex != -1) {
          nextTabs.removeAt(replaceIndex);
        } else {
          nextTabs[replaceIndex] = DesktopEditorTab(
            pageId: pageId,
            focusTitle: focusTitle,
            openTarget: openTarget,
          );
          state = DesktopEditorTabsState(
            tabs: nextTabs,
            activeTabId: pageId,
          );
          return;
        }
      }
    }

    final targetIndex = nextTabs.indexWhere((tab) => tab.pageId == pageId);
    if (targetIndex != -1) {
      if (openTarget != null) {
        nextTabs[targetIndex] = nextTabs[targetIndex].copyWith(
          openTarget: openTarget,
        );
      }
      state = DesktopEditorTabsState(
        tabs: nextTabs,
        activeTabId: pageId,
      );
      return;
    }

    nextTabs.add(
      DesktopEditorTab(
        pageId: pageId,
        focusTitle: focusTitle,
        openTarget: openTarget,
      ),
    );
    state = DesktopEditorTabsState(
      tabs: nextTabs,
      activeTabId: pageId,
    );
  }

  void activateTab(String pageId) {
    if (!state.tabs.any((tab) => tab.pageId == pageId)) return;
    if (state.activeTabId == pageId) return;
    state = state.copyWith(activeTabId: pageId);
  }

  void showShellBranch() {
    if (state.activeTabId == null) return;
    state = state.copyWith(clearActiveTab: true);
  }

  void reorderTab(int oldIndex, int newIndex) {
    if (oldIndex < 0 || oldIndex >= state.tabs.length) return;
    var targetIndex = newIndex;
    if (targetIndex > oldIndex) {
      targetIndex -= 1;
    }
    if (targetIndex < 0 ||
        targetIndex >= state.tabs.length ||
        targetIndex == oldIndex) {
      return;
    }
    final nextTabs = List<DesktopEditorTab>.from(state.tabs);
    final moved = nextTabs.removeAt(oldIndex);
    nextTabs.insert(targetIndex, moved);
    state = state.copyWith(tabs: nextTabs);
  }

  void closeTab(String pageId) {
    final index = state.tabs.indexWhere((tab) => tab.pageId == pageId);
    if (index == -1) return;

    final nextTabs = List<DesktopEditorTab>.from(state.tabs)..removeAt(index);
    if (state.activeTabId != pageId) {
      state = state.copyWith(tabs: nextTabs);
      return;
    }

    if (nextTabs.isEmpty) {
      state = const DesktopEditorTabsState();
      return;
    }

    final nextIndex = index >= nextTabs.length ? nextTabs.length - 1 : index;
    state = DesktopEditorTabsState(
      tabs: nextTabs,
      activeTabId: nextTabs[nextIndex].pageId,
    );
  }
}

final desktopEditorTabsProvider =
    StateNotifierProvider<DesktopEditorTabsNotifier, DesktopEditorTabsState>(
  (ref) => DesktopEditorTabsNotifier(),
);

/// Returns true when the tabbed desktop workspace shell should be used.
bool usesDesktopWorkspace(BuildContext context) {
  final width = MediaQuery.sizeOf(context).width;
  if (width >= AppBreakpoints.expanded) return true;
  if (!kIsWeb &&
      defaultTargetPlatform == TargetPlatform.windows &&
      width >= AppBreakpoints.medium) {
    return true;
  }
  return false;
}

/// Marks subtrees hosted inside `DesktopWorkspace` where editor tabs can be
/// displayed instead of pushing full-page editor routes.
class DesktopWorkspaceScope extends InheritedWidget {
  const DesktopWorkspaceScope({
    super.key,
    required super.child,
  });

  static bool isActive(BuildContext context) {
    return context.getInheritedWidgetOfExactType<DesktopWorkspaceScope>() !=
        null;
  }

  @override
  bool updateShouldNotify(covariant DesktopWorkspaceScope oldWidget) => false;
}

/// Opens a note either in a desktop editor tab (when hosted inside
/// `DesktopWorkspace`) or as a full-page editor route (Android, iOS, compact
/// layouts, or standalone pages).
///
/// Returns `true` if opened in a desktop tab, or `false` if pushed as a route.
bool openEditorNote(
  BuildContext context,
  WidgetRef ref,
  String pageId, {
  bool focusTitle = false,
  EditorOpenTarget? openTarget,
  String? replaceTabPageId,
}) {
  ref.read(activePageIdProvider.notifier).state = pageId;

  if (usesDesktopWorkspace(context) &&
      DesktopWorkspaceScope.isActive(context)) {
    FocusManager.instance.primaryFocus?.unfocus();
    ref.read(desktopEditorTabsProvider.notifier).openTab(
          pageId,
          focusTitle: focusTitle,
          openTarget: openTarget,
          replaceTabPageId: replaceTabPageId,
        );
    return true;
  }

  final extra = <String, dynamic>{
    if (focusTitle) 'focusTitle': true,
    if (openTarget != null) 'openTarget': openTarget,
  };
  if (replaceTabPageId != null) {
    context.pushReplacementNamed(
      Routes.editorName,
      pathParameters: {'pageId': pageId},
      extra: extra.isEmpty ? null : extra,
    );
  } else {
    context.pushNamed(
      Routes.editorName,
      pathParameters: {'pageId': pageId},
      extra: extra.isEmpty ? null : extra,
    );
  }
  return false;
}

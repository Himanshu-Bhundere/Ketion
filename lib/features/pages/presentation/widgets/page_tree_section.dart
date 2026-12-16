import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:ketion/core/presentation/widgets/create_action_sheet.dart';
import 'package:ketion/core/theme/app_spacing.dart';
import 'package:ketion/core/theme/app_typography.dart';
import 'package:ketion/features/home/presentation/providers/desktop_tabs_provider.dart';
import 'package:ketion/features/home/presentation/providers/home_providers.dart';
import 'package:ketion/features/pages/domain/entities/page.dart' as entity;
import 'package:ketion/features/pages/presentation/providers/page_providers.dart';

/// Pure hierarchical representation of non-deleted pages built from
/// [entity.Page.parentPageId].
class PageTreeData {
  final List<entity.Page> roots;
  final Map<String, List<entity.Page>> childrenByParentId;

  const PageTreeData({
    required this.roots,
    required this.childrenByParentId,
  });
}

/// Builds a cycle-safe, orphan-safe tree from [pages].
///
/// Any page whose `parentPageId` is null, empty, self-referencing, or points to
/// a missing page is treated as a root item so no note is ever hidden.
PageTreeData buildPageTree(List<entity.Page> pages) {
  final byId = <String, entity.Page>{for (final p in pages) p.id: p};
  final roots = <entity.Page>[];
  final childrenByParentId = <String, List<entity.Page>>{};

  for (final page in pages) {
    final parentId = page.parentPageId;
    if (parentId == null ||
        parentId.isEmpty ||
        parentId == page.id ||
        !byId.containsKey(parentId)) {
      roots.add(page);
    } else {
      childrenByParentId.putIfAbsent(parentId, () => []).add(page);
    }
  }

  int byCreatedAtAsc(entity.Page a, entity.Page b) {
    final cmp = a.createdAt.compareTo(b.createdAt);
    if (cmp != 0) return cmp;
    return a.id.compareTo(b.id);
  }

  roots.sort(byCreatedAtAsc);
  for (final children in childrenByParentId.values) {
    children.sort(byCreatedAtAsc);
  }

  return PageTreeData(
    roots: roots,
    childrenByParentId: childrenByParentId,
  );
}

/// Notion-style expandable page list used on both the mobile/tablet Homepage
/// and inside the Windows desktop sidebar under the toggled Home item.
class PageTreeSection extends ConsumerWidget {
  final bool compact;
  final bool showHeader;
  final String headerLabel;
  final void Function(entity.Page page)? onOpenPage;
  final String? selectedPageId;

  const PageTreeSection({
    super.key,
    this.compact = false,
    this.showHeader = true,
    this.headerLabel = 'Pages',
    this.onOpenPage,
    this.selectedPageId,
  });

  Future<void> _createChildPage(
    BuildContext context,
    WidgetRef ref, {
    String? parentPageId,
  }) async {
    final page = await CreateActionSheet.show(
      context,
      parentPageId: parentPageId,
    );
    if (page == null || !context.mounted) return;

    if (parentPageId != null) {
      final expanded = Set<String>.from(ref.read(expandedPageIdsProvider));
      expanded.add(parentPageId);
      ref.read(expandedPageIdsProvider.notifier).state = expanded;
    }
    ref.read(homePagesSectionExpandedProvider.notifier).state = true;

    if (onOpenPage != null) {
      onOpenPage!(page);
    } else {
      openEditorNote(context, ref, page.id, focusTitle: true);
    }
  }

  void _toggleExpanded(WidgetRef ref, String pageId) {
    final expanded = Set<String>.from(ref.read(expandedPageIdsProvider));
    if (!expanded.add(pageId)) {
      expanded.remove(pageId);
    }
    ref.read(expandedPageIdsProvider.notifier).state = expanded;
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pagesAsync = ref.watch(allPagesProvider);
    final sectionExpanded = ref.watch(homePagesSectionExpandedProvider);
    final expandedIds = ref.watch(expandedPageIdsProvider);
    final theme = Theme.of(context);

    Widget buildBody() {
      return pagesAsync.when(
        data: (pages) {
          final tree = buildPageTree(pages);
          if (tree.roots.isEmpty) {
            return Padding(
              padding: EdgeInsets.symmetric(
                horizontal: compact ? 16 : AppSpacing.md,
                vertical: compact ? 6 : AppSpacing.md,
              ),
              child: Text(
                'No pages yet. Tap + to create one.',
                style: (compact ? theme.textTheme.bodySmall : AppTypography.body)
                    ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
              ),
            );
          }

          final rows = <Widget>[];
          final visited = <String>{};

          void visit(entity.Page page, int depth) {
            if (!visited.add(page.id)) return;
            final children = tree.childrenByParentId[page.id] ?? const [];
            final isExpanded = expandedIds.contains(page.id);
            rows.add(
              _PageTreeRow(
                page: page,
                depth: depth,
                compact: compact,
                isExpanded: isExpanded,
                isSelected: selectedPageId == page.id,
                hasChildren: children.isNotEmpty,
                onToggleExpand: () => _toggleExpanded(ref, page.id),
                onTap: () {
                  if (onOpenPage != null) {
                    onOpenPage!(page);
                  } else {
                    openEditorNote(context, ref, page.id);
                  }
                },
                onAddSubPage: () => _createChildPage(
                  context,
                  ref,
                  parentPageId: page.id,
                ),
              ),
            );

            if (isExpanded) {
              if (children.isEmpty && !compact) {
                rows.add(
                  Padding(
                    padding: EdgeInsets.only(
                      left: 16.0 * (depth + 1) + 40.0,
                      right: AppSpacing.md,
                      top: 2,
                      bottom: 6,
                    ),
                    child: Text(
                      'No pages inside',
                      style: AppTypography.caption.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                );
              } else {
                for (final child in children) {
                  visit(child, depth + 1);
                }
              }
            }
          }

          for (final root in tree.roots) {
            visit(root, 0);
          }

          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: rows,
          );
        },
        loading: () => Padding(
          padding: EdgeInsets.symmetric(
            horizontal: compact ? 16 : AppSpacing.md,
            vertical: compact ? 6 : AppSpacing.md,
          ),
          child: const LinearProgressIndicator(minHeight: 2),
        ),
        error: (_, __) => Padding(
          padding: EdgeInsets.symmetric(
            horizontal: compact ? 16 : AppSpacing.md,
            vertical: compact ? 6 : AppSpacing.sm,
          ),
          child: Text(
            'Unable to load pages.',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      );
    }

    if (compact) {
      if (!showHeader) {
        return buildBody();
      }
      if (!sectionExpanded) return const SizedBox.shrink();
      return buildBody();
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            InkWell(
              borderRadius: BorderRadius.circular(6),
              onTap: () {
                ref.read(homePagesSectionExpandedProvider.notifier).state =
                    !sectionExpanded;
              },
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 4,
                  vertical: 4,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(headerLabel, style: AppTypography.title),
                    const SizedBox(width: 4),
                    Icon(
                      sectionExpanded
                          ? Icons.keyboard_arrow_down
                          : Icons.keyboard_arrow_right,
                      size: 20,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ],
                ),
              ),
            ),
            const Spacer(),
            IconButton(
              icon: const Icon(Icons.add),
              tooltip: 'New page',
              onPressed: () => _createChildPage(context, ref),
            ),
          ],
        ),
        if (sectionExpanded) ...[
          const SizedBox(height: AppSpacing.xs),
          Container(
            decoration: BoxDecoration(
              color: theme.colorScheme.surfaceContainer,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: theme.colorScheme.outlineVariant,
              ),
            ),
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: buildBody(),
          ),
        ],
      ],
    );
  }
}

class _PageTreeRow extends StatelessWidget {
  final entity.Page page;
  final int depth;
  final bool compact;
  final bool isExpanded;
  final bool isSelected;
  final bool hasChildren;
  final VoidCallback onToggleExpand;
  final VoidCallback onTap;
  final VoidCallback onAddSubPage;

  const _PageTreeRow({
    required this.page,
    required this.depth,
    required this.compact,
    required this.isExpanded,
    required this.isSelected,
    required this.hasChildren,
    required this.onToggleExpand,
    required this.onTap,
    required this.onAddSubPage,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cappedDepth = depth > 6 ? 6 : depth;
    final leftIndent = (compact ? 12.0 : 16.0) * cappedDepth +
        (compact ? 16.0 : 4.0);
    final hasIcon = page.icon != null && page.icon!.isNotEmpty;
    final title = page.title.isEmpty ? 'Untitled' : page.title;

    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 6 : 4,
        vertical: compact ? 1 : 2,
      ),
      child: Material(
        color: isSelected
            ? theme.colorScheme.secondaryContainer.withValues(alpha: 0.7)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(compact ? 6 : 8),
        child: InkWell(
          borderRadius: BorderRadius.circular(compact ? 6 : 8),
          onTap: onTap,
          child: SizedBox(
            height: compact ? 32 : 42,
            child: Row(
              children: [
                SizedBox(width: leftIndent),
                InkWell(
                  borderRadius: BorderRadius.circular(4),
                  onTap: onToggleExpand,
                  child: SizedBox(
                    width: compact ? 22 : 28,
                    height: compact ? 24 : 32,
                    child: Icon(
                      isExpanded
                          ? Icons.keyboard_arrow_down
                          : Icons.keyboard_arrow_right,
                      size: compact ? 16 : 18,
                      color: hasChildren
                          ? theme.colorScheme.onSurfaceVariant
                          : theme.colorScheme.outline,
                    ),
                  ),
                ),
                const SizedBox(width: 2),
                if (hasIcon)
                  Text(
                    page.icon!,
                    style: TextStyle(fontSize: compact ? 14 : 16, height: 1),
                  )
                else
                  Icon(
                    Icons.description_outlined,
                    size: compact ? 15 : 18,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                SizedBox(width: compact ? 6 : 8),
                Expanded(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: (compact
                            ? theme.textTheme.bodyMedium?.copyWith(fontSize: 13)
                            : AppTypography.body)
                        ?.copyWith(
                      fontWeight:
                          isSelected ? FontWeight.w600 : FontWeight.w500,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: 'Add sub-page',
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  constraints: BoxConstraints(
                    minWidth: compact ? 26 : 34,
                    minHeight: compact ? 26 : 34,
                  ),
                  icon: Icon(
                    Icons.add,
                    size: compact ? 15 : 18,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                  onPressed: onAddSubPage,
                ),
                const SizedBox(width: 2),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:ketion/core/theme/app_spacing.dart';
import 'package:ketion/core/theme/app_typography.dart';
import 'package:ketion/features/collections/domain/entities/collection.dart';
import 'package:ketion/features/collections/presentation/providers/collection_providers.dart';
import 'package:ketion/features/home/presentation/providers/desktop_tabs_provider.dart';
import 'package:ketion/features/home/presentation/providers/home_providers.dart';
import 'package:ketion/features/pages/domain/entities/page.dart' as entity;
import 'package:ketion/features/pages/presentation/widgets/list_dialogs.dart';

/// Payload carried when dragging a note from one list to another.
class NoteListDragPayload {
  final entity.Page page;
  final String sourceCollectionId;

  const NoteListDragPayload({
    required this.page,
    required this.sourceCollectionId,
  });
}

/// Notion-style expandable list container view used on both the mobile/tablet
/// Homepage and inside the Windows desktop sidebar under the toggled Home item.
///
/// Only **lists** (`Collection`) have expand/collapse toggles and `+` buttons
/// to add notes. Both lists and notes expose rename/delete options via a
/// three-dot menu; tapping a note opens it and dragging moves it to another
/// list.
class PageTreeSection extends ConsumerWidget {
  final bool compact;
  final bool showHeader;
  final String headerLabel;
  final bool useSidebarExpansion;
  final void Function(entity.Page page, {bool focusTitle})? onOpenPage;
  final String? selectedPageId;

  const PageTreeSection({
    super.key,
    this.compact = false,
    this.showHeader = true,
    this.headerLabel = 'Pages',
    this.useSidebarExpansion = false,
    this.onOpenPage,
    this.selectedPageId,
  });

  Future<void> _addNoteToList(
    BuildContext context,
    WidgetRef ref,
    Collection collection,
  ) async {
    final page = await showCreateListAndNoteDialog(
      context,
      ref,
      expandSidebar: useSidebarExpansion,
      lockedCollection: collection,
    );
    if (page == null || !context.mounted) return;

    if (onOpenPage != null) {
      onOpenPage!(page);
    } else {
      openEditorNote(context, ref, page.id);
    }
  }

  void _toggleExpanded(WidgetRef ref, String collectionId) {
    final expanded = Set<String>.from(ref.read(expandedPageIdsProvider));
    if (!expanded.add(collectionId)) {
      expanded.remove(collectionId);
    }
    ref.read(expandedPageIdsProvider.notifier).state = expanded;
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final collectionsAsync = ref.watch(collectionsFutureProvider);
    final listPagesAsync = ref.watch(listPagesMapProvider);
    final sectionExpanded = ref.watch(
      useSidebarExpansion
          ? desktopSidebarHomeExpandedProvider
          : homePagesSectionExpandedProvider,
    );
    final expandedIds = ref.watch(expandedPageIdsProvider);
    final theme = Theme.of(context);
    final useDesktopDrag = usesDesktopWorkspace(context);

    Widget buildBody() {
      return collectionsAsync.when(
        data: (collections) {
          final sortedCollections = List<Collection>.from(collections)
            ..sort((a, b) {
              final cmp = a.createdAt.compareTo(b.createdAt);
              if (cmp != 0) return cmp;
              return a.id.compareTo(b.id);
            });

          if (sortedCollections.isEmpty) {
            return Padding(
              padding: EdgeInsets.symmetric(
                horizontal: compact ? 16 : AppSpacing.md,
                vertical: compact ? 6 : AppSpacing.md,
              ),
              child: Text(
                'No lists yet. Tap + to create one.',
                style: (compact ? theme.textTheme.bodySmall : AppTypography.body)
                    ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
              ),
            );
          }

          final pagesByList =
              listPagesAsync.valueOrNull ?? const <String, List<entity.Page>>{};

          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final collection in sortedCollections)
                _ListGroupBlock(
                  collection: collection,
                  notes: pagesByList[collection.id] ?? const [],
                  isExpanded: expandedIds.contains(collection.id),
                  compact: compact,
                  selectedPageId: selectedPageId,
                  useDesktopDrag: useDesktopDrag,
                  onToggleExpand: () => _toggleExpanded(ref, collection.id),
                  onAddNote: () => _addNoteToList(context, ref, collection),
                  onRename: () =>
                      showRenameListDialog(context, ref, collection),
                  onDelete: () =>
                      confirmAndDeleteList(context, ref, collection),
                  onOpenNote: (page) {
                    if (onOpenPage != null) {
                      onOpenPage!(page);
                    } else {
                      openEditorNote(context, ref, page.id);
                    }
                  },
                  onRenameNote: (page) =>
                      showRenameNoteDialog(context, ref, page),
                  onDeleteNote: (page) =>
                      confirmAndDeleteNote(context, ref, page),
                  onDropNote: (payload) => moveNoteBetweenLists(
                    context,
                    ref,
                    page: payload.page,
                    fromCollectionId: payload.sourceCollectionId,
                    toCollectionId: collection.id,
                    targetListName: collection.name,
                  ),
                ),
            ],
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
            'Unable to load lists.',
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
              tooltip: 'New list',
              onPressed: () => showCreateListDialog(
                context,
                ref,
                expandSidebar: useSidebarExpansion,
              ),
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

class _ListGroupBlock extends StatelessWidget {
  final Collection collection;
  final List<entity.Page> notes;
  final bool isExpanded;
  final bool compact;
  final String? selectedPageId;
  final bool useDesktopDrag;
  final VoidCallback onToggleExpand;
  final VoidCallback onAddNote;
  final VoidCallback onRename;
  final VoidCallback onDelete;
  final ValueChanged<entity.Page> onOpenNote;
  final ValueChanged<entity.Page> onRenameNote;
  final ValueChanged<entity.Page> onDeleteNote;
  final ValueChanged<NoteListDragPayload> onDropNote;

  const _ListGroupBlock({
    required this.collection,
    required this.notes,
    required this.isExpanded,
    required this.compact,
    required this.selectedPageId,
    required this.useDesktopDrag,
    required this.onToggleExpand,
    required this.onAddNote,
    required this.onRename,
    required this.onDelete,
    required this.onOpenNote,
    required this.onRenameNote,
    required this.onDeleteNote,
    required this.onDropNote,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final hasIcon = collection.icon != null && collection.icon!.isNotEmpty;

    return DragTarget<NoteListDragPayload>(
      onWillAcceptWithDetails: (details) =>
          details.data.sourceCollectionId != collection.id,
      onAcceptWithDetails: (details) => onDropNote(details.data),
      builder: (context, candidateData, _) {
        final isHovered = candidateData.isNotEmpty;

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: EdgeInsets.symmetric(
                horizontal: compact ? 6 : 4,
                vertical: compact ? 1 : 2,
              ),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 120),
                decoration: BoxDecoration(
                  color: isHovered
                      ? theme.colorScheme.primary.withValues(alpha: 0.14)
                      : Colors.transparent,
                  borderRadius: BorderRadius.circular(compact ? 6 : 8),
                  border: Border.all(
                    color: isHovered
                        ? theme.colorScheme.primary
                        : Colors.transparent,
                    width: 1.5,
                  ),
                ),
                child: Material(
                  color: Colors.transparent,
                  borderRadius: BorderRadius.circular(compact ? 6 : 8),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(compact ? 6 : 8),
                    onTap: onToggleExpand,
                    child: SizedBox(
                      height: compact ? 34 : 44,
                      child: Row(
                        children: [
                          SizedBox(width: compact ? 14 : 4),
                          SizedBox(
                            width: compact ? 22 : 28,
                            height: compact ? 24 : 32,
                            child: Icon(
                              isExpanded
                                  ? Icons.keyboard_arrow_down
                                  : Icons.keyboard_arrow_right,
                              size: compact ? 16 : 18,
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                          const SizedBox(width: 2),
                          if (hasIcon)
                            Text(
                              collection.icon!,
                              style: TextStyle(
                                fontSize: compact ? 14 : 16,
                                height: 1,
                              ),
                            )
                          else
                            Icon(
                              isExpanded
                                  ? Icons.folder_open_outlined
                                  : Icons.folder_outlined,
                              size: compact ? 15 : 18,
                              color: theme.colorScheme.primary,
                            ),
                          SizedBox(width: compact ? 6 : 8),
                          Expanded(
                            child: Text(
                              collection.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: (compact
                                      ? theme.textTheme.bodyMedium
                                          ?.copyWith(fontSize: 13)
                                      : AppTypography.body)
                                  ?.copyWith(fontWeight: FontWeight.w600),
                            ),
                          ),
                          if (notes.isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.only(right: 2),
                              child: Text(
                                '${notes.length}',
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ),
                          PopupMenuButton<String>(
                            tooltip: 'List options',
                            padding: EdgeInsets.zero,
                            iconSize: compact ? 16 : 18,
                            constraints: BoxConstraints(
                              minWidth: compact ? 24 : 32,
                              minHeight: compact ? 24 : 32,
                            ),
                            icon: Icon(
                              Icons.more_horiz,
                              size: compact ? 16 : 18,
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                            onSelected: (value) {
                              if (value == 'rename') {
                                onRename();
                              } else if (value == 'delete') {
                                onDelete();
                              }
                            },
                            itemBuilder: (context) => [
                              const PopupMenuItem(
                                value: 'rename',
                                child: Row(
                                  children: [
                                    Icon(Icons.edit_outlined, size: 18),
                                    SizedBox(width: 8),
                                    Text('Rename list'),
                                  ],
                                ),
                              ),
                              PopupMenuItem(
                                value: 'delete',
                                child: Row(
                                  children: [
                                    Icon(
                                      Icons.delete_outline,
                                      size: 18,
                                      color: theme.colorScheme.error,
                                    ),
                                    const SizedBox(width: 8),
                                    Text(
                                      'Delete list',
                                      style: TextStyle(
                                        color: theme.colorScheme.error,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                          IconButton(
                            tooltip: 'Add note to ${collection.name}',
                            visualDensity: VisualDensity.compact,
                            padding: EdgeInsets.zero,
                            constraints: BoxConstraints(
                              minWidth: compact ? 24 : 32,
                              minHeight: compact ? 24 : 32,
                            ),
                            icon: Icon(
                              Icons.add,
                              size: compact ? 15 : 18,
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                            onPressed: onAddNote,
                          ),
                          const SizedBox(width: 2),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
            if (isExpanded) ...[
              if (notes.isEmpty)
                Padding(
                  padding: EdgeInsets.only(
                    left: compact ? 44.0 : 48.0,
                    right: AppSpacing.md,
                    top: 2,
                    bottom: 6,
                  ),
                  child: Text(
                    'No notes inside',
                    style: (compact
                            ? theme.textTheme.bodySmall
                            : AppTypography.caption)
                        ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                  ),
                )
              else
                for (final note in notes)
                  _DraggableNoteRow(
                    page: note,
                    sourceCollectionId: collection.id,
                    compact: compact,
                    isSelected: selectedPageId == note.id,
                    useDesktopDrag: useDesktopDrag,
                    onTap: () => onOpenNote(note),
                    onRename: () => onRenameNote(note),
                    onDelete: () => onDeleteNote(note),
                  ),
            ],
          ],
        );
      },
    );
  }
}

class _DraggableNoteRow extends StatelessWidget {
  final entity.Page page;
  final String sourceCollectionId;
  final bool compact;
  final bool isSelected;
  final bool useDesktopDrag;
  final VoidCallback onTap;
  final VoidCallback onRename;
  final VoidCallback onDelete;

  const _DraggableNoteRow({
    required this.page,
    required this.sourceCollectionId,
    required this.compact,
    required this.isSelected,
    required this.useDesktopDrag,
    required this.onTap,
    required this.onRename,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final hasIcon = page.icon != null && page.icon!.isNotEmpty;
    final title = page.title.isEmpty ? 'Untitled' : page.title;
    final payload = NoteListDragPayload(
      page: page,
      sourceCollectionId: sourceCollectionId,
    );

    final rowContent = Padding(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 6 : 4,
        vertical: compact ? 1 : 2,
      ),
      child: Material(
        color: isSelected
            ? theme.colorScheme.primary.withValues(alpha: 0.14)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(compact ? 6 : 8),
        child: InkWell(
          borderRadius: BorderRadius.circular(compact ? 6 : 8),
          onTap: onTap,
          child: SizedBox(
            height: compact ? 30 : 38,
            child: Row(
              children: [
                SizedBox(width: compact ? 42.0 : 44.0),
                if (hasIcon)
                  Text(
                    page.icon!,
                    style: TextStyle(fontSize: compact ? 13 : 15, height: 1),
                  )
                else
                  Icon(
                    Icons.description_outlined,
                    size: compact ? 14 : 17,
                    color: isSelected
                        ? theme.colorScheme.primary
                        : theme.colorScheme.onSurfaceVariant,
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
                          isSelected ? FontWeight.w600 : FontWeight.normal,
                      color: isSelected ? theme.colorScheme.primary : null,
                    ),
                  ),
                ),
                PopupMenuButton<String>(
                  tooltip: 'Note options',
                  padding: EdgeInsets.zero,
                  iconSize: compact ? 16 : 18,
                  constraints: BoxConstraints(
                    minWidth: compact ? 24 : 32,
                    minHeight: compact ? 24 : 32,
                  ),
                  icon: Icon(
                    Icons.more_horiz,
                    size: compact ? 16 : 18,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                  onSelected: (value) {
                    if (value == 'rename') {
                      onRename();
                    } else if (value == 'delete') {
                      onDelete();
                    }
                  },
                  itemBuilder: (context) => [
                    const PopupMenuItem(
                      value: 'rename',
                      child: Row(
                        children: [
                          Icon(Icons.edit_outlined, size: 18),
                          SizedBox(width: 8),
                          Text('Rename note'),
                        ],
                      ),
                    ),
                    PopupMenuItem(
                      value: 'delete',
                      child: Row(
                        children: [
                          Icon(
                            Icons.delete_outline,
                            size: 18,
                            color: theme.colorScheme.error,
                          ),
                          const SizedBox(width: 8),
                          Text(
                            'Delete note',
                            style: TextStyle(
                              color: theme.colorScheme.error,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(width: 2),
              ],
            ),
          ),
        ),
      ),
    );

    final feedback = Material(
      elevation: 6,
      borderRadius: BorderRadius.circular(8),
      color: theme.colorScheme.surfaceContainerHighest,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (hasIcon)
              Text(page.icon!, style: const TextStyle(fontSize: 14))
            else
              Icon(
                Icons.description_outlined,
                size: 16,
                color: theme.colorScheme.primary,
              ),
            const SizedBox(width: 8),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 180),
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
      ),
    );

    final dimmedChild = Opacity(opacity: 0.35, child: rowContent);

    if (useDesktopDrag) {
      return Draggable<NoteListDragPayload>(
        data: payload,
        feedback: feedback,
        childWhenDragging: dimmedChild,
        child: rowContent,
      );
    }

    return LongPressDraggable<NoteListDragPayload>(
      data: payload,
      feedback: feedback,
      childWhenDragging: dimmedChild,
      child: rowContent,
    );
  }
}

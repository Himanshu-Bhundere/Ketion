import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:ketion/core/presentation/widgets/skeleton_loader.dart';
import 'package:ketion/core/router/routes.dart';
import 'package:ketion/core/theme/app_spacing.dart';
import 'package:ketion/core/theme/app_typography.dart';
import 'package:ketion/features/collections/presentation/providers/collection_providers.dart';
import 'package:ketion/features/home/presentation/providers/desktop_tabs_provider.dart';
import 'package:ketion/features/pages/domain/entities/page.dart' as entity;
import 'package:ketion/features/pages/presentation/providers/page_providers.dart';
import 'package:ketion/features/pages/presentation/widgets/list_dialogs.dart';
import 'package:ketion/features/publish/presentation/providers/publish_providers.dart';
import 'package:ketion/features/sync/presentation/widgets/sync_guard_dialog.dart';
import 'package:ketion/features/tags/presentation/providers/tag_providers.dart';
import '../widgets/page_cover_image.dart';

enum NoteSortOption { dateCreated, dateUpdated, alphabetical }

enum NoteViewType { list, grid }

class NotesPage extends ConsumerStatefulWidget {
  const NotesPage({super.key});

  @override
  ConsumerState<NotesPage> createState() => _NotesPageState();
}

class _NotesPageState extends ConsumerState<NotesPage> {
  NoteSortOption _sortOption = NoteSortOption.dateUpdated;
  NoteViewType _viewType = NoteViewType.list;
  bool _favoritesOnly = false;
  bool _isSelectionMode = false;
  bool _isDeleting = false;
  final Set<String> _selectedPageIds = <String>{};

  void _enterSelectionMode({String? initialPageId}) {
    setState(() {
      _isSelectionMode = true;
      if (initialPageId != null) {
        _selectedPageIds.add(initialPageId);
      }
    });
  }

  void _exitSelectionMode() {
    setState(() {
      _isSelectionMode = false;
      _selectedPageIds.clear();
    });
  }

  void _toggleSelection(String pageId) {
    if (_isDeleting) return;
    setState(() {
      if (!_selectedPageIds.add(pageId)) {
        _selectedPageIds.remove(pageId);
      }
    });
  }

  void _toggleSelectAll(List<entity.Page> visiblePages) {
    if (_isDeleting || visiblePages.isEmpty) return;
    final visibleIds = visiblePages.map((p) => p.id).toSet();
    final allSelected = visibleIds.every(_selectedPageIds.contains);
    setState(() {
      if (allSelected) {
        _selectedPageIds.removeAll(visibleIds);
      } else {
        _selectedPageIds.addAll(visibleIds);
      }
    });
  }

  Future<void> _confirmAndDeleteSelected(List<entity.Page> visiblePages) async {
    if (_isDeleting) return;
    final toDelete =
        visiblePages.where((p) => _selectedPageIds.contains(p.id)).toList();
    if (toDelete.isEmpty) return;

    final count = toDelete.length;
    final isAllNotes = count == visiblePages.length && !_favoritesOnly;
    final singleTitle = toDelete.first.title.isEmpty
        ? 'Untitled'
        : toDelete.first.title;
    final dialogTitle = count == 1
        ? 'Delete 1 note?'
        : (isAllNotes ? 'Delete all $count notes?' : 'Delete $count notes?');
    final dialogContent = count == 1
        ? 'Move "$singleTitle" to Trash?'
        : 'Move $count selected notes to Trash? You can restore them later from Trash.';

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(dialogTitle),
        content: Text(dialogContent),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(dialogContext).colorScheme.error,
              foregroundColor: Theme.of(dialogContext).colorScheme.onError,
            ),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;

    final canTrash = await SyncGuardDialog.ensureNotSyncing(
      context,
      ref,
      actionDescription:
          count == 1 ? 'move this note to Trash' : 'move these notes to Trash',
    );
    if (!canTrash || !mounted) return;

    setState(() => _isDeleting = true);
    final messenger = ScaffoldMessenger.maybeOf(context);
    final pageRepo = ref.read(pageRepositoryProvider);
    final publishController = ref.read(publishControllerProvider);
    final deleteUseCase = ref.read(deletePageUseCaseProvider);
    final tabsNotifier = ref.read(desktopEditorTabsProvider.notifier);

    final deletedIds = <String>[];
    final failedIds = <String>[];
    var unpublishFailedCount = 0;
    for (final page in toDelete) {
      final latestResult = await pageRepo.getPage(page.id);
      final latestPage = latestResult.fold((fetched) => fetched, (_) => page);
      final unpublishedOk =
          await publishController.unpublishIfPublished(latestPage);
      if (!unpublishedOk) {
        unpublishFailedCount += 1;
      }
      final result = await deleteUseCase(page.id);
      if (result.isSuccess) {
        deletedIds.add(page.id);
        tabsNotifier.closeTab(page.id);
      } else {
        failedIds.add(page.id);
      }
    }

    if (deletedIds.isNotEmpty) {
      ref.invalidate(allPagesProvider);
      ref.invalidate(recentPagesProvider);
      ref.invalidate(favoritePagesProvider);
      ref.invalidate(deletedPagesProvider);
      ref.invalidate(listPagesMapProvider);
      for (final id in deletedIds) {
        ref.invalidate(pageProvider(id));
        ref.invalidate(pageCollectionsFutureProvider(id));
      }
    }

    if (!mounted) return;
    setState(() {
      _isDeleting = false;
      if (failedIds.isEmpty) {
        _isSelectionMode = false;
        _selectedPageIds.clear();
      } else {
        _selectedPageIds
          ..clear()
          ..addAll(failedIds);
      }
    });

    final unpublishWarning = unpublishFailedCount > 0
        ? ' (could not remove $unpublishFailedCount published web '
            '${unpublishFailedCount == 1 ? 'link' : 'links'})'
        : '';

    if (failedIds.isEmpty) {
      messenger?.showSnackBar(
        SnackBar(
          content: Text(
            deletedIds.length == 1
                ? 'Moved "$singleTitle" to Trash$unpublishWarning'
                : 'Moved ${deletedIds.length} notes to Trash$unpublishWarning',
          ),
        ),
      );
    } else if (deletedIds.isEmpty) {
      messenger?.showSnackBar(
        const SnackBar(content: Text('Failed to delete selected notes')),
      );
    } else {
      messenger?.showSnackBar(
        SnackBar(
          content: Text(
            'Moved ${deletedIds.length} notes to Trash$unpublishWarning; '
            'failed to delete ${failedIds.length}.',
          ),
        ),
      );
    }
  }

  List<entity.Page> _filterAndSort(List<entity.Page> pages) {
    final filtered =
        _favoritesOnly ? pages.where((p) => p.isFavorite).toList() : pages;
    final sorted = List<entity.Page>.from(filtered);
    switch (_sortOption) {
      case NoteSortOption.dateUpdated:
        sorted.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
        break;
      case NoteSortOption.dateCreated:
        sorted.sort((a, b) => b.createdAt.compareTo(a.createdAt));
        break;
      case NoteSortOption.alphabetical:
        sorted.sort((a, b) => a.title.compareTo(b.title));
        break;
    }
    return sorted;
  }

  @override
  Widget build(BuildContext context) {
    final allPagesAsync = ref.watch(allPagesProvider);
    final rawPages = allPagesAsync.valueOrNull ?? const <entity.Page>[];
    final visiblePages = _filterAndSort(rawPages);
    final visibleIds = visiblePages.map((p) => p.id).toSet();
    final selectedVisibleCount =
        _selectedPageIds.where(visibleIds.contains).length;
    final allVisibleSelected =
        visiblePages.isNotEmpty && selectedVisibleCount == visiblePages.length;
    final showSelectionChrome = _isSelectionMode && visiblePages.isNotEmpty;

    return PopScope(
      canPop: !showSelectionChrome,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && showSelectionChrome && !_isDeleting) {
          _exitSelectionMode();
        }
      },
      child: Scaffold(
        appBar: showSelectionChrome
            ? AppBar(
                leading: IconButton(
                  icon: const Icon(Icons.close),
                  tooltip: 'Cancel selection',
                  onPressed: _isDeleting ? null : _exitSelectionMode,
                ),
                title: Text('$selectedVisibleCount selected'),
              )
            : AppBar(
                title: const Text('All Notes'),
                actions: [
                  if (visiblePages.isNotEmpty)
                    IconButton(
                      icon: const Icon(Icons.checklist),
                      tooltip: 'Select notes',
                      onPressed: () => _enterSelectionMode(),
                    ),
                  IconButton(
                    icon: Icon(_favoritesOnly ? Icons.star : Icons.star_outline),
                    tooltip:
                        _favoritesOnly ? 'Show All Notes' : 'Show Favorites Only',
                    onPressed: () {
                      setState(() {
                        _favoritesOnly = !_favoritesOnly;
                      });
                    },
                  ),
                  IconButton(
                    icon: Icon(
                      _viewType == NoteViewType.list
                          ? Icons.grid_view
                          : Icons.view_list,
                    ),
                    onPressed: () {
                      setState(() {
                        _viewType = _viewType == NoteViewType.list
                            ? NoteViewType.grid
                            : NoteViewType.list;
                      });
                    },
                  ),
                  PopupMenuButton<NoteSortOption>(
                    icon: const Icon(Icons.sort),
                    onSelected: (option) =>
                        setState(() => _sortOption = option),
                    itemBuilder: (context) => [
                      const PopupMenuItem(
                        value: NoteSortOption.dateUpdated,
                        child: Text('Date Updated'),
                      ),
                      const PopupMenuItem(
                        value: NoteSortOption.dateCreated,
                        child: Text('Date Created'),
                      ),
                      const PopupMenuItem(
                        value: NoteSortOption.alphabetical,
                        child: Text('Alphabetical'),
                      ),
                    ],
                  ),
                  IconButton(
                    icon: const Icon(Icons.delete_outline),
                    tooltip: 'Trash',
                    onPressed: () => context.push(Routes.trash),
                  ),
                ],
              ),
        bottomNavigationBar: showSelectionChrome
            ? _buildSelectionBottomBar(
                context,
                visiblePages: visiblePages,
                selectedCount: selectedVisibleCount,
                allSelected: allVisibleSelected,
              )
            : null,
        body: allPagesAsync.when(
          data: (pages) {
            if (pages.isEmpty) {
              return Center(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      Icons.description_outlined,
                      size: 48,
                      color: Theme.of(context).colorScheme.outline,
                    ),
                    const SizedBox(height: AppSpacing.md),
                    const Text('No notes yet', style: AppTypography.title),
                    const SizedBox(height: AppSpacing.sm),
                    const Text(
                      'Capture your thoughts and ideas here.',
                      style: AppTypography.body,
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: AppSpacing.lg),
                    FilledButton.icon(
                      onPressed: () async {
                        final page =
                            await showCreateListAndNoteDialog(context, ref);
                        if (page != null && context.mounted) {
                          openEditorNote(context, ref, page.id);
                        }
                      },
                      icon: const Icon(Icons.add),
                      label: const Text('New Note'),
                    ),
                  ],
                ),
              );
            }

            if (_favoritesOnly && visiblePages.isEmpty) {
              return Center(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      Icons.star_outline,
                      size: 48,
                      color: Theme.of(context).colorScheme.outline,
                    ),
                    const SizedBox(height: AppSpacing.md),
                    const Text(
                      'No favorite notes yet',
                      style: AppTypography.title,
                    ),
                    const SizedBox(height: AppSpacing.sm),
                    const Text(
                      'Open a note menu (...) and tap Favorite to star it.',
                      style: AppTypography.body,
                      textAlign: TextAlign.center,
                    ),
                  ],
                ),
              );
            }

            if (_viewType == NoteViewType.grid) {
              return GridView.builder(
                padding: const EdgeInsets.all(AppSpacing.lg),
                gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                  maxCrossAxisExtent: 220,
                  mainAxisSpacing: AppSpacing.lg,
                  crossAxisSpacing: AppSpacing.lg,
                  childAspectRatio: 0.75,
                ),
                itemCount: visiblePages.length,
                itemBuilder: (context, index) => _buildGridItem(
                  context,
                  visiblePages[index],
                  selectionMode: showSelectionChrome,
                ),
              );
            }

            return ListView.separated(
              padding: const EdgeInsets.all(AppSpacing.lg),
              itemCount: visiblePages.length,
              separatorBuilder: (context, index) =>
                  const SizedBox(height: AppSpacing.sm),
              itemBuilder: (context, index) => _buildListItem(
                context,
                visiblePages[index],
                selectionMode: showSelectionChrome,
              ),
            );
          },
          loading: () {
            if (_viewType == NoteViewType.grid) {
              return GridView.builder(
                padding: const EdgeInsets.all(AppSpacing.lg),
                gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                  maxCrossAxisExtent: 220,
                  mainAxisSpacing: AppSpacing.lg,
                  crossAxisSpacing: AppSpacing.lg,
                  childAspectRatio: 0.75,
                ),
                itemCount: 6,
                itemBuilder: (context, index) => SkeletonLoader(
                  width: double.infinity,
                  height: double.infinity,
                  borderRadius: BorderRadius.circular(12),
                ),
              );
            }
            return ListView.separated(
              padding: const EdgeInsets.all(AppSpacing.lg),
              itemCount: 6,
              separatorBuilder: (context, index) =>
                  const SizedBox(height: AppSpacing.sm),
              itemBuilder: (context, index) => SkeletonLoader(
                width: double.infinity,
                height: 72,
                borderRadius: BorderRadius.circular(8),
              ),
            );
          },
          error: (e, st) => Center(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(
                  Icons.error_outline,
                  size: 48,
                  color: Theme.of(context).colorScheme.error,
                ),
                const SizedBox(height: AppSpacing.md),
                const Text('Something went wrong', style: AppTypography.title),
                const SizedBox(height: AppSpacing.sm),
                FilledButton.icon(
                  onPressed: () => ref.invalidate(allPagesProvider),
                  icon: const Icon(Icons.refresh),
                  label: const Text('Try Again'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSelectionBottomBar(
    BuildContext context, {
    required List<entity.Page> visiblePages,
    required int selectedCount,
    required bool allSelected,
  }) {
    final theme = Theme.of(context);
    return Material(
      color: theme.colorScheme.surfaceContainerHigh,
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.md,
                vertical: AppSpacing.sm,
              ),
              child: Row(
                children: [
                  TextButton.icon(
                    onPressed: _isDeleting
                        ? null
                        : () => _toggleSelectAll(visiblePages),
                    icon: Icon(
                      allSelected ? Icons.deselect : Icons.select_all,
                    ),
                    label: Text(allSelected ? 'Deselect all' : 'Select all'),
                  ),
                  const Spacer(),
                  FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: theme.colorScheme.error,
                      foregroundColor: theme.colorScheme.onError,
                    ),
                    onPressed: (selectedCount == 0 || _isDeleting)
                        ? null
                        : () => _confirmAndDeleteSelected(visiblePages),
                    icon: _isDeleting
                        ? SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: theme.colorScheme.onError,
                            ),
                          )
                        : const Icon(Icons.delete_outline),
                    label: Text(
                      selectedCount > 0 ? 'Delete ($selectedCount)' : 'Delete',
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

  Widget _buildListItem(
    BuildContext context,
    entity.Page page, {
    required bool selectionMode,
  }) {
    final theme = Theme.of(context);
    final isSelected = selectionMode && _selectedPageIds.contains(page.id);
    final hasIcon = page.icon != null && page.icon!.isNotEmpty;
    final hasCover = page.coverImage != null && page.coverImage!.isNotEmpty;

    Widget leadingWidget;
    if (hasCover) {
      leadingWidget = Stack(
        clipBehavior: Clip.none,
        children: [
          PageCoverImage(
            pageId: page.id,
            coverImage: page.coverImage!,
            width: 44,
            height: 44,
            borderRadius: BorderRadius.circular(6),
          ),
          if (hasIcon)
            Positioned(
              bottom: -4,
              right: -4,
              child: Container(
                padding: const EdgeInsets.all(1),
                decoration: BoxDecoration(
                  color: theme.colorScheme.surface,
                  shape: BoxShape.circle,
                ),
                child: Text(
                  page.icon!,
                  style: const TextStyle(fontSize: 14, height: 1),
                ),
              ),
            ),
        ],
      );
    } else if (hasIcon) {
      leadingWidget = Container(
        width: 44,
        height: 44,
        alignment: Alignment.center,
        child: Text(
          page.icon!,
          style: const TextStyle(fontSize: 28, height: 1),
        ),
      );
    } else {
      leadingWidget = Icon(
        page.isFavorite ? Icons.star : Icons.description,
        color: theme.colorScheme.primary,
      );
    }

    return Card(
      elevation: 0,
      color: isSelected
          ? theme.colorScheme.primaryContainer.withValues(alpha: 0.35)
          : theme.colorScheme.surfaceContainer,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: BorderSide(
          color: isSelected
              ? theme.colorScheme.primary
              : theme.colorScheme.outlineVariant,
          width: isSelected ? 1.5 : 1,
        ),
      ),
      child: ListTile(
        leading: selectionMode
            ? Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Checkbox(
                    value: isSelected,
                    onChanged: _isDeleting
                        ? null
                        : (_) => _toggleSelection(page.id),
                  ),
                  leadingWidget,
                ],
              )
            : leadingWidget,
        title: Row(
          children: [
            Expanded(
              child: Text(
                page.title.isEmpty ? 'Untitled' : page.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (page.isFavorite)
              Icon(
                Icons.star,
                size: 16,
                color: theme.colorScheme.primary,
              ),
          ],
        ),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Updated ${page.updatedAt.toLocal().toString().substring(0, 10)}',
              style: AppTypography.caption,
            ),
            _PageMetadataBadges(pageId: page.id),
          ],
        ),
        onTap: () {
          if (selectionMode) {
            _toggleSelection(page.id);
          } else {
            _openNote(context, page);
          }
        },
        onLongPress: selectionMode
            ? null
            : () => _enterSelectionMode(initialPageId: page.id),
      ),
    );
  }

  Widget _buildGridItem(
    BuildContext context,
    entity.Page page, {
    required bool selectionMode,
  }) {
    final theme = Theme.of(context);
    final isSelected = selectionMode && _selectedPageIds.contains(page.id);
    final hasIcon = page.icon != null && page.icon!.isNotEmpty;
    final hasCover = page.coverImage != null && page.coverImage!.isNotEmpty;

    return Card(
      elevation: 0,
      clipBehavior: Clip.antiAlias,
      color: isSelected
          ? theme.colorScheme.primaryContainer.withValues(alpha: 0.35)
          : theme.colorScheme.surfaceContainer,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(
          color: isSelected
              ? theme.colorScheme.primary
              : theme.colorScheme.outlineVariant,
          width: isSelected ? 2 : 1,
        ),
      ),
      child: InkWell(
        onTap: () {
          if (selectionMode) {
            _toggleSelection(page.id);
          } else {
            _openNote(context, page);
          }
        },
        onLongPress: selectionMode
            ? null
            : () => _enterSelectionMode(initialPageId: page.id),
        child: Stack(
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (hasCover)
                  PageCoverImage(
                    pageId: page.id,
                    coverImage: page.coverImage!,
                    aspectRatio: PageCoverImage.defaultAspectRatio,
                    borderRadius:
                        const BorderRadius.vertical(top: Radius.circular(12)),
                  ),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.all(AppSpacing.md),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            if (hasIcon)
                              Padding(
                                padding: const EdgeInsets.only(right: 6.0),
                                child: Text(
                                  page.icon!,
                                  style: const TextStyle(
                                    fontSize: 20,
                                    height: 1,
                                  ),
                                ),
                              )
                            else if (!hasCover)
                              Icon(
                                Icons.description,
                                size: 18,
                                color: theme.colorScheme.primary,
                              ),
                            const Spacer(),
                            if (page.isFavorite && !selectionMode)
                              Icon(
                                Icons.star,
                                size: 16,
                                color: theme.colorScheme.primary,
                              ),
                          ],
                        ),
                        const SizedBox(height: AppSpacing.xs),
                        Text(
                          page.title.isEmpty ? 'Untitled' : page.title,
                          style: AppTypography.body
                              .copyWith(fontWeight: FontWeight.w600),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        _PageMetadataBadges(pageId: page.id),
                        const Spacer(),
                        Text(
                          'Updated ${page.updatedAt.toLocal().toString().substring(0, 10)}',
                          style: AppTypography.caption,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
            if (selectionMode)
              Positioned(
                top: 4,
                right: 4,
                child: Material(
                  color: theme.colorScheme.surface.withValues(alpha: 0.9),
                  shape: const CircleBorder(),
                  child: Checkbox(
                    value: isSelected,
                    onChanged: _isDeleting
                        ? null
                        : (_) => _toggleSelection(page.id),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  void _openNote(BuildContext context, entity.Page page) {
    openEditorNote(context, ref, page.id);
  }
}

class _PageMetadataBadges extends ConsumerWidget {
  final String pageId;

  const _PageMetadataBadges({required this.pageId});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tagsAsync = ref.watch(pageTagsFutureProvider(pageId));
    final collectionsAsync = ref.watch(pageCollectionsFutureProvider(pageId));

    final tags = tagsAsync.valueOrNull ?? const [];
    final collections = collectionsAsync.valueOrNull ?? const [];

    if (tags.isEmpty && collections.isEmpty) {
      return const SizedBox.shrink();
    }

    return Padding(
      padding: const EdgeInsets.only(top: 4.0),
      child: Wrap(
        spacing: 4,
        runSpacing: 2,
        children: [
          ...collections.map(
            (c) => Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: Theme.of(context)
                    .colorScheme
                    .secondaryContainer
                    .withValues(alpha: 0.6),
                borderRadius: BorderRadius.circular(4),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.folder_outlined,
                    size: 10,
                    color: Theme.of(context).colorScheme.onSecondaryContainer,
                  ),
                  const SizedBox(width: 3),
                  Text(
                    c.name,
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w500,
                      color: Theme.of(context).colorScheme.onSecondaryContainer,
                    ),
                  ),
                ],
              ),
            ),
          ),
          ...tags.map(
            (t) => Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(4),
              ),
              child: Text(
                '#${t.name}',
                style: TextStyle(
                  fontSize: 10,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

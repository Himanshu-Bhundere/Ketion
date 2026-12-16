import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'package:ketion/core/presentation/widgets/skeleton_loader.dart';
import 'package:ketion/core/router/routes.dart';
import 'package:ketion/core/theme/app_spacing.dart';
import 'package:ketion/core/theme/app_typography.dart';
import 'package:ketion/features/collections/presentation/providers/collection_providers.dart';
import 'package:ketion/features/home/presentation/providers/desktop_tabs_provider.dart';
import 'package:ketion/features/tags/presentation/providers/tag_providers.dart';
import '../../../editor/domain/models/editor_open_target.dart';
import '../providers/search_providers.dart';
import '../widgets/search_result_item.dart';

class SearchPage extends ConsumerStatefulWidget {
  const SearchPage({super.key});

  @override
  ConsumerState<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends ConsumerState<SearchPage> {
  String? _selectedFilter;
  String? _selectedTag;
  String? _selectedCollection;
  final TextEditingController _controller = TextEditingController();
  final FocusNode _focusNode = FocusNode();
  Timer? _debounce;
  GoRouterDelegate? _routerDelegate;
  bool _wasOnSearchRoute = false;

  bool get _isOnSearchRoute {
    final location =
        _routerDelegate?.currentConfiguration.lastOrNull?.matchedLocation;
    return location == Routes.search ||
        (location != null && location.startsWith('${Routes.search}/'));
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final nextDelegate = GoRouter.maybeOf(context)?.routerDelegate;
    if (_routerDelegate != nextDelegate) {
      _routerDelegate?.removeListener(_handleRouteChange);
      _routerDelegate = nextDelegate;
      _wasOnSearchRoute = _isOnSearchRoute;
      _routerDelegate?.addListener(_handleRouteChange);
    }
  }

  void _handleRouteChange() {
    if (!mounted) return;
    final isOnSearch = _isOnSearchRoute;
    if (_wasOnSearchRoute && !isOnSearch) {
      _wasOnSearchRoute = false;
      if (SchedulerBinding.instance.schedulerPhase ==
          SchedulerPhase.persistentCallbacks) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && !_isOnSearchRoute) {
            _clearSearchOnExit();
          }
        });
      } else {
        _clearSearchOnExit();
      }
      return;
    }
    _wasOnSearchRoute = isOnSearch;
  }

  void _clearSearchOnExit() {
    _debounce?.cancel();
    if (_focusNode.hasFocus) {
      _focusNode.unfocus();
    }
    final hadInput = _controller.text.isNotEmpty;
    final hadFilters = _selectedFilter != null ||
        _selectedTag != null ||
        _selectedCollection != null;
    if (hadInput) {
      _controller.clear();
    }
    if (hadInput || hadFilters) {
      setState(() {
        _selectedFilter = null;
        _selectedTag = null;
        _selectedCollection = null;
      });
    }
    ref.read(searchNotifierProvider.notifier).clear();
  }

  void _onSearch() {
    if (_debounce?.isActive ?? false) _debounce!.cancel();
    _debounce = Timer(const Duration(milliseconds: 250), () {
      ref.read(searchNotifierProvider.notifier).search(
            _controller.text,
            typeFilter: _selectedFilter,
            tagFilter: _selectedTag,
            collectionFilter: _selectedCollection,
          );
    });
  }

  @override
  void dispose() {
    _routerDelegate?.removeListener(_handleRouteChange);
    _debounce?.cancel();
    _focusNode.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final searchState = ref.watch(searchNotifierProvider);
    final tags = ref.watch(tagsFutureProvider).valueOrNull ?? const [];
    final collections =
        ref.watch(collectionsFutureProvider).valueOrNull ?? const [];

    return Scaffold(
      appBar: AppBar(
        title: TextField(
          controller: _controller,
          focusNode: _focusNode,
          autofocus: true,
          decoration: InputDecoration(
            hintText: 'Search notes...',
            border: InputBorder.none,
            suffixIcon: _controller.text.isNotEmpty
                ? IconButton(
                    icon: const Icon(Icons.clear, size: 20),
                    onPressed: () {
                      setState(() {
                        _controller.clear();
                      });
                      _onSearch();
                    },
                  )
                : null,
          ),
          onChanged: (value) {
            setState(() {});
            _onSearch();
          },
        ),
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(56),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
            child: Row(
              children: [
                FilterChip(
                  label: const Text('All'),
                  selected: _selectedFilter == null,
                  onSelected: (_) {
                    setState(() => _selectedFilter = null);
                    _onSearch();
                  },
                ),
                const SizedBox(width: 8),
                FilterChip(
                  label: const Text('Pages'),
                  selected: _selectedFilter == 'page',
                  onSelected: (_) {
                    setState(() => _selectedFilter = 'page');
                    _onSearch();
                  },
                ),
                const SizedBox(width: 8),
                FilterChip(
                  label: const Text('Blocks'),
                  selected: _selectedFilter == 'block',
                  onSelected: (_) {
                    setState(() => _selectedFilter = 'block');
                    _onSearch();
                  },
                ),
                const SizedBox(width: 12),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
                  decoration: BoxDecoration(
                    color: _selectedTag != null
                        ? Theme.of(context).colorScheme.primaryContainer
                        : Theme.of(context).colorScheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(
                      color: Theme.of(context).colorScheme.outlineVariant,
                    ),
                  ),
                  child: DropdownButtonHideUnderline(
                    child: DropdownButton<String?>(
                      value: _selectedTag,
                      hint: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.label_outline, size: 14),
                          SizedBox(width: 4),
                          Text('Tag', style: TextStyle(fontSize: 13)),
                        ],
                      ),
                      icon: const Icon(Icons.arrow_drop_down, size: 18),
                      isDense: true,
                      items: [
                        const DropdownMenuItem(
                          value: null,
                          child:
                              Text('All Tags', style: TextStyle(fontSize: 13)),
                        ),
                        ...tags.map(
                          (t) => DropdownMenuItem(
                            value: t.id,
                            child: Text(
                              '#${t.name}',
                              style: const TextStyle(fontSize: 13),
                            ),
                          ),
                        ),
                      ],
                      onChanged: (val) {
                        setState(() => _selectedTag = val);
                        _onSearch();
                      },
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
                  decoration: BoxDecoration(
                    color: _selectedCollection != null
                        ? Theme.of(context).colorScheme.primaryContainer
                        : Theme.of(context).colorScheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(
                      color: Theme.of(context).colorScheme.outlineVariant,
                    ),
                  ),
                  child: DropdownButtonHideUnderline(
                    child: DropdownButton<String?>(
                      value: _selectedCollection,
                      hint: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.folder_outlined, size: 14),
                          SizedBox(width: 4),
                          Text('Collection', style: TextStyle(fontSize: 13)),
                        ],
                      ),
                      icon: const Icon(Icons.arrow_drop_down, size: 18),
                      isDense: true,
                      items: [
                        const DropdownMenuItem(
                          value: null,
                          child: Text(
                            'All Collections',
                            style: TextStyle(fontSize: 13),
                          ),
                        ),
                        ...collections.map(
                          (c) => DropdownMenuItem(
                            value: c.id,
                            child: Text(
                              c.name,
                              style: const TextStyle(fontSize: 13),
                            ),
                          ),
                        ),
                      ],
                      onChanged: (val) {
                        setState(() => _selectedCollection = val);
                        _onSearch();
                      },
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
      body: searchState.when(
        data: (results) {
          if (results.isEmpty) {
            return Center(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                    Icons.search_off,
                    size: 48,
                    color: Theme.of(context).colorScheme.outline,
                  ),
                  const SizedBox(height: AppSpacing.md),
                  const Text('No results found', style: AppTypography.title),
                  const SizedBox(height: AppSpacing.sm),
                  const Text(
                    'Try adjusting your search terms or filters.',
                    style: AppTypography.body,
                  ),
                ],
              ),
            );
          }
          return ListView.builder(
            itemCount: results.length,
            itemBuilder: (context, index) {
              final result = results[index];
              return SearchResultItem(
                result: result,
                onTap: () {
                  final strongest = result.strongestMatch;
                  if (strongest.entityType == 'tag') {
                    setState(() {
                      _selectedTag = strongest.entityId;
                      _selectedCollection = null;
                      _selectedFilter = null;
                      _controller.clear();
                    });
                    FocusScope.of(context).unfocus();
                    _onSearch();
                  } else if (strongest.entityType == 'collection') {
                    setState(() {
                      _selectedCollection = strongest.entityId;
                      _selectedTag = null;
                      _selectedFilter = null;
                      _controller.clear();
                    });
                    FocusScope.of(context).unfocus();
                    _onSearch();
                  } else if (strongest.pageId != null &&
                      strongest.pageId!.isNotEmpty) {
                    final targetPageId = strongest.pageId!;
                    final openedInTab = openEditorNote(
                      context,
                      ref,
                      targetPageId,
                      openTarget: EditorOpenTarget(
                        pageId: targetPageId,
                        targetBlockId: strongest.entityType == 'block'
                            ? strongest.entityId
                            : null,
                      ),
                    );
                    if (openedInTab) {
                      _clearSearchOnExit();
                    }
                  } else {
                    final entityId = result.strongestMatch.entityId;
                    final openedInTab = openEditorNote(
                      context,
                      ref,
                      entityId,
                      openTarget: EditorOpenTarget(
                        pageId: entityId,
                      ),
                    );
                    if (openedInTab) {
                      _clearSearchOnExit();
                    }
                  }
                },
              );
            },
          );
        },
        loading: () => ListView.separated(
          padding: const EdgeInsets.all(AppSpacing.md),
          itemCount: 5,
          separatorBuilder: (context, index) =>
              const SizedBox(height: AppSpacing.sm),
          itemBuilder: (context, index) => SkeletonLoader(
            width: double.infinity,
            height: 80,
            borderRadius: BorderRadius.circular(8),
          ),
        ),
        error: (error, stack) => Center(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                Icons.error_outline,
                size: 48,
                color: Theme.of(context).colorScheme.error,
              ),
              const SizedBox(height: AppSpacing.md),
              const Text('Search Failed', style: AppTypography.title),
              const SizedBox(height: AppSpacing.sm),
              Text(error.toString(), style: AppTypography.body),
              const SizedBox(height: AppSpacing.lg),
              FilledButton.icon(
                onPressed: _onSearch,
                icon: const Icon(Icons.refresh),
                label: const Text('Try Again'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

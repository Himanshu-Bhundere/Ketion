import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../../core/errors/failures.dart';
import '../../../../core/router/routes.dart';
import '../../../../core/utils/result.dart';
import '../../../collections/presentation/providers/collection_providers.dart';
import '../../../pages/domain/entities/page.dart' as entity;
import '../../../pages/presentation/providers/page_providers.dart';
import '../../../pages/presentation/widgets/list_dialogs.dart';
import '../../../media/data/repositories/attachment_repository_impl.dart';
import '../../../publish/presentation/providers/publish_providers.dart';
import '../providers/editor_state_provider.dart';
import '../widgets/ketion_editor_host.dart';
import '../widgets/editor_top_bar.dart';
import '../../domain/models/editor_open_target.dart';
import '../../../incoming_share/presentation/providers/incoming_share_provider.dart';

class EditorPage extends ConsumerStatefulWidget {
  final String pageId;
  final bool focusTitle;
  final EditorOpenTarget? openTarget;
  final bool isEmbeddedInTab;
  final bool isActiveTab;
  final VoidCallback? onCloseTab;
  final ValueChanged<String>? onReplaceTab;
  final ValueChanged<Future<bool> Function()?>? onRegisterCloseGuard;

  const EditorPage({
    super.key,
    required this.pageId,
    this.focusTitle = false,
    this.openTarget,
    this.isEmbeddedInTab = false,
    this.isActiveTab = true,
    this.onCloseTab,
    this.onReplaceTab,
    this.onRegisterCloseGuard,
  });

  @override
  ConsumerState<EditorPage> createState() => _EditorPageState();
}

class _EditorPageState extends ConsumerState<EditorPage> {
  final GlobalKey<KetionEditorHostState> _editorHostKey = GlobalKey();
  static final Map<String, Future<Result<void>>> _pageUpdateChains = {};
  StreamSubscription<dynamic>? _publishMutationSub;
  bool _isExiting = false;

  void _syncActiveEditorState() {
    if (!mounted) return;
    if (widget.isActiveTab) {
      ref.read(activeEditorPageIdProvider.notifier).state = widget.pageId;
      ref.read(incomingShareServiceProvider).setActiveNoteId(widget.pageId);
    }
  }

  @override
  void initState() {
    super.initState();
    widget.onRegisterCloseGuard?.call(() => _flushAndReconcileForExit(context));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _syncActiveEditorState();
    });
  }

  @override
  void didUpdateWidget(covariant EditorPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.onRegisterCloseGuard != widget.onRegisterCloseGuard) {
      oldWidget.onRegisterCloseGuard?.call(null);
      widget.onRegisterCloseGuard
          ?.call(() => _flushAndReconcileForExit(context));
    }
    if (oldWidget.pageId != widget.pageId ||
        oldWidget.isActiveTab != widget.isActiveTab) {
      if (oldWidget.isActiveTab && !widget.isActiveTab) {
        final hostState = _editorHostKey.currentState;
        if (hostState != null) {
          unawaited(
            hostState.flush().catchError((Object e) {
              debugPrint('Editor tab flush failed: $e');
            }),
          );
        }
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _syncActiveEditorState();
      });
    }
  }

  @override
  void dispose() {
    _publishMutationSub?.cancel();
    widget.onRegisterCloseGuard?.call(null);
    super.dispose();
  }

  @override
  void deactivate() {
    final activeNotifier = ref.read(activeEditorPageIdProvider.notifier);
    final shareService = ref.read(incomingShareServiceProvider);
    final currentPageId = widget.pageId;
    Future.microtask(() {
      try {
        if (activeNotifier.mounted && activeNotifier.state == currentPageId) {
          activeNotifier.state = null;
          shareService.setActiveNoteId(null);
        }
      } catch (_) {}
    });
    super.deactivate();
  }

  Future<Result<void>> _updatePage({
    String? title,
    String? icon,
    String? coverImage,
    bool clearCover = false,
  }) {
    final previousChain = _pageUpdateChains[widget.pageId] ??
        Future.value(const Success<void>(null));
    final currentUpdate = previousChain.then((_) async {
      final pageRepo = ref.read(pageRepositoryProvider);
      final pageResult = await pageRepo.getPage(widget.pageId);
      if (pageResult is Error) {
        return pageResult as Result<void>;
      }

      final page = (pageResult as Success<entity.Page>).value;
      if (title != null &&
          title.trim().isNotEmpty &&
          title.trim().toLowerCase() != page.title.trim().toLowerCase()) {
        final colResult = await ref
            .read(collectionRepositoryProvider)
            .getCollectionsForPage(widget.pageId);
        if (colResult is Success) {
          final assignedCollections = colResult.valueOrNull ?? const [];
          if (assignedCollections.isNotEmpty) {
            final notesMap = await ref.read(listPagesMapProvider.future);
            for (final col in assignedCollections) {
              final duplicate = findDuplicateNoteInCollection(
                notesMap[col.id] ?? const [],
                title,
                excludePageId: widget.pageId,
              );
              if (duplicate != null) {
                return Error<void>(
                  ValidationFailure(
                    'A note named "${duplicate.title}" already exists in "${col.name}"',
                  ),
                );
              }
            }
          }
        }
      }

      final updatedPage = page.copyWith(
        title: title ?? page.title,
        icon: icon != null ? (icon.isEmpty ? null : icon) : page.icon,
        coverImage: clearCover
            ? null
            : (coverImage != null
                ? (coverImage.isEmpty ? null : coverImage)
                : page.coverImage),
      );

      final updateResult =
          await ref.read(updatePageUseCaseProvider)(updatedPage);
      if (updateResult is Success<void>) {
        ref.invalidate(pageProvider(widget.pageId));
        ref.invalidate(allPagesProvider);
        ref.invalidate(recentPagesProvider);
        ref.invalidate(favoritePagesProvider);
        ref.read(publishControllerProvider).scheduleAutoUpdate(widget.pageId);
      }
      return updateResult;
    });

    _pageUpdateChains[widget.pageId] = currentUpdate;
    currentUpdate.then(
      (result) {
        if (result is Success &&
            identical(_pageUpdateChains[widget.pageId], currentUpdate)) {
          unawaited(_pageUpdateChains.remove(widget.pageId));
        }
      },
      onError: (_) {},
    );
    return currentUpdate;
  }

  Future<bool> _flushAndReconcileForExit(BuildContext context) async {
    if (_isExiting) return false;
    _isExiting = true;

    try {
      final inFlightTitleUpdate = _pageUpdateChains[widget.pageId];

      if (inFlightTitleUpdate != null) {
        final Result<void> titleResult;
        try {
          titleResult = await inFlightTitleUpdate;
        } catch (_) {
          if (identical(
            _pageUpdateChains[widget.pageId],
            inFlightTitleUpdate,
          )) {
            unawaited(_pageUpdateChains.remove(widget.pageId));
          }
          rethrow;
        }

        if (titleResult is Error) {
          if (identical(
            _pageUpdateChains[widget.pageId],
            inFlightTitleUpdate,
          )) {
            unawaited(_pageUpdateChains.remove(widget.pageId));
          }
          throw StateError(
            'Could not save the note title: ${titleResult.failure}',
          );
        }
      }

      await _editorHostKey.currentState?.flush();
      ref.read(publishControllerProvider).flushAutoUpdate(widget.pageId);

      // Reconcile media blocks deleted via Backspace/Delete key when exiting the note.
      try {
        await ref
            .read(attachmentRepositoryProvider)
            .reconcileDeletedBlockAttachments();
      } catch (_) {}

      return true;
    } catch (error, stackTrace) {
      debugPrint('Editor exit failed: $error');
      debugPrintStack(stackTrace: stackTrace);

      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text(
              'Your changes could not be saved. '
              'The editor will remain open.',
            ),
            action: SnackBarAction(
              label: 'Retry',
              onPressed: () {
                _isExiting = false;
                _handleBack(context);
              },
            ),
            duration: const Duration(seconds: 6),
          ),
        );
      }

      _isExiting = false;
      return false;
    }
  }

  Future<void> _handleBack(BuildContext context) async {
    final canExit = await _flushAndReconcileForExit(context);
    if (!canExit || !context.mounted) return;

    if (widget.isEmbeddedInTab) {
      widget.onCloseTab?.call();
      return;
    }

    if (context.canPop()) {
      context.pop();
    } else {
      context.go(Routes.home);
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(editorCoordinatorProvider(widget.pageId), (previous, next) {
      if (identical(previous, next)) return;
      _publishMutationSub?.cancel();
      if (next != null) {
        _publishMutationSub = next.onMutationSuccess.listen((_) {
          if (mounted) {
            ref
                .read(publishControllerProvider)
                .scheduleAutoUpdate(widget.pageId);
          }
        });
      }
    });
    final isKeyboardVisible = MediaQuery.viewInsetsOf(context).bottom > 0;
    final scaffold = Scaffold(
      appBar: EditorTopBar(
        pageId: widget.pageId,
        isEmbeddedInTab: widget.isEmbeddedInTab,
        onBackPressed: () => _handleBack(context),
        onPageTrashed: widget.isEmbeddedInTab ? widget.onCloseTab : null,
        onReplacePage: widget.isEmbeddedInTab ? widget.onReplaceTab : null,
      ),
      body: KetionEditorHost(
        key: _editorHostKey,
        pageId: widget.pageId,
        focusTitle: widget.focusTitle,
        openTarget: widget.openTarget,
        isKeyboardVisible: isKeyboardVisible,
        onTitleChanged: (title) => _updatePage(title: title),
        onIconChanged: (icon) => _updatePage(icon: icon),
        onCoverChanged: (cover) => _updatePage(
          coverImage: cover,
          clearCover: cover == null || cover.isEmpty,
        ),
        onCoverPositionChanged: (offset) async {
          final res = await ref
              .read(pageRepositoryProvider)
              .updateCoverPosition(widget.pageId, offset);
          if (res is Success<void>) {
            ref
                .read(publishControllerProvider)
                .scheduleAutoUpdate(widget.pageId);
          }
          return res;
        },
      ),
    );

    if (widget.isEmbeddedInTab) {
      return scaffold;
    }

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) return;
        _handleBack(context);
      },
      child: scaffold,
    );
  }
}

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:uuid/uuid.dart';

import '../providers/editor_state_provider.dart';
import 'package:ketion/features/editor/presentation/widgets/editor_history_controller.dart';
import 'package:ketion/features/tags/presentation/widgets/tag_picker_sheet.dart';
import 'package:ketion/features/collections/presentation/widgets/collection_picker_sheet.dart';
import 'package:ketion/features/reminders/presentation/widgets/alarm_picker_sheet.dart';
import 'package:ketion/features/pages/presentation/providers/page_providers.dart';
import 'package:ketion/features/blocks/presentation/providers/block_providers.dart';
import 'package:ketion/features/import_export/presentation/providers/import_export_providers.dart';
import 'package:ketion/features/publish/presentation/providers/publish_providers.dart';
import 'package:ketion/features/publish/presentation/widgets/publish_popover_button.dart';
import 'package:ketion/features/sync/presentation/widgets/sync_guard_dialog.dart';

class EditorTopBar extends ConsumerWidget implements PreferredSizeWidget {
  final String pageId;
  final VoidCallback? onBackPressed;
  final bool isEmbeddedInTab;
  final VoidCallback? onPageTrashed;
  final ValueChanged<String>? onReplacePage;

  const EditorTopBar({
    super.key,
    required this.pageId,
    this.onBackPressed,
    this.isEmbeddedInTab = false,
    this.onPageTrashed,
    this.onReplacePage,
  });

  @override
  Size get preferredSize => const Size.fromHeight(kToolbarHeight);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pageAsync = ref.watch(pageProvider(pageId));
    final blocksAsync = ref.watch(editorStateProvider(pageId));

    return AppBar(
      elevation: 0,
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      automaticallyImplyLeading: !isEmbeddedInTab,
      leading: isEmbeddedInTab
          ? null
          : IconButton(
              icon: const Icon(Icons.arrow_back),
              tooltip: 'Back',
              onPressed: onBackPressed ??
                  () {
                    Navigator.of(context).maybePop();
                  },
            ),
      actions: [
        Consumer(
          builder: (context, ref, child) {
            final historyController =
                ref.watch(editorHistoryControllerProvider(pageId));
            if (historyController == null) {
              return const Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(icon: Icon(Icons.undo), onPressed: null),
                  IconButton(icon: Icon(Icons.redo), onPressed: null),
                ],
              );
            }
            return ListenableBuilder(
              listenable: historyController,
              builder: (context, _) {
                return ExcludeFocus(
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        icon: const Icon(Icons.undo),
                        tooltip: 'Undo',
                        onPressed: historyController.canUndo
                            ? () => historyController.undo()
                            : null,
                      ),
                      IconButton(
                        icon: const Icon(Icons.redo),
                        tooltip: 'Redo',
                        onPressed: historyController.canRedo
                            ? () => historyController.redo()
                            : null,
                      ),
                    ],
                  ),
                );
              },
            );
          },
        ),
        pageAsync.when(
          data: (page) {
            if (page == null) return const SizedBox.shrink();
            return PublishPopoverButton(page: page);
          },
          loading: () => const SizedBox.shrink(),
          error: (_, __) => const SizedBox.shrink(),
        ),
        pageAsync.when(
          data: (page) {
            if (page == null) return const SizedBox.shrink();
            return Semantics(
              label: 'More menu',
              button: true,
              child: PopupMenuButton<String>(
                icon: const Icon(Icons.more_horiz),
                onSelected: (value) async {
                  switch (value) {
                    case 'favorite':
                      final updatedPage =
                          page.copyWith(isFavorite: !page.isFavorite);
                      await ref.read(updatePageUseCaseProvider)(updatedPage);
                      ref.invalidate(pageProvider(pageId));
                      ref.invalidate(allPagesProvider);
                      ref.invalidate(recentPagesProvider);
                      ref.invalidate(favoritePagesProvider);
                      break;
                    case 'use_template':
                      final createUseCase = ref.read(createPageUseCaseProvider);
                      final result = await createUseCase(
                        title: page.title,
                        isTemplate: false,
                        icon: page.icon,
                        coverImage: page.coverImage,
                        parentPageId: page.parentPageId,
                      );
                      final newPage = result.valueOrNull;
                      if (newPage == null) return;

                      final blocks =
                          ref.read(editorStateProvider(pageId)).valueOrNull ??
                              [];
                      final updateBlockUseCase =
                          ref.read(updateBlockUseCaseProvider);

                      final idMap = <String, String>{};
                      for (final b in blocks) {
                        idMap[b.id] = const Uuid().v7();
                      }

                      for (final b in blocks) {
                        final newBlockId = idMap[b.id]!;
                        final newParentId = b.parentBlockId != null
                            ? idMap[b.parentBlockId]
                            : null;

                        final newBlock = b.copyWith(
                          id: newBlockId,
                          pageId: newPage.id,
                          parentBlockId: newParentId,
                          createdAt: DateTime.now(),
                          updatedAt: DateTime.now(),
                        );
                        await updateBlockUseCase(newBlock);
                      }

                      // ignore: unused_result
                      ref.invalidate(allPagesProvider);
                      ref.invalidate(recentPagesProvider);
                      if (context.mounted) {
                        if (onReplacePage != null) {
                          onReplacePage!(newPage.id);
                        } else {
                          context.pushReplacement('/editor/${newPage.id}');
                        }
                      }
                      break;
                    case 'tags':
                      await showModalBottomSheet<void>(
                        context: context,
                        isScrollControlled: true,
                        builder: (context) => TagPickerSheet(pageId: pageId),
                      );
                      break;
                    case 'collections':
                      await showModalBottomSheet<void>(
                        context: context,
                        isScrollControlled: true,
                        builder: (context) =>
                            CollectionPickerSheet(pageId: pageId),
                      );
                      break;
                    case 'alarm':
                      final saved = await showModalBottomSheet<bool>(
                        context: context,
                        isScrollControlled: true,
                        builder: (context) => AlarmPickerSheet(pageId: pageId),
                      );
                      if (saved == true && context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text('Alarm set successfully'),
                          ),
                        );
                      }
                      break;
                    case 'export_md':
                    case 'export_html':
                    case 'export_pdf':
                      final ext = value.split('_')[1];
                      // 1. Unfocus any active editor widget/input to trigger pending updates
                      FocusManager.instance.primaryFocus?.unfocus();

                      // 2. Flush pending editor host changes (adapter + coordinator) if available
                      final flushCallback =
                          ref.read(editorFlushCallbackProvider(pageId));
                      if (flushCallback != null) {
                        await flushCallback();
                      } else {
                        final coordinator =
                            ref.read(editorCoordinatorProvider(pageId));
                        if (coordinator != null) {
                          await coordinator.flush();
                        }
                      }

                      // 3. Fetch latest persisted blocks directly to avoid reading stale state
                      final getBlocksUseCase =
                          ref.read(getPageBlocksUseCaseProvider);
                      final blocksResult = await getBlocksUseCase(pageId);
                      final blocks = blocksResult.isSuccess
                          ? blocksResult.valueOrNull
                          : blocksAsync.valueOrNull;

                      if (blocks != null) {
                        try {
                          final useCase = ref.read(exportUseCaseProvider);
                          await useCase.exportAndShare(page, blocks, ext);
                          if (context.mounted) {
                            final noteTitle =
                                page.title.isEmpty ? 'note' : page.title;
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text(
                                  'Exported $noteTitle to ${ext.toUpperCase()}',
                                ),
                              ),
                            );
                          }
                        } catch (e) {
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text('Export failed: $e'),
                              ),
                            );
                          }
                        }
                      }
                      break;
                    case 'move_to_trash':
                      final canTrash = await SyncGuardDialog.ensureNotSyncing(
                        context,
                        ref,
                        actionDescription: 'move this note to Trash',
                      );
                      if (!canTrash || !context.mounted) return;
                      final messenger = ScaffoldMessenger.maybeOf(context);
                      final unpublishedOk = await ref
                          .read(publishControllerProvider)
                          .unpublishIfPublished(page);
                      final deleteUseCase = ref.read(deletePageUseCaseProvider);
                      await deleteUseCase(pageId);
                      ref.invalidate(allPagesProvider);
                      ref.invalidate(recentPagesProvider);
                      ref.invalidate(favoritePagesProvider);
                      ref.invalidate(deletedPagesProvider);
                      if (!unpublishedOk) {
                        messenger?.showSnackBar(
                          const SnackBar(
                            content: Text(
                              'Moved to Trash, but could not remove its published web link. '
                              'It will be retried when permanently deleted.',
                            ),
                          ),
                        );
                      }
                      if (context.mounted) {
                        if (onPageTrashed != null) {
                          onPageTrashed!();
                        } else {
                          context.pop();
                        }
                      }
                      break;
                  }
                },
                itemBuilder: (context) => [
                  if (page.isTemplate)
                    const PopupMenuItem(
                      value: 'use_template',
                      child: Text('Use Template'),
                    ),
                  PopupMenuItem(
                    value: 'favorite',
                    child: Text(page.isFavorite ? 'Unfavorite' : 'Favorite'),
                  ),
                  const PopupMenuItem(
                    value: 'tags',
                    child: Text('Tags'),
                  ),
                  const PopupMenuItem(
                    value: 'collections',
                    child: Text('Collections'),
                  ),
                  const PopupMenuItem(
                    value: 'alarm',
                    child: Text('Alarm'),
                  ),
                  const PopupMenuDivider(),
                  const PopupMenuItem(
                    value: 'export_md',
                    child: Text('Export as Markdown'),
                  ),
                  const PopupMenuItem(
                    value: 'export_html',
                    child: Text('Export as HTML'),
                  ),
                  const PopupMenuItem(
                    value: 'export_pdf',
                    child: Text('Export as PDF'),
                  ),
                  const PopupMenuDivider(),
                  const PopupMenuItem(
                    value: 'move_to_trash',
                    child: Text(
                      'Move to Trash',
                      style: TextStyle(color: Colors.red),
                    ),
                  ),
                ],
              ),
            );
          },
          loading: () => const SizedBox.shrink(),
          error: (_, __) => const SizedBox.shrink(),
        ),
      ],
    );
  }
}

import 'dart:convert';
import 'dart:io' as io;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../../../core/utils/mime_type_utils.dart';
import '../../../../core/utils/result.dart';
import '../../../../core/router/app_router.dart';
import '../../../../core/router/routes.dart';
import '../../../blocks/domain/entities/block.dart' as entity_block;
import '../../../blocks/presentation/providers/block_providers.dart';
import '../../../editor/domain/models/block_data_models.dart';
import '../../../editor/presentation/providers/editor_state_provider.dart';
import '../../../media/presentation/providers/media_picker_provider.dart';
import '../../../media/presentation/widgets/media_progress_dialog.dart';
import '../../../pages/presentation/providers/page_providers.dart';
import '../../data/services/incoming_share_service.dart';
import '../../domain/models/incoming_share_item.dart';
import '../widgets/incoming_share_note_picker.dart';

final incomingShareServiceProvider = Provider<IncomingShareService>((ref) {
  final service = IncomingShareService();
  ref.onDispose(() => service.dispose());
  return service;
});

final activeEditorPageIdProvider = StateProvider<String?>((ref) => null);

final isDraggingFilesProvider = StateProvider<bool>((ref) => false);

final editorInsertItemCallbackProvider =
    StateProvider.family<Future<void> Function(IncomingShareItem)?, String>(
  (ref, pageId) => null,
);

final incomingShareCoordinatorProvider =
    Provider<IncomingShareCoordinator>((ref) {
  return IncomingShareCoordinator(ref);
});

class IncomingShareCoordinator {
  final Ref _ref;
  final Uuid _uuid = const Uuid();

  IncomingShareCoordinator(this._ref);

  String? getActiveEditorPageId() {
    final activeFromProvider = _ref.read(activeEditorPageIdProvider);
    if (activeFromProvider != null && activeFromProvider.isNotEmpty) {
      return activeFromProvider;
    }
    try {
      final uri = appRouter.routeInformationProvider.value.uri;
      final segments = uri.pathSegments;
      final editorIndex = segments.indexOf('editor');
      if (editorIndex != -1 && segments.length > editorIndex + 1) {
        return segments[editorIndex + 1];
      }
    } catch (_) {}
    return null;
  }

  Future<void> handleIncomingItems(
    BuildContext context,
    List<IncomingShareItem> items,
  ) async {
    if (items.isEmpty) return;

    final activePageId = getActiveEditorPageId();

    if (activePageId == null) {
      // Clear any stale native active-note preference when no editor is open so
      // incoming shares always display the note picker instead of auto-attaching.
      await _ref.read(incomingShareServiceProvider).setActiveNoteId(null);
    }

    final navContext = rootNavigatorKey.currentContext ?? context;
    if (!navContext.mounted) return;

    // Context-sensitive check: If an active/last-opened note is available, attach directly!
    if (activePageId != null) {
      final messenger = ScaffoldMessenger.maybeOf(navContext);
      try {
        // When an active editor hosts `insertIncomingItem`, it shows its own
        // progress dialog per file; otherwise wrap batch import here.
        final hasEditorCallback =
            _ref.read(editorInsertItemCallbackProvider(activePageId)) != null;
        if (hasEditorCallback || !navContext.mounted) {
          await importItemsToPages(
            items: items,
            pageIds: [activePageId],
          );
        } else {
          await MediaSaveProgressDialog.run<void>(
            navContext,
            title: 'Saving attachment...',
            initialMessage: 'Saving to local storage...',
            task: (reportProgress) => importItemsToPages(
              items: items,
              pageIds: [activePageId],
              onProgress: reportProgress,
            ),
          );
        }
        messenger?.showSnackBar(
          SnackBar(
            content: Text(
              'Attached ${items.length} item(s) to current note',
            ),
            duration: const Duration(seconds: 3),
          ),
        );
      } catch (e) {
        messenger?.showSnackBar(
          SnackBar(
            content: Text('Failed to attach items to current note: $e'),
          ),
        );
      }
      return;
    }

    // Otherwise route to the notes list and show the multi-note picker
    if (!navContext.mounted) return;

    // Route to the notes list page when the app router is attached.
    if (rootNavigatorKey.currentContext != null) {
      appRouter.go(Routes.notes);
    }

    // Ensure the note picker always reflects newly created or renamed notes.
    _ref.invalidate(allPagesProvider);
    _ref.invalidate(recentPagesProvider);

    WidgetsBinding.instance.addPostFrameCallback((_) async {
      final currentNavContext = rootNavigatorKey.currentContext ?? navContext;
      if (!currentNavContext.mounted) return;

      await IncomingShareNotePicker.show(
        currentNavContext,
        items: items,
        onConfirm: (selectedPageIds) async {
          try {
            if (currentNavContext.mounted) {
              await MediaSaveProgressDialog.run<void>(
                currentNavContext,
                title: 'Saving attachments...',
                initialMessage: 'Saving to local storage...',
                task: (reportProgress) => importItemsToPages(
                  items: items,
                  pageIds: selectedPageIds,
                  onProgress: reportProgress,
                ),
              );
            } else {
              await importItemsToPages(
                items: items,
                pageIds: selectedPageIds,
              );
            }
            if (currentNavContext.mounted) {
              ScaffoldMessenger.maybeOf(currentNavContext)?.showSnackBar(
                SnackBar(
                  content: Text(
                    'Attached ${items.length} item(s) to ${selectedPageIds.length} note(s)',
                  ),
                  duration: const Duration(seconds: 3),
                ),
              );
            }
          } catch (e) {
            if (currentNavContext.mounted) {
              ScaffoldMessenger.maybeOf(currentNavContext)?.showSnackBar(
                SnackBar(
                  content: Text('Failed to attach items: $e'),
                ),
              );
            }
          }
        },
        onCreateNewNote: () async {
          final firstItem = items.first;
          final noteTitle = firstItem.name.isNotEmpty
              ? 'Shared: ${firstItem.name}'
              : 'Shared Note';

          final createPageUseCase = _ref.read(createPageUseCaseProvider);
          final result = await createPageUseCase(
            title: noteTitle,
            icon: '📥',
          );

          if (result is Success) {
            final newPage = (result as Success).value;
            _ref.invalidate(allPagesProvider);
            _ref.invalidate(recentPagesProvider);
            return newPage.id as String;
          }
          return null;
        },
      );
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  Future<void> importItemsToPages({
    required List<IncomingShareItem> items,
    required List<String> pageIds,
    void Function(double progress, String stage)? onProgress,
  }) async {
    final activePageId = getActiveEditorPageId();
    final totalItems = pageIds.length * items.length;
    var processedItems = 0;
    for (final pageId in pageIds) {
      final insertCallback = activePageId == pageId
          ? _ref.read(editorInsertItemCallbackProvider(pageId))
          : null;
      if (insertCallback != null) {
        for (final item in items) {
          await insertCallback(item);
          processedItems++;
        }
        continue;
      }

      final mediaPicker = _ref.read(mediaPickerProvider);
      final blockRepository = _ref.read(blockRepositoryProvider);
      _ref.invalidate(pageBlocksProvider(pageId));
      final existingBlocks =
          await _ref.read(pageBlocksProvider(pageId).future);
      double nextPosition = existingBlocks.isEmpty
          ? 1000.0
          : (existingBlocks.fold<double>(
                0.0,
                (maxPos, block) =>
                    block.position > maxPos ? block.position : maxPos,
              ) +
              1000.0);

      for (final item in items) {
        final now = DateTime.now().toUtc();
        final blockId = _uuid.v4();

        if (item.type == IncomingShareType.file) {
          if (item.localPath == null) {
            throw StateError('Shared file has no local path: ${item.name}');
          }
          if (!kIsWeb && !await io.File(item.localPath!).exists()) {
            throw StateError(
              'Shared file not found on disk: ${item.localPath}',
            );
          }

          int resolvedSize = item.size ?? 0;
          if (!kIsWeb && resolvedSize <= 0) {
            resolvedSize = await io.File(item.localPath!).length();
          }

          final resolvedMime = MimeTypeUtils.resolve(
            mimeType: item.mimeType,
            filename: item.name,
          );
          final platformFile = PlatformFile(
            name: MimeTypeUtils.ensureExtension(item.name, resolvedMime),
            path: item.localPath,
            size: resolvedSize,
          );

          final baseProgress =
              totalItems > 0 ? processedItems / totalItems : 0.0;
          final span = totalItems > 0 ? 1.0 / totalItems : 1.0;
          final attachment = await mediaPicker.importExternalFile(
            pageId: pageId,
            blockId: blockId,
            file: platformFile,
            mimeType: resolvedMime,
            onProgress: onProgress != null
                ? (p, stage) => onProgress(
                      (baseProgress + (p * span)).clamp(0.0, 1.0),
                      stage,
                    )
                : null,
          );
          processedItems++;

          if (attachment == null) {
            throw StateError(
              'Failed to save shared attachment: ${item.name}',
            );
          }

          final mimeType = attachment.mimeType.toLowerCase();
          String blockType = 'file';
          BlockDataModel dataModel = BlockDataModel.file(
            attachmentId: attachment.id,
            caption: item.name,
          );

          if (mimeType.startsWith('image/')) {
            blockType = 'image';
            dataModel = BlockDataModel.image(
              attachmentId: attachment.id,
              caption: item.name,
            );
          } else if (mimeType.startsWith('video/')) {
            blockType = 'video';
            dataModel = BlockDataModel.video(
              attachmentId: attachment.id,
              caption: item.name,
            );
          } else if (mimeType.startsWith('audio/')) {
            blockType = 'audio';
            dataModel = BlockDataModel.audio(
              attachmentId: attachment.id,
              caption: item.name,
            );
          } else if (mimeType == 'application/pdf') {
            blockType = 'pdf';
            dataModel = BlockDataModel.pdf(
              attachmentId: attachment.id,
              caption: item.name,
            );
          }

          final block = entity_block.Block(
            id: blockId,
            pageId: pageId,
            type: blockType,
            position: nextPosition,
            data: jsonEncode(dataModel.toJson()),
            version: 1,
            deleted: false,
            createdAt: now,
            updatedAt: now,
          );

          final createResult = await blockRepository.createBlock(block);
          if (createResult is Error) {
            throw StateError(
              'Failed to create media block: ${createResult.failure.message}',
            );
          }
          nextPosition += 1000.0;
        } else if (item.type == IncomingShareType.link) {
          final url = item.url ?? item.name;
          final dataModel = BlockDataModel.webLink(url: url);
          final block = entity_block.Block(
            id: blockId,
            pageId: pageId,
            type: 'webLink',
            position: nextPosition,
            data: jsonEncode(dataModel.toJson()),
            version: 1,
            deleted: false,
            createdAt: now,
            updatedAt: now,
          );

          final createResult = await blockRepository.createBlock(block);
          if (createResult is Error) {
            throw StateError(
              'Failed to create webLink block: ${createResult.failure.message}',
            );
          }
          nextPosition += 1000.0;
        } else if (item.type == IncomingShareType.text) {
          final text = item.text ?? item.name;
          final dataModel = BlockDataModel.text(
            spans: [TextSpanData(text: text)],
          );
          final block = entity_block.Block(
            id: blockId,
            pageId: pageId,
            type: 'text',
            position: nextPosition,
            data: jsonEncode(dataModel.toJson()),
            version: 1,
            deleted: false,
            createdAt: now,
            updatedAt: now,
          );

          final createResult = await blockRepository.createBlock(block);
          if (createResult is Error) {
            throw StateError(
              'Failed to create text block: ${createResult.failure.message}',
            );
          }
          nextPosition += 1000.0;
        }
      }

      // Refresh providers for this page
      _ref.invalidate(pageBlocksProvider(pageId));
      _ref.invalidate(editorStateProvider(pageId));
      _ref.invalidate(pageProvider(pageId));
      _ref.invalidate(recentPagesProvider);
      _ref.invalidate(allPagesProvider);
    }
  }
}

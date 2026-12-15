import 'dart:async';
import 'dart:io' as io;
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/services.dart';
import 'package:super_editor/super_editor.dart';

import '../../../../core/utils/mime_type_utils.dart';
import '../../../../core/utils/result.dart';
import '../../../pages/presentation/providers/page_providers.dart';
import 'package:ketion/features/editor/presentation/widgets/ketion_edit_request_handler.dart';
import 'package:ketion/features/editor/presentation/widgets/super_editor_adapter.dart';
import 'editor_identity_registry.dart';
import '../providers/editor_state_provider.dart';
import '../../../blocks/presentation/providers/block_providers.dart';
import '../../domain/commands/change_paragraph_metadata.dart';
import 'ketion_edit_listener.dart';
import 'super_editor_slash_command.dart';
import 'package:ketion/features/editor/presentation/widgets/slash_command_menu.dart';
import 'package:ketion/features/editor/presentation/widgets/page_header.dart';
import '../../../reminders/presentation/providers/reminder_providers.dart';
import '../../../reminders/presentation/widgets/reminder_picker_sheet.dart';
import '../../domain/models/editor_open_target.dart';
import '../../services/editor_persistence_snapshot.dart';
import 'editor_history_controller.dart';
import '../../services/editor_persistence_coordinator.dart';
import 'ketion_slash_command_registry.dart';
import '../../services/editor_persistence_gateway.dart';
import '../../../../core/presentation/widgets/url_input_dialog.dart';
import '../../../pages/presentation/widgets/page_picker_sheet.dart';
import '../../../pages/domain/entities/page.dart' as ketion_pages;
import 'ketion_edit_requests.dart';
import '../../domain/models/media_nodes.dart';
import 'ketion_task_component.dart';
import 'ketion_toggle_component.dart';
import 'ketion_callout_component.dart';
import 'ketion_callout_keyboard_actions.dart';
import 'ketion_toggle_keyboard_actions.dart';
import 'ketion_image_component.dart';
import 'package:ketion/features/editor/presentation/widgets/ketion_media_components.dart';
import '../table/ketion_table_component.dart';
import 'package:file_picker/file_picker.dart';
import 'package:uuid/uuid.dart';
import '../../../media/data/repositories/attachment_repository_impl.dart';
import '../../../media/presentation/widgets/media_progress_dialog.dart';
import '../../../sync/presentation/providers/sync_providers.dart';
import '../../../sync/presentation/widgets/sync_guard_dialog.dart';
import '../../../incoming_share/domain/models/incoming_share_item.dart';
import '../../../incoming_share/presentation/providers/incoming_share_provider.dart';
import 'depth_wrapping_component_builder.dart';
import 'ketion_list_item_component.dart';
import 'floating_toolbar.dart';

class SuperEditorHost extends ConsumerStatefulWidget {
  final String pageId;
  final bool focusTitle;
  final Future<Result<void>> Function(String) onTitleChanged;
  final Future<Result<void>> Function(String) onIconChanged;
  final Future<Result<void>> Function(String?)? onCoverChanged;
  final Future<Result<void>> Function(double)? onCoverPositionChanged;
  final EditorOpenTarget? openTarget;
  final ScrollController? scrollController;
  final bool isKeyboardVisible;

  const SuperEditorHost({
    super.key,
    required this.pageId,
    required this.onTitleChanged,
    required this.onIconChanged,
    this.onCoverChanged,
    this.onCoverPositionChanged,
    this.focusTitle = false,
    this.openTarget,
    this.scrollController,
    this.isKeyboardVisible = false,
  });

  @override
  ConsumerState<SuperEditorHost> createState() => SuperEditorHostState();
}

class SuperEditorHostState extends ConsumerState<SuperEditorHost> {
  late final MutableDocument _document;
  late final MutableDocumentComposer _composer;
  late final Editor _editor;
  late final KetionSuperEditorAdapter _adapter;
  late final SuperEditorSlashCommandController _slashController;
  late final KetionEditListener _editListener;
  late final FocusNode _focusNode;
  late final EditorHistoryController _historyController;
  late final EditorPersistenceCoordinator _coordinator;
  late final ScrollController _internalScrollController;
  bool _isInitialized = false;
  bool _syncGuardDialogOpen = false;

  bool _isSyncBlocked() {
    return ref.read(syncMutexProvider).isSyncing ||
        ref.read(syncControllerProvider).status == SyncUiStatus.syncing;
  }

  Future<void> _handleBlockedMediaDelete(
    String targetNodeId, {
    String? caretAnchorNodeId,
    bool forceReplaceWithEmptyParagraph = false,
  }) async {
    if (_syncGuardDialogOpen || !mounted) return;
    _syncGuardDialogOpen = true;
    try {
      final canDelete = await SyncGuardDialog.ensureNotSyncing(
        context,
        ref,
        actionDescription: 'delete this attachment',
      );
      if (!canDelete || !mounted || !_isInitialized) return;
      _deleteMediaNode(
        targetNodeId,
        caretAnchorNodeId: caretAnchorNodeId,
        forceReplaceWithEmptyParagraph: forceReplaceWithEmptyParagraph,
      );
    } finally {
      _syncGuardDialogOpen = false;
    }
  }

  void _deleteMediaNode(
    String targetNodeId, {
    String? caretAnchorNodeId,
    bool forceReplaceWithEmptyParagraph = false,
  }) {
    final targetNode = _document.getNodeById(targetNodeId);
    if (targetNode == null || !isMediaBlockNode(targetNode)) return;

    final isSoleNode = _document.length <= 1;
    final shouldInsertParagraph = isSoleNode || forceReplaceWithEmptyParagraph;
    final nodeBefore = _document.getNodeBeforeById(targetNodeId);
    final nodeAfter = _document.getNodeAfterById(targetNodeId);

    final requests = <EditRequest>[];
    String? replacementParagraphId;
    if (shouldInsertParagraph) {
      replacementParagraphId = Editor.createNodeId();
      final placementMetadata = <String, dynamic>{
        if (targetNode.metadata.containsKey('depth'))
          'depth': targetNode.metadata['depth'],
        if (targetNode.metadata.containsKey('parentBlockId'))
          'parentBlockId': targetNode.metadata['parentBlockId'],
        if (targetNode.metadata.containsKey('forceRootLevel'))
          'forceRootLevel': targetNode.metadata['forceRootLevel'],
      };
      requests.add(
        InsertNodeAfterNodeRequest(
          existingNodeId: targetNodeId,
          newNode: ParagraphNode(
            id: replacementParagraphId,
            text: AttributedText(),
            metadata: placementMetadata,
          ),
        ),
      );
    }

    requests.add(DeleteNodeRequest(nodeId: targetNodeId));

    DocumentSelection? nextSelection;
    if (replacementParagraphId != null) {
      nextSelection = DocumentSelection.collapsed(
        position: DocumentPosition(
          nodeId: replacementParagraphId,
          nodePosition: const TextNodePosition(offset: 0),
        ),
      );
    } else if (caretAnchorNodeId != null &&
        _document.getNodeById(caretAnchorNodeId) != null) {
      final anchor = _document.getNodeById(caretAnchorNodeId)!;
      nextSelection = DocumentSelection.collapsed(
        position: DocumentPosition(
          nodeId: anchor.id,
          nodePosition: anchor is TextNode
              ? const TextNodePosition(offset: 0)
              : anchor.beginningPosition,
        ),
      );
    } else if (nodeBefore != null) {
      nextSelection = DocumentSelection.collapsed(
        position: DocumentPosition(
          nodeId: nodeBefore.id,
          nodePosition: nodeBefore.endPosition,
        ),
      );
    } else if (nodeAfter != null) {
      nextSelection = DocumentSelection.collapsed(
        position: DocumentPosition(
          nodeId: nodeAfter.id,
          nodePosition: nodeAfter.beginningPosition,
        ),
      );
    }

    if (nextSelection != null) {
      requests.add(
        ChangeSelectionRequest(
          nextSelection,
          SelectionChangeType.deleteContent,
          SelectionReason.userInteraction,
        ),
      );
    }

    _editor.execute(requests);
  }

  ScrollController get scrollController =>
      widget.scrollController ?? _internalScrollController;

  Future<void> flush() async {
    if (!_isInitialized) return;

    // Convert any pending editor changes into persistence mutations.
    await _adapter.flushPendingChanges();

    // Retry mutations that failed during normal background persistence.
    if (_coordinator.hasFailedMutations) {
      final recovered = await _coordinator.retryFailed();

      if (!recovered) {
        throw StateError(
          'Could not save ${_coordinator.failedMutations.length} '
          'editor mutation(s). ${_coordinator.lastError ?? ''}'.trim(),
        );
      }
    }

    // Wait until all accepted mutations are persisted.
    final persisted = await _coordinator.flush();

    if (!persisted || _coordinator.hasPendingMutations) {
      throw StateError(
        'Failed to persist '
        '${_coordinator.failedMutations.length} editor mutation(s). '
        '${_coordinator.lastError ?? ''}'.trim(),
      );
    }
  }

  @visibleForTesting
  MutableDocument get document => _document;

  @visibleForTesting
  Editor get editor => _editor;

  @visibleForTesting
  EditorIdentityRegistry get registry => _adapter.registry;

  @visibleForTesting
  EditorHistoryController get historyController => _historyController;

  @visibleForTesting
  KetionSuperEditorAdapter get adapter => _adapter;

  @visibleForTesting
  MutableDocumentComposer get composer => _composer;

  @override
  void initState() {
    super.initState();
    _composer = MutableDocumentComposer();
    _focusNode = FocusNode();
    _internalScrollController = ScrollController();
    _focusNode.addListener(_handleFocusChange);

    // Defer initialization to avoid state access during initState which can cause
    // Riverpod assertion errors or freezes.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _initEditor();
    });
  }

  void _handleFocusChange() {
    if (!_focusNode.hasFocus && _isInitialized) {
      _adapter.flushPendingChanges();
    }
    if (mounted) {
      setState(() {});
    }
  }

  Future<void> _initEditor() async {
    try {
      ref.invalidate(editorStateProvider(widget.pageId));
      final blocks = await ref.read(editorStateProvider(widget.pageId).future);

      if (!mounted) return;

      final blockRepository = ref.read(blockRepositoryProvider);
      _coordinator = EditorPersistenceCoordinator(
        gateway:
            RepositoryEditorPersistenceGateway(repository: blockRepository),
      );
      ref.read(editorCoordinatorProvider(widget.pageId).notifier).state =
          _coordinator;
      ref.read(editorFlushCallbackProvider(widget.pageId).notifier).state =
          flush;

      final initialSnapshotMap = <String, BlockSnapshot>{};
      for (final block in blocks) {
        initialSnapshotMap[block.id] = BlockSnapshot(
          blockId: block.id,
          pageId: block.pageId,
          version: block.version,
          parentBlockId: block.parentBlockId,
          position: block.position,
          type: block.type,
          createdAt: block.createdAt,
          deleted: false,
        );
      }
      final snapshot =
          EditorPersistenceSnapshot(widget.pageId, initialSnapshotMap);

      _adapter = KetionSuperEditorAdapter(
        pageId: widget.pageId,
        coordinator: _coordinator,
        snapshot: snapshot,
      );

      _document = _adapter.createDocument(blocks);

      final ketionHandler = createKetionRequestHandler(
        registry: _adapter.registry,
        pageId: widget.pageId,
        document: _document,
        composer: _composer,
        coordinator: _coordinator,
        snapshot: snapshot,
        adapter: _adapter,
        isSyncBlocked: _isSyncBlocked,
        onMediaDeleteBlockedBySync: (targetNodeId, {caretAnchorNodeId}) {
          unawaited(
            _handleBlockedMediaDelete(
              targetNodeId,
              caretAnchorNodeId: caretAnchorNodeId,
            ),
          );
        },
        onReminderInserted: (pageId, node) {
          final createReminder = ref.read(createReminderUseCaseProvider);
          final blockId = _adapter.registry.blockIdForNode(node.id);
          createReminder
              .execute(
            pageId: pageId,
            blockId: blockId,
            title: node.title,
            reminderTime: DateTime.parse(node.dueAt),
            timezone: node.timezone,
            recurrenceRule: node.recurrenceRule,
          )
              .then(
            (_) {},
            onError: (Object e) {
              debugPrint('Failed to create reminder: $e');
            },
          );
        },
      );

      _editor = Editor(
        editables: {
          Editor.documentKey: _document,
          Editor.composerKey: _composer,
        },
        requestHandlers: <EditRequestHandler>[
          executeCommandRequestHandler,
          ketionHandler,
          changeParagraphMetadataRequestHandler,
          ...defaultRequestHandlers.cast<EditRequestHandler>(),
        ],
        historyGroupingPolicy: defaultMergePolicy,
        reactionPipeline: List.from(defaultEditorReactions),
        isHistoryEnabled: true,
      );

      _adapter.bind(_document, _editor);

      _editListener = KetionEditListener(
        registry: _adapter.registry,
        document: _document,
        pageId: widget.pageId,
        coordinator: _coordinator,
        snapshot: snapshot,
        onNodeAlreadyMapped: _adapter.invalidateNode,
      );
      _editor.addListener(_editListener);

      _slashController = SuperEditorSlashCommandController(
        document: _document,
        composer: _composer,
        editor: _editor,
        context: () => context,
        optionsBuilder: _slashOptionsFor,
        onDismiss: () => _focusNode.requestFocus(),
        onReminderSlashSelected: () async {
          final saved = await showModalBottomSheet<bool>(
            context: context,
            builder: (context) => ReminderPickerSheet(pageId: widget.pageId),
          );
          if (saved == true && mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text('Reminder set successfully'),
              ),
            );
          }
        },
        onBookmarkSlashSelected: _handleBookmarkSlashSelected,
        onWebBookmarkSlashSelected: _handleWebBookmarkSlashSelected,
        onLinkToPageSlashSelected: _handleLinkToPageSlashSelected,
        onImageSlashSelected: _handleImageSlashSelected,
        onVideoSlashSelected: _handleVideoSlashSelected,
        onAudioSlashSelected: _handleAudioSlashSelected,
        onFileSlashSelected: _handleFileSlashSelected,
        onPdfSlashSelected: _handlePdfSlashSelected,
      );

      _historyController = EditorHistoryController(
        editor: _editor,
        document: _document,
        registry: _adapter.registry,
      );

      if (mounted) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            ref
                .read(editorHistoryControllerProvider(widget.pageId).notifier)
                .state = _historyController;
            if (widget.openTarget?.targetBlockId != null) {
              _scrollToTarget(widget.openTarget!);
            }
          }
        });
        setState(() {
          _isInitialized = true;
        });
        ref
            .read(editorInsertItemCallbackProvider(widget.pageId).notifier)
            .state = insertIncomingItem;
      }
    } catch (e, stack) {
      debugPrint('Ketion _initEditor crashed: $e\n$stack');
    }
  }

  void _replaceSlashWithNode(
    SlashCommandTarget target,
    DocumentNode newNode,
  ) {
    // Preserve the current block's tree placement when replacing it with
    // a media, bookmark, or link node.
    final placementMetadata =
        KetionSlashCommandRegistry.inheritedPlacementMetadata(
      target.nodeId,
      _document,
    );

    final placedNode = newNode.copyWithAddedMetadata(placementMetadata);

    final emptyParagraph = ParagraphNode(
      id: Editor.createNodeId(),
      text: AttributedText(),
      metadata: placementMetadata,
    );

    _editor.execute([
      InsertNodeAfterNodeRequest(
        existingNodeId: target.nodeId,
        newNode: placedNode,
      ),
      InsertNodeAfterNodeRequest(
        existingNodeId: placedNode.id,
        newNode: emptyParagraph,
      ),
      DeleteNodeRequest(nodeId: target.nodeId),
      ChangeSelectionRequest(
        DocumentSelection.collapsed(
          position: DocumentPosition(
            nodeId: emptyParagraph.id,
            nodePosition: emptyParagraph.beginningPosition,
          ),
        ),
        SelectionChangeType.placeCaret,
        SelectionReason.userInteraction,
      ),
    ]);
  }

  Future<void> _handleBookmarkSlashSelected(SlashCommandTarget target) async {
    final url = await UrlInputDialog.show(context, title: 'Add Bookmark');
    if (url != null && mounted) {
      _replaceSlashWithNode(
        target,
        KetionBookmarkNode(id: Editor.createNodeId(), url: url),
      );
      _focusNode.requestFocus();
    }
  }

  Future<void> _handleWebBookmarkSlashSelected(
    SlashCommandTarget target,
  ) async {
    final url = await UrlInputDialog.show(context, title: 'Add Web Bookmark');
    if (url != null && mounted) {
      _replaceSlashWithNode(
        target,
        KetionWebLinkNode(id: Editor.createNodeId(), url: url),
      );
      _focusNode.requestFocus();
    }
  }

  Future<void> _handleLinkToPageSlashSelected(SlashCommandTarget target) async {
    final page = await showModalBottomSheet<ketion_pages.Page>(
      context: context,
      builder: (context) => const PagePickerSheet(),
    );
    if (page != null && mounted) {
      _replaceSlashWithNode(
        target,
        KetionPageLinkNode(id: Editor.createNodeId(), pageId: page.id),
      );
      _focusNode.requestFocus();
    }
  }

  Future<void> _handleMediaSlashSelected(
    SlashCommandTarget target,
    FileType fileType,
    String mimePrefix,
    BlockNode Function(String, String) nodeBuilder, {
    List<String>? allowedExtensions,
  }) async {
    final result = await FilePicker.platform
        .pickFiles(type: fileType, allowedExtensions: allowedExtensions);
    if (result != null && result.files.isNotEmpty && mounted) {
      final file = result.files.first;
      if (file.path == null) return;

      final newNodeId = Editor.createNodeId();
      final newBlockId = const Uuid().v7();

      // Pre-register so the delegating command doesn't overwrite it
      _adapter.registry
          .registerPendingMapping(nodeId: newNodeId, blockId: newBlockId);

      final resolvedMime = MimeTypeUtils.resolve(
        filename: file.name,
        extension: file.extension,
      );
      final effectiveMime = resolvedMime == 'application/octet-stream' &&
              file.extension != null
          ? '$mimePrefix/${file.extension}'
          : resolvedMime;
      final label = mimePrefix == 'image'
          ? 'Saving image...'
          : mimePrefix == 'video'
              ? 'Saving video...'
              : mimePrefix == 'audio'
                  ? 'Saving audio...'
                  : mimePrefix == 'application/pdf'
                      ? 'Saving PDF...'
                      : 'Saving file...';
      final attachment = await MediaSaveProgressDialog.run(
        context,
        title: label,
        initialMessage: 'Saving to local storage...',
        task: (reportProgress) =>
            ref.read(attachmentRepositoryProvider).saveAttachment(
                  pageId: widget.pageId,
                  blockId: newBlockId,
                  sourceFile: file,
                  mimeType: effectiveMime,
                  onProgress: reportProgress,
                ),
      );

      if (mounted) {
        _replaceSlashWithNode(target, nodeBuilder(newNodeId, attachment.id));
        _focusNode.requestFocus();
      }
    } else if (mounted) {
      _focusNode.requestFocus();
    }
  }

  Future<void> _handleImageSlashSelected(SlashCommandTarget target) async {
    return _handleMediaSlashSelected(
      target,
      FileType.image,
      'image',
      (id, attachmentId) => ImageNode(id: id, imageUrl: attachmentId),
    );
  }

  Future<void> _handleVideoSlashSelected(SlashCommandTarget target) async {
    return _handleMediaSlashSelected(
      target,
      FileType.video,
      'video',
      (id, attachmentId) => KetionVideoNode(id: id, attachmentId: attachmentId),
    );
  }

  Future<void> _handleAudioSlashSelected(SlashCommandTarget target) async {
    final isIOS = !kIsWeb && io.Platform.isIOS;
    return _handleMediaSlashSelected(
      target,
      isIOS ? FileType.custom : FileType.audio,
      'audio',
      (id, attachmentId) => KetionAudioNode(id: id, attachmentId: attachmentId),
      allowedExtensions:
          isIOS ? const ['mp3', 'm4a', 'wav', 'aac', 'flac'] : null,
    );
  }

  Future<void> _handleFileSlashSelected(SlashCommandTarget target) async {
    return _handleMediaSlashSelected(target, FileType.any, 'application',
        (id, attachmentId) {
      return KetionFileNode(id: id, attachmentId: attachmentId);
    });
  }

  void _onAddHeading() {
    final targetNodeId = _composer.selection?.extent.nodeId ??
        (_document.isNotEmpty ? _document.last.id : null);
    if (targetNodeId == null) return;
    final requests = KetionSlashCommandRegistry.allCommands
        .firstWhere((c) => c.id == 'h2')
        .getEditRequestsWithDoc(targetNodeId, _document);
    if (requests.isNotEmpty) {
      _editor.execute(requests);
    }
  }

  void _onAddList() {
    final targetNodeId = _composer.selection?.extent.nodeId ??
        (_document.isNotEmpty ? _document.last.id : null);
    if (targetNodeId == null) return;
    final requests = KetionSlashCommandRegistry.allCommands
        .firstWhere((c) => c.id == 'bulleted_list')
        .getEditRequestsWithDoc(targetNodeId, _document);
    if (requests.isNotEmpty) {
      _editor.execute(requests);
    }
  }

  Future<void> _onAddImage() async {
    final targetNodeId = _composer.selection?.extent.nodeId ??
        (_document.isNotEmpty ? _document.last.id : null);
    if (targetNodeId == null) return;

    final result = await FilePicker.platform.pickFiles(type: FileType.image);
    if (result != null && result.files.isNotEmpty && mounted) {
      final file = result.files.first;
      if (file.path == null) return;

      final newNodeId = Editor.createNodeId();
      final newBlockId = const Uuid().v7();
      _adapter.registry
          .registerPendingMapping(nodeId: newNodeId, blockId: newBlockId);

      final resolvedMime = MimeTypeUtils.resolve(
        filename: file.name,
        extension: file.extension,
      );
      final attachment = await MediaSaveProgressDialog.run(
        context,
        title: 'Saving image...',
        initialMessage: 'Saving to local storage...',
        task: (reportProgress) =>
            ref.read(attachmentRepositoryProvider).saveAttachment(
                  pageId: widget.pageId,
                  blockId: newBlockId,
                  sourceFile: file,
                  mimeType: resolvedMime == 'application/octet-stream'
                      ? 'image/${file.extension ?? 'jpeg'}'
                      : resolvedMime,
                  onProgress: reportProgress,
                ),
      );

      if (mounted) {
        final placementMetadata =
            KetionSlashCommandRegistry.inheritedPlacementMetadata(
          targetNodeId,
          _document,
        );
        final imageNode = ImageNode(
          id: newNodeId,
          imageUrl: attachment.id,
          metadata: placementMetadata,
        );
        final emptyParagraph = ParagraphNode(
          id: Editor.createNodeId(),
          text: AttributedText(),
          metadata: placementMetadata,
        );
        _editor.execute([
          InsertNodeAfterNodeRequest(
            existingNodeId: targetNodeId,
            newNode: imageNode,
          ),
          InsertNodeAfterNodeRequest(
            existingNodeId: imageNode.id,
            newNode: emptyParagraph,
          ),
          ChangeSelectionRequest(
            DocumentSelection.collapsed(
              position: DocumentPosition(
                nodeId: emptyParagraph.id,
                nodePosition: emptyParagraph.beginningPosition,
              ),
            ),
            SelectionChangeType.placeCaret,
            SelectionReason.userInteraction,
          ),
        ]);
        _focusNode.requestFocus();
      }
    }
  }

  Future<void> _onAddFile() async {
    final targetNodeId = _composer.selection?.extent.nodeId ??
        (_document.isNotEmpty ? _document.last.id : null);
    if (targetNodeId == null) return;

    final result = await FilePicker.platform.pickFiles(type: FileType.any);
    if (result != null && result.files.isNotEmpty && mounted) {
      final file = result.files.first;
      if (file.path == null) return;

      final newNodeId = Editor.createNodeId();
      final newBlockId = const Uuid().v7();
      _adapter.registry
          .registerPendingMapping(nodeId: newNodeId, blockId: newBlockId);

      final mimeType = MimeTypeUtils.resolve(
        filename: file.name,
        extension: file.extension,
      );

      final attachment = await MediaSaveProgressDialog.run(
        context,
        title: 'Saving file...',
        initialMessage: 'Saving to local storage...',
        task: (reportProgress) =>
            ref.read(attachmentRepositoryProvider).saveAttachment(
                  pageId: widget.pageId,
                  blockId: newBlockId,
                  sourceFile: file,
                  mimeType: mimeType,
                  onProgress: reportProgress,
                ),
      );

      if (mounted) {
        final placementMetadata =
            KetionSlashCommandRegistry.inheritedPlacementMetadata(
          targetNodeId,
          _document,
        );
        final fileNode = KetionFileNode(
          id: newNodeId,
          attachmentId: attachment.id,
          metadata: placementMetadata,
        );
        final emptyParagraph = ParagraphNode(
          id: Editor.createNodeId(),
          text: AttributedText(),
          metadata: placementMetadata,
        );
        _editor.execute([
          InsertNodeAfterNodeRequest(
            existingNodeId: targetNodeId,
            newNode: fileNode,
          ),
          InsertNodeAfterNodeRequest(
            existingNodeId: fileNode.id,
            newNode: emptyParagraph,
          ),
          ChangeSelectionRequest(
            DocumentSelection.collapsed(
              position: DocumentPosition(
                nodeId: emptyParagraph.id,
                nodePosition: emptyParagraph.beginningPosition,
              ),
            ),
            SelectionChangeType.placeCaret,
            SelectionReason.userInteraction,
          ),
        ]);
        _focusNode.requestFocus();
      }
    }
  }

  Future<void> _handlePdfSlashSelected(SlashCommandTarget target) async {
    return _handleMediaSlashSelected(
      target,
      FileType.custom,
      'application/pdf',
      (id, attachmentId) {
        return KetionPdfNode(id: id, attachmentId: attachmentId);
      },
      allowedExtensions: ['pdf'],
    );
  }

  Future<void> insertIncomingItem(IncomingShareItem item) async {
    if (!_isInitialized) return;

    final targetNodeId = _composer.selection?.extent.nodeId ??
        (_document.isNotEmpty ? _document.last.id : null);

    final placementMetadata = targetNodeId != null
        ? KetionSlashCommandRegistry.inheritedPlacementMetadata(
            targetNodeId,
            _document,
          )
        : <String, dynamic>{};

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
      final mimeType = MimeTypeUtils.resolve(
        mimeType: item.mimeType,
        filename: item.name,
      );
      final file = PlatformFile(
        name: MimeTypeUtils.ensureExtension(item.name, mimeType),
        path: item.localPath,
        size: resolvedSize,
      );

      final newNodeId = Editor.createNodeId();
      final newBlockId = const Uuid().v7();
      _adapter.registry
          .registerPendingMapping(nodeId: newNodeId, blockId: newBlockId);
      final saveLabel = mimeType.toLowerCase().startsWith('video/')
          ? 'Saving video...'
          : mimeType.toLowerCase().startsWith('image/')
              ? 'Saving image...'
              : 'Saving attachment...';
      final attachment = mounted
          ? await MediaSaveProgressDialog.run(
              context,
              title: saveLabel,
              initialMessage: 'Saving to local storage...',
              task: (reportProgress) =>
                  ref.read(attachmentRepositoryProvider).saveAttachment(
                        pageId: widget.pageId,
                        blockId: newBlockId,
                        sourceFile: file,
                        mimeType: mimeType,
                        onProgress: reportProgress,
                      ),
            )
          : await ref.read(attachmentRepositoryProvider).saveAttachment(
                pageId: widget.pageId,
                blockId: newBlockId,
                sourceFile: file,
                mimeType: mimeType,
              );

      final lowerMime = attachment.mimeType.toLowerCase();
      final BlockNode node;
      if (lowerMime.startsWith('image/')) {
        node = ImageNode(
          id: newNodeId,
          imageUrl: attachment.id,
          metadata: placementMetadata,
        );
      } else if (lowerMime.startsWith('video/')) {
        node = KetionVideoNode(
          id: newNodeId,
          attachmentId: attachment.id,
          metadata: placementMetadata,
        );
      } else if (lowerMime.startsWith('audio/')) {
        node = KetionAudioNode(
          id: newNodeId,
          attachmentId: attachment.id,
          metadata: placementMetadata,
        );
      } else if (lowerMime == 'application/pdf') {
        node = KetionPdfNode(
          id: newNodeId,
          attachmentId: attachment.id,
          metadata: placementMetadata,
        );
      } else {
        node = KetionFileNode(
          id: newNodeId,
          attachmentId: attachment.id,
          metadata: placementMetadata,
        );
      }

      final emptyParagraph = ParagraphNode(
        id: Editor.createNodeId(),
        text: AttributedText(),
        metadata: placementMetadata,
      );

      _editor.execute([
        if (targetNodeId != null)
          InsertNodeAfterNodeRequest(
            existingNodeId: targetNodeId,
            newNode: node,
          )
        else
          InsertNodeAtIndexRequest(
            newNode: node,
            nodeIndex: 0,
          ),
        InsertNodeAfterNodeRequest(
          existingNodeId: node.id,
          newNode: emptyParagraph,
        ),
        ChangeSelectionRequest(
          DocumentSelection.collapsed(
            position: DocumentPosition(
              nodeId: emptyParagraph.id,
              nodePosition: emptyParagraph.beginningPosition,
            ),
          ),
          SelectionChangeType.placeCaret,
          SelectionReason.userInteraction,
        ),
      ]);
    } else if (item.type == IncomingShareType.link) {
      final newNodeId = Editor.createNodeId();
      final newBlockId = const Uuid().v7();
      _adapter.registry
          .registerPendingMapping(nodeId: newNodeId, blockId: newBlockId);

      final node = KetionWebLinkNode(
        id: newNodeId,
        url: item.url ?? item.name,
        metadata: placementMetadata,
      );
      final emptyParagraph = ParagraphNode(
        id: Editor.createNodeId(),
        text: AttributedText(),
        metadata: placementMetadata,
      );

      _editor.execute([
        if (targetNodeId != null)
          InsertNodeAfterNodeRequest(
            existingNodeId: targetNodeId,
            newNode: node,
          )
        else
          InsertNodeAtIndexRequest(
            newNode: node,
            nodeIndex: 0,
          ),
        InsertNodeAfterNodeRequest(
          existingNodeId: node.id,
          newNode: emptyParagraph,
        ),
        ChangeSelectionRequest(
          DocumentSelection.collapsed(
            position: DocumentPosition(
              nodeId: emptyParagraph.id,
              nodePosition: emptyParagraph.beginningPosition,
            ),
          ),
          SelectionChangeType.placeCaret,
          SelectionReason.userInteraction,
        ),
      ]);
    } else if (item.type == IncomingShareType.text) {
      final newNodeId = Editor.createNodeId();
      final newBlockId = const Uuid().v7();
      _adapter.registry
          .registerPendingMapping(nodeId: newNodeId, blockId: newBlockId);

      final text = item.text ?? item.name;
      final node = ParagraphNode(
        id: newNodeId,
        text: AttributedText(text),
        metadata: placementMetadata,
      );

      _editor.execute([
        if (targetNodeId != null)
          InsertNodeAfterNodeRequest(
            existingNodeId: targetNodeId,
            newNode: node,
          )
        else
          InsertNodeAtIndexRequest(
            newNode: node,
            nodeIndex: 0,
          ),
        ChangeSelectionRequest(
          DocumentSelection.collapsed(
            position: DocumentPosition(
              nodeId: node.id,
              nodePosition: node.endPosition,
            ),
          ),
          SelectionChangeType.placeCaret,
          SelectionReason.userInteraction,
        ),
      ]);
    }

    if (mounted) {
      _focusNode.requestFocus();
    }
  }

  void _scrollToTarget(EditorOpenTarget target) {
    if (target.targetBlockId == null) return;

    final nodeId = _adapter.registry.nodeIdForBlock(target.targetBlockId!);
    if (nodeId == null) return;

    _editor.execute([
      ChangeSelectionRequest(
        DocumentSelection.collapsed(
          position: DocumentPosition(
            nodeId: nodeId,
            nodePosition: TextNodePosition(offset: target.textOffset ?? 0),
          ),
        ),
        SelectionChangeType.placeCaret,
        SelectionReason.userInteraction,
      ),
    ]);

    _focusNode.requestFocus();
  }

  @override
  void deactivate() {
    final pageId = widget.pageId;
    final coordNotifier = ref.read(editorCoordinatorProvider(pageId).notifier);
    final flushNotifier = ref.read(editorFlushCallbackProvider(pageId).notifier);
    final insertNotifier =
        ref.read(editorInsertItemCallbackProvider(pageId).notifier);
    final isInitialized = _isInitialized;
    final currentCoordinator = isInitialized ? _coordinator : null;

    Future.microtask(() {
      try {
        if (coordNotifier.mounted) {
          if (currentCoordinator != null &&
              coordNotifier.state == currentCoordinator) {
            coordNotifier.state = null;
          }
        }
        if (flushNotifier.mounted) {
          if (flushNotifier.state == flush) {
            flushNotifier.state = null;
          }
        }
        if (insertNotifier.mounted) {
          if (insertNotifier.state == insertIncomingItem) {
            insertNotifier.state = null;
          }
        }
      } catch (_) {}
    });
    super.deactivate();
  }

  @override
  void dispose() {
    if (_isInitialized) {
      if (_coordinator.hasPendingMutations) {
        debugPrint(
          'WARNING: Disposing editor with unsaved mutations: '
          '${_coordinator.failedMutations.length} failed, '
          'pending=${_coordinator.hasPendingMutations}',
        );
      }

      _editor.removeListener(_editListener);
      _slashController.dispose();
      _historyController.dispose();
      _adapter.dispose();
      _coordinator.close();
    }

    _focusNode.removeListener(_handleFocusChange);
    _focusNode.dispose();
    _composer.dispose();
    _internalScrollController.dispose();

    super.dispose();
  }

  @visibleForTesting
  List<SlashCommandOption> getSlashOptionsForTesting(String query) =>
      _slashOptionsFor(query);

  @visibleForTesting
  SuperEditorSlashCommandController get slashCommandController =>
      _slashController;

  List<SlashCommandOption> _slashOptionsFor(String query) {
    return KetionSlashCommandRegistry.getOptionsForQuery(query);
  }

  @override
  Widget build(BuildContext context) {
    if (!_isInitialized) {
      return const Center(child: CircularProgressIndicator());
    }

    // Keep the editorStateProvider alive while the editor is open
    ref.watch(editorStateProvider(widget.pageId));

    final pageAsync = ref.watch(pageProvider(widget.pageId));
    final page = pageAsync.valueOrNull;
    if (page == null) return const SizedBox.shrink();

    final isDesktop = Theme.of(context).platform == TargetPlatform.windows ||
        Theme.of(context).platform == TargetPlatform.macOS ||
        Theme.of(context).platform == TargetPlatform.linux;
    final showToolbar =
        !isDesktop || _focusNode.hasFocus || widget.isKeyboardVisible;

    return Stack(
      children: [
        Focus(
          canRequestFocus: false,
          skipTraversal: true,
          onFocusChange: (hasFocus) {
            if (!hasFocus) {
              _adapter.flushPendingChanges();
            }
          },
          onKeyEvent: (node, event) {
            if (event is KeyDownEvent || event is KeyRepeatEvent) {
              final focusedWidget =
                  FocusManager.instance.primaryFocus?.context?.widget;
              final isInsideNativeTextField = focusedWidget is EditableText;

              if (!isInsideNativeTextField) {
                final hardwareKeyboard = HardwareKeyboard.instance;
                final isPrimaryShortcut = hardwareKeyboard.isMetaPressed ||
                    hardwareKeyboard.isControlPressed;

                if (isPrimaryShortcut &&
                    !hardwareKeyboard.isAltPressed &&
                    event.logicalKey == LogicalKeyboardKey.keyZ) {
                  if (hardwareKeyboard.isShiftPressed) {
                    _historyController.redo();
                  } else {
                    _historyController.undo();
                  }
                  return KeyEventResult.handled;
                }
                if (isPrimaryShortcut &&
                    !hardwareKeyboard.isAltPressed &&
                    !hardwareKeyboard.isShiftPressed &&
                    event.logicalKey == LogicalKeyboardKey.keyY) {
                  _historyController.redo();
                  return KeyEventResult.handled;
                }
              }

              if (_slashController.handleKeyEvent(event)) {
                return KeyEventResult.handled;
              }
            }
            return KeyEventResult.ignored;
          },
      child: CustomScrollView(
        controller: scrollController,
        slivers: [
          SliverToBoxAdapter(
            child: Padding(
              padding:
                  const EdgeInsets.symmetric(horizontal: 24.0, vertical: 16.0),
              child: PageHeader(
                page: page,
                focusTitle: widget.focusTitle,
                onTitleChanged: widget.onTitleChanged,
                onIconChanged: widget.onIconChanged,
                onCoverChanged: widget.onCoverChanged,
                onCoverPositionChanged: widget.onCoverPositionChanged,
              ),
            ),
          ),
          SuperEditor(
            scrollController: scrollController,
            editor: _editor,
            focusNode: _focusNode,
            contentTapDelegateFactories: [
              superEditorLaunchLinkTapHandlerFactory,
              (_) => ToggleExitTapDelegate(
                    editor: _editor,
                    document: _document,
                  ),
            ],
              stylesheet: (Theme.of(context).brightness == Brightness.dark
                      ? defaultStylesheet.copyWith(
                          addRulesAfter: [
                            StyleRule(
                              BlockSelector.all,
                              (doc, docNode) {
                                return {
                                  'textStyle': const TextStyle(
                                    color: Color(0xFFCCCCCC),
                                    height: 1.4,
                                  ),
                                };
                              },
                            ),
                            StyleRule(
                              const BlockSelector('paragraph'),
                              (doc, docNode) {
                                return {
                                  'textStyle': const TextStyle(
                                    fontSize: 18,
                                  ),
                                };
                              },
                            ),
                            StyleRule(
                              const BlockSelector('header1'),
                              (doc, docNode) {
                                return {
                                  'textStyle': const TextStyle(
                                    fontSize: 32,
                                    fontWeight: FontWeight.bold,
                                  ),
                                };
                              },
                            ),
                            StyleRule(
                              const BlockSelector('header2'),
                              (doc, docNode) {
                                return {
                                  'textStyle': const TextStyle(
                                    fontSize: 24,
                                    fontWeight: FontWeight.bold,
                                  ),
                                };
                              },
                            ),
                            StyleRule(
                              const BlockSelector('header3'),
                              (doc, docNode) {
                                return {
                                  'textStyle': const TextStyle(
                                    fontSize: 20,
                                    fontWeight: FontWeight.bold,
                                  ),
                                };
                              },
                            ),
                            StyleRule(
                              const BlockSelector('listItem'),
                              (doc, docNode) {
                                return {
                                  'textStyle': const TextStyle(
                                    fontSize: 18,
                                  ),
                                };
                              },
                            ),
                            StyleRule(
                              const BlockSelector('task'),
                              (doc, docNode) {
                                return {
                                  'textStyle': const TextStyle(
                                    fontSize: 18,
                                  ),
                                };
                              },
                            ),
                          ],
                        )
                      : defaultStylesheet)
                  .copyWith(
                addRulesAfter: [
                  StyleRule(
                    const BlockSelector('task'),
                    (doc, docNode) {
                      return {
                        'padding':
                            const CascadingPadding.only(top: 0, bottom: 0),
                      };
                    },
                  ),
                  StyleRule(
                    const BlockSelector('blockquote'),
                    (doc, docNode) {
                      return {
                        'padding': const CascadingPadding.only(
                          top: 8,
                          bottom: 8,
                          left: 16,
                        ),
                        'textStyle': const TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w400,
                          fontStyle: FontStyle.italic,
                          height: 1.5,
                        ),
                      };
                    },
                  ),
                  StyleRule(
                    const BlockSelector('code'),
                    (doc, docNode) {
                      return {
                        'padding': const CascadingPadding.all(16),
                        'textStyle': const TextStyle(
                          fontFamily: 'monospace',
                          fontSize: 16,
                        ),
                      };
                    },
                  ),
                ],
                documentPadding: const EdgeInsets.symmetric(
                  horizontal: 24.0,
                  vertical: 16.0,
                ),
              ),
              componentBuilders: [
                KetionToggleComponentBuilder(
                  _editor,
                  registry: _adapter.registry,
                ),
                const KetionCalloutComponentBuilder(),
                KetionTaskComponentBuilder(_editor),
                KetionImageComponentBuilder(_editor),
                KetionVideoComponentBuilder(_editor),
                const KetionAudioComponentBuilder(),
                const KetionPdfComponentBuilder(),
                const KetionFileComponentBuilder(),
                const KetionBookmarkComponentBuilder(),
                KetionTableComponentBuilder(_editor),
                const KetionPageLinkComponentBuilder(),
                const KetionWebLinkComponentBuilder(),
                KetionReminderComponentBuilder(_editor),
                const KetionListItemComponentBuilder(),
                ...defaultComponentBuilders,
              ]
                  .map(
                    (b) => DepthWrappingComponentBuilder(
                      b,
                      _editor.document,
                      editor: _editor,
                      composer: _composer,
                    ),
                  )
                  .toList(),
              documentOverlayBuilders: [
                const SuperEditorIosToolbarFocalPointDocumentLayerBuilder(),
                const SuperEditorIosHandlesDocumentLayerBuilder(),
                const SuperEditorAndroidToolbarFocalPointDocumentLayerBuilder(),
                const SuperEditorAndroidHandlesDocumentLayerBuilder(),
                DefaultCaretOverlayBuilder(
                  caretStyle: CaretStyle(
                    width: 2,
                    color: Theme.of(context).brightness == Brightness.dark
                        ? Colors.white
                        : Colors.black,
                  ),
                ),
              ],
              keyboardActions: [
                ({required editContext, required keyEvent}) {
                  if (!_isInitialized) {
                    return ExecutionInstruction.continueExecution;
                  }
                  if (_slashController.handleKeyEvent(keyEvent)) {
                    return ExecutionInstruction.haltExecution;
                  }
                  return ExecutionInstruction.continueExecution;
                },
                ({required editContext, required keyEvent}) {
                  if (!_isInitialized) {
                    return ExecutionInstruction.continueExecution;
                  }
                  if (keyEvent is! KeyDownEvent &&
                      keyEvent is! KeyRepeatEvent) {
                    return ExecutionInstruction.continueExecution;
                  }
                  final hardwareKeyboard = HardwareKeyboard.instance;
                  final isPrimaryShortcut = hardwareKeyboard.isMetaPressed ||
                      hardwareKeyboard.isControlPressed;
                  if (!isPrimaryShortcut || hardwareKeyboard.isAltPressed) {
                    return ExecutionInstruction.continueExecution;
                  }
                  if (keyEvent.logicalKey == LogicalKeyboardKey.keyZ) {
                    if (hardwareKeyboard.isShiftPressed) {
                      _historyController.redo();
                    } else {
                      _historyController.undo();
                    }
                    return ExecutionInstruction.haltExecution;
                  }
                  if (keyEvent.logicalKey == LogicalKeyboardKey.keyY &&
                      !hardwareKeyboard.isShiftPressed) {
                    _historyController.redo();
                    return ExecutionInstruction.haltExecution;
                  }
                  return ExecutionInstruction.continueExecution;
                },
                indentParagraphWhenTabPressed,
                unindentParagraphWhenShiftTabPressed,
                unindentParagraphWhenBackspacePressed,
                unindentParagraphWhenEnterPressedOnEmpty,
                ({required editContext, required keyEvent}) =>
                    splitToggleWhenEnterPressed(
                      editContext: editContext,
                      keyEvent: keyEvent,
                      registry: _adapter.registry,
                    ),
                ({required editContext, required keyEvent}) =>
                    exitToggleBodyWhenEscapePressed(
                      editContext: editContext,
                      keyEvent: keyEvent,
                      registry: _adapter.registry,
                    ),
                splitCalloutWhenEnterPressed,
                convertCalloutToParagraphWhenBackspacePressed,
                ({required editContext, required keyEvent}) {
                  if (!_isInitialized) {
                    return ExecutionInstruction.continueExecution;
                  }
                  if (keyEvent is! KeyDownEvent &&
                      keyEvent is! KeyRepeatEvent) {
                    return ExecutionInstruction.continueExecution;
                  }
                  if (keyEvent.logicalKey != LogicalKeyboardKey.backspace) {
                    return ExecutionInstruction.continueExecution;
                  }
                  final hw = HardwareKeyboard.instance;
                  if (hw.isControlPressed ||
                      hw.isMetaPressed ||
                      hw.isAltPressed) {
                    return ExecutionInstruction.continueExecution;
                  }
                  final target = resolveMediaBlockBackspaceTarget(
                    editContext.document,
                    editContext.composer.selection,
                  );
                  if (target == null) {
                    return ExecutionInstruction.continueExecution;
                  }
                  if (_isSyncBlocked()) {
                    unawaited(
                      _handleBlockedMediaDelete(
                        target.targetNodeId,
                        caretAnchorNodeId: target.caretAnchorNodeId,
                        forceReplaceWithEmptyParagraph:
                            target.forceReplaceWithEmptyParagraph,
                      ),
                    );
                    return ExecutionInstruction.haltExecution;
                  }
                  _deleteMediaNode(
                    target.targetNodeId,
                    caretAnchorNodeId: target.caretAnchorNodeId,
                    forceReplaceWithEmptyParagraph:
                        target.forceReplaceWithEmptyParagraph,
                  );
                  return ExecutionInstruction.haltExecution;
                },
                ...defaultKeyboardActions,
              ],
            ),
            SliverToBoxAdapter(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () {
                  if (_document.isNotEmpty) {
                    final lastNode = _document.last;
                    _editor.execute([
                      ChangeSelectionRequest(
                        DocumentSelection.collapsed(
                          position: DocumentPosition(
                            nodeId: lastNode.id,
                            nodePosition: lastNode is TextNode
                                ? lastNode.endPosition
                                : const UpstreamDownstreamNodePosition
                                    .downstream(),
                          ),
                        ),
                        SelectionChangeType.placeCaret,
                        SelectionReason.userInteraction,
                      ),
                    ]);
                  }
                  _focusNode.requestFocus();
                },
                child: SizedBox(height: showToolbar ? 180 : 120),
              ),
            ),
          ],
        ),
      ),
      if (showToolbar)
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          child: FloatingToolbar(
            onAddHeading: _onAddHeading,
            onAddList: _onAddList,
            onAddImage: _onAddImage,
            onAddFile: _onAddFile,
            onHideKeyboard: () {
              _focusNode.unfocus();
              FocusScope.of(context).unfocus();
            },
          ),
        ),
    ],
  );
  }
}

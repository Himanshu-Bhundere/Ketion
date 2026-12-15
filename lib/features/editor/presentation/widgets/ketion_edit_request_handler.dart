import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:ketion/features/editor/presentation/widgets/convert_paragraph_to_callout.dart';
import 'package:super_editor/super_editor.dart';
import 'package:uuid/uuid.dart';
import 'ketion_callout_node.dart';

import '../../domain/services/block_data_serializer.dart';
import '../../domain/services/sibling_position_manager.dart';

import '../../services/editor_persistence_coordinator.dart';
import '../../services/editor_persistence_mutations.dart'
    as persistence_mutations;
import '../../services/editor_persistence_snapshot.dart';
import '../../services/structural_mutation_builder.dart';
import 'editor_identity_registry.dart';
import 'semantic_mutation.dart';
import 'super_editor_adapter.dart';
import '../../domain/commands/change_paragraph_metadata.dart';
import '../../domain/models/media_nodes.dart';
import '../../domain/commands/insert_reminder_request.dart';
import 'ketion_edit_requests.dart';
import 'ketion_toggle_component.dart';
import 'ketion_toggle_keyboard_actions.dart';
import 'depth_wrapping_component_builder.dart';
import '../table/ketion_table_node.dart';
import '../../domain/services/block_tree_service.dart';

/// Creates the Ketion semantic EditRequestHandler.
///
/// This handler is placed **first** in the Editor's requestHandlers list.
/// For structural EditRequests (split, merge, delete, insert), it:
/// 1. Translates the request into a SemanticMutation (determines intent + IDs)
/// 2. If identity cannot be determined: returns a FizzleCommand (does not execute)
/// 3. Returns a KetionDelegatingCommand that:
///    a. Delegates to the original Super Editor command
///    b. After successful document mutation, builds and queues the persistence mutation synchronously
///    c. Applies the mutation to the local persistence snapshot if enqueued successfully
EditRequestHandler createKetionRequestHandler({
  required EditorIdentityRegistry registry,
  required String pageId,
  required MutableDocument document,
  required MutableDocumentComposer composer,
  required EditorPersistenceCoordinator coordinator,
  required EditorPersistenceSnapshot snapshot,
  required KetionSuperEditorAdapter adapter,
  void Function(String, KetionReminderNode)? onReminderInserted,
  bool Function()? isSyncBlocked,
  void Function(String targetNodeId, {String? caretAnchorNodeId})?
      onMediaDeleteBlockedBySync,
}) {
  final persistence = _KetionPersistenceSupport(
    registry: registry,
    pageId: pageId,
    document: document,
    composer: composer,
    coordinator: coordinator,
    snapshot: snapshot,
    adapter: adapter,
  );

  return (Editor editor, EditRequest request) {
    // Android IMEs submit Enter as InsertNewlineAtCaretRequest, without a
    // hardware KeyEvent. The keyboard action in ketion_toggle_keyboard_actions
    // therefore cannot see that path. Intercept it here, before SuperEditor
    // falls back to splitting the toggle into an ordinary sibling paragraph.
    final toggleChildCommand =
        _buildToggleChildInsertionCommand(editor, request, persistence);
    if (toggleChildCommand != null) {
      adapter.flushPendingChanges();
      return toggleChildCommand;
    }

    // Intercept newline requests on lists and checklists (across Windows,
    // Android, and iOS, both at root and inside toggles/nested sub-lists) so
    // continuation preserves type, indent, depth, parentBlockId, and syncs
    // persistence without falling back to plain paragraphs.
    final listOrTaskNewlineCommand =
        _buildListOrTaskNewlineCommand(editor, request, persistence);
    if (listOrTaskNewlineCommand != null) {
      adapter.flushPendingChanges();
      return listOrTaskNewlineCommand;
    }

    // Intercept mobile IME newlines inside callouts so they go through
    // SplitCalloutCommand and semantic persistence instead of falling back to
    // SuperEditor's default SplitParagraphCommand.
    if (request is InsertNewlineAtCaretRequest) {
      final sel = editor.composer.selection;
      final node =
          sel != null ? editor.document.getNodeById(sel.extent.nodeId) : null;
      if (sel != null && sel.isCollapsed && node is KetionCalloutNode) {
        adapter.flushPendingChanges();
        final identityError = _validateIdentity(
          SplitBlockMutation(
            originalNodeId: node.id,
            newNodeId: request.newNodeId,
          ),
          registry,
          snapshot,
        );
        if (identityError != null) {
          debugPrint('KETION: Cannot split callout: $identityError');
          return _FizzleCommand(reason: identityError);
        }
        final pos = sel.extent.nodePosition;
        final splitOffset =
            pos is TextNodePosition ? pos.offset : node.text.length;
        return _KetionDelegatingCommand(
          mutation: SplitBlockMutation(
            originalNodeId: node.id,
            newNodeId: request.newNodeId,
          ),
          originalRequest: SplitCalloutRequest(
            nodeId: node.id,
            newNodeId: request.newNodeId,
            splitOffset: splitOffset,
          ),
          persistence: persistence,
        );
      }
    }

    // Intercept mobile IME and programmatic Backspace / replace requests on
    // image, video, audio, PDF, and file blocks so they delete cleanly with
    // semantic persistence (instead of hitting SuperEditor's BlockNode bug or
    // bypassing Ketion's delete mutations).
    final mediaBackspaceCommand = _buildMediaBlockBackspaceCommand(
      editor,
      request,
      persistence,
      isSyncBlocked: isSyncBlocked,
      onMediaDeleteBlockedBySync: onMediaDeleteBlockedBySync,
    );
    if (mediaBackspaceCommand != null) {
      return mediaBackspaceCommand;
    }

    // Let all requests pass through to semantic translation

    final mutation = _translateRequest(request, registry);
    if (mutation == null) {
      // Non-structural request → let default handler chain process it
      return null;
    }

    adapter.flushPendingChanges();

    // Verify identity can be determined before executing
    final identityError = _validateIdentity(mutation, registry, snapshot);
    if (identityError != null) {
      debugPrint('KETION: Cannot execute structural request: $identityError');
      return _FizzleCommand(reason: identityError);
    }

    // Return a delegating command that executes the SE command
    // and then persists the result to Ketion
    return _KetionDelegatingCommand(
      mutation: mutation,
      originalRequest: request,
      persistence: persistence,
      onReminderInserted: onReminderInserted,
    );
  };
}

/// Target resolved when Backspace should delete an embedded media/file block.
class MediaBlockBackspaceTarget {
  final String targetNodeId;
  final String? caretAnchorNodeId;
  final bool forceReplaceWithEmptyParagraph;

  const MediaBlockBackspaceTarget({
    required this.targetNodeId,
    this.caretAnchorNodeId,
    this.forceReplaceWithEmptyParagraph = false,
  });
}

/// Returns true when [node] is an embedded media or file block node.
bool isMediaBlockNode(DocumentNode node) {
  return node is ImageNode ||
      node is KetionVideoNode ||
      node is KetionAudioNode ||
      node is KetionPdfNode ||
      node is KetionFileNode;
}

/// Resolves which media block a Backspace action should delete for [selection],
/// or returns `null` if standard editing behavior should continue.
MediaBlockBackspaceTarget? resolveMediaBlockBackspaceTarget(
  Document document,
  DocumentSelection? selection, {
  DocumentNode? explicitNode,
}) {
  if (selection == null) {
    return null;
  }

  if (!selection.isCollapsed) {
    if (selection.base.nodeId == selection.extent.nodeId) {
      final node =
          explicitNode ?? document.getNodeById(selection.extent.nodeId);
      if (node != null && isMediaBlockNode(node)) {
        return MediaBlockBackspaceTarget(targetNodeId: node.id);
      }
    }
    return null;
  }

  final extentNode =
      explicitNode ?? document.getNodeById(selection.extent.nodeId);
  if (extentNode == null) {
    return null;
  }

  if (isMediaBlockNode(extentNode)) {
    final pos = selection.extent.nodeId == extentNode.id
        ? selection.extent.nodePosition
        : extentNode.beginningPosition;
    if (pos is UpstreamDownstreamNodePosition &&
        pos.affinity == TextAffinity.upstream) {
      final nodeBefore = document.getNodeBeforeById(extentNode.id);
      if (nodeBefore != null && isMediaBlockNode(nodeBefore)) {
        return MediaBlockBackspaceTarget(
          targetNodeId: nodeBefore.id,
          caretAnchorNodeId: extentNode.id,
        );
      }
      return null;
    }
    return MediaBlockBackspaceTarget(targetNodeId: extentNode.id);
  }

  if (extentNode is TextNode) {
    final pos = selection.extent.nodeId == extentNode.id
        ? selection.extent.nodePosition
        : extentNode.beginningPosition;
    if (pos is! TextNodePosition || pos.offset > 0) {
      return null;
    }

    if (extentNode is KetionCalloutNode) {
      return null;
    }
    if (extentNode is ListItemNode) {
      final indent =
          extentNode.metadata['depth'] as int? ?? extentNode.indent;
      if (indent > 0 || extentNode.text.isEmpty) {
        return null;
      }
    }
    if (extentNode is TaskNode) {
      final indent =
          extentNode.metadata['depth'] as int? ?? extentNode.indent;
      if (indent > 0 || extentNode.text.isEmpty) {
        return null;
      }
    }
    if (extentNode is ParagraphNode) {
      final depth = extentNode.metadata['depth'] as int? ?? 0;
      final blockType = extentNode.metadata['blockType'];
      if (depth > 0 ||
          (blockType != null && blockType != paragraphAttribution)) {
        return null;
      }
    }

    final nodeBefore = document.getNodeBeforeById(extentNode.id);
    if (nodeBefore != null && isMediaBlockNode(nodeBefore)) {
      return MediaBlockBackspaceTarget(
        targetNodeId: nodeBefore.id,
        caretAnchorNodeId: extentNode.id,
      );
    }
  }

  return null;
}

EditCommand? _buildMediaBlockBackspaceCommand(
  Editor editor,
  EditRequest request,
  _KetionPersistenceSupport persistence, {
  bool Function()? isSyncBlocked,
  void Function(String targetNodeId, {String? caretAnchorNodeId})?
      onMediaDeleteBlockedBySync,
}) {
  MediaBlockBackspaceTarget? target;

  if (request is ReplaceNodeWithEmptyParagraphWithCaretRequest) {
    final node = editor.document.getNodeById(request.nodeId);
    if (node != null && isMediaBlockNode(node)) {
      target = MediaBlockBackspaceTarget(
        targetNodeId: node.id,
        forceReplaceWithEmptyParagraph: true,
      );
    }
  } else if (request is DeleteUpstreamAtBeginningOfNodeRequest) {
    target = resolveMediaBlockBackspaceTarget(
      editor.document,
      editor.composer.selection,
      explicitNode: request.node,
    );
  } else if (request is DeleteUpstreamRequest ||
      request is DeleteUpstreamCharacterRequest) {
    target = resolveMediaBlockBackspaceTarget(
      editor.document,
      editor.composer.selection,
    );
  }

  if (target == null) {
    return null;
  }

  if (isSyncBlocked?.call() == true) {
    onMediaDeleteBlockedBySync?.call(
      target.targetNodeId,
      caretAnchorNodeId: target.caretAnchorNodeId,
    );
    return _FizzleCommand(reason: 'Sync in progress');
  }

  persistence.adapter.flushPendingChanges();
  return _KetionDeleteMediaBlockCommand(
    targetNodeId: target.targetNodeId,
    caretAnchorNodeId: target.caretAnchorNodeId,
    forceReplaceWithEmptyParagraph: target.forceReplaceWithEmptyParagraph,
    persistence: persistence,
  );
}

class _KetionDeleteMediaBlockCommand extends EditCommand {
  final String targetNodeId;
  final String? caretAnchorNodeId;
  final bool forceReplaceWithEmptyParagraph;
  final _KetionPersistenceSupport persistence;

  const _KetionDeleteMediaBlockCommand({
    required this.targetNodeId,
    required this.persistence,
    this.caretAnchorNodeId,
    this.forceReplaceWithEmptyParagraph = false,
  });

  @override
  HistoryBehavior get historyBehavior => HistoryBehavior.undoable;

  @override
  void execute(EditContext context, CommandExecutor executor) {
    final document = persistence.document;
    final composer = persistence.composer;
    final registry = persistence.registry;

    final targetNode = document.getNodeById(targetNodeId);
    if (targetNode == null) return;

    final isSoleNode = document.length <= 1;
    final shouldInsertParagraph = isSoleNode || forceReplaceWithEmptyParagraph;

    final nodeBefore = document.getNodeBeforeById(targetNodeId);
    final nodeAfter = document.getNodeAfterById(targetNodeId);

    String? replacementParagraphId;
    final scopeNodeIds = <String>{targetNodeId};
    if (shouldInsertParagraph) {
      replacementParagraphId = Editor.createNodeId();
      scopeNodeIds.add(replacementParagraphId);
    }

    final hasMapping = registry.containsNode(targetNodeId);

    persistence.runWithSemanticScope(scopeNodeIds, () {
      if (shouldInsertParagraph && replacementParagraphId != null) {
        final placementMetadata = <String, dynamic>{
          if (targetNode.metadata.containsKey('depth'))
            'depth': targetNode.metadata['depth'],
          if (targetNode.metadata.containsKey('parentBlockId'))
            'parentBlockId': targetNode.metadata['parentBlockId'],
          if (targetNode.metadata.containsKey('forceRootLevel'))
            'forceRootLevel': targetNode.metadata['forceRootLevel'],
        };
        final replacement = ParagraphNode(
          id: replacementParagraphId,
          text: AttributedText(),
          metadata: placementMetadata,
        );
        executor.executeCommand(
          InsertNodeAfterNodeCommand(
            existingNodeId: targetNodeId,
            newNode: replacement,
          ),
        );
        if (!registry.hasSnapshot) {
          persistence.ensurePendingMapping(replacementParagraphId);
          persistence.persistMutation(
            InsertBlockMutation(
              newNodeId: replacementParagraphId,
              insertAfterNodeId: targetNodeId,
            ),
            executor,
          );
        }
      }

      executor.executeCommand(DeleteNodeCommand(nodeId: targetNodeId));

      if (!registry.hasSnapshot && hasMapping) {
        persistence.persistMutation(
          DeleteBlockMutation(nodeId: targetNodeId),
          executor,
        );
      }

      DocumentSelection? nextSelection;
      if (replacementParagraphId != null) {
        nextSelection = DocumentSelection.collapsed(
          position: DocumentPosition(
            nodeId: replacementParagraphId,
            nodePosition: const TextNodePosition(offset: 0),
          ),
        );
      } else if (caretAnchorNodeId != null &&
          document.getNodeById(caretAnchorNodeId!) != null) {
        final anchor = document.getNodeById(caretAnchorNodeId!)!;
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
        composer.setSelectionWithReason(
          nextSelection,
          SelectionChangeType.deleteContent,
        );
      }
    });
  }
}

/// Handles the IME newline path for a toggle header and toggle body blocks.
EditCommand? _buildToggleChildInsertionCommand(
  Editor editor,
  EditRequest request,
  _KetionPersistenceSupport persistence,
) {
  if (request is! InsertNewlineAtCaretRequest) return null;

  final selection = editor.composer.selection;
  if (selection == null || !selection.isCollapsed) return null;

  final position = selection.extent.nodePosition;
  if (position is! TextNodePosition) return null;

  final node = editor.document.getNodeById(selection.extent.nodeId);
  if (node is! TextNode) return null;

  if (KetionToggleComponentBuilder.isToggleNode(node)) {
    if (position.offset == node.text.length) {
      return _InsertToggleEndCommand(
        toggleNodeId: node.id,
        newNodeId: request.newNodeId,
        persistence: persistence,
      );
    } else {
      return _SplitToggleMiddleOfHeaderCommand(
        toggleNodeId: node.id,
        splitOffset: position.offset,
        newNodeId: request.newNodeId,
        persistence: persistence,
      );
    }
  }

  if (node is ListItemNode || node is TaskNode) {
    return null;
  }

  if (isInsideToggleBody(node, editor.document, persistence.registry)) {
    return _ToggleBodyEnterCommand(
      nodeId: node.id,
      caretOffset: position.offset,
      newNodeId: request.newNodeId,
      persistence: persistence,
    );
  }

  return null;
}

EditCommand? _buildListOrTaskNewlineCommand(
  Editor editor,
  EditRequest request,
  _KetionPersistenceSupport persistence,
) {
  if (request is! InsertNewlineAtCaretRequest) return null;

  final selection = editor.composer.selection;
  if (selection == null) return null;

  if (!selection.isCollapsed &&
      selection.base.nodeId != selection.extent.nodeId) {
    return null;
  }

  final extentNode = editor.document.getNodeById(selection.extent.nodeId);
  if (extentNode is! TextNode ||
      (extentNode is! ListItemNode && extentNode is! TaskNode)) {
    return null;
  }

  return _KetionListOrTaskNewlineCommand(
    nodeId: extentNode.id,
    newNodeId: request.newNodeId,
    persistence: persistence,
  );
}

class _KetionListOrTaskNewlineCommand extends EditCommand {
  _KetionListOrTaskNewlineCommand({
    required this.nodeId,
    required this.newNodeId,
    required this.persistence,
  });

  final String nodeId;
  final String newNodeId;
  final _KetionPersistenceSupport persistence;

  @override
  HistoryBehavior get historyBehavior => HistoryBehavior.undoable;

  @override
  void execute(EditContext context, CommandExecutor executor) {
    final doc = context.document;
    final composer =
        context.find<MutableDocumentComposer>(Editor.composerKey);
    final selectionBefore = composer.selection;
    if (selectionBefore == null) return;

    final initialNode = doc.getNodeById(nodeId);
    if (initialNode is! TextNode ||
        (initialNode is! ListItemNode && initialNode is! TaskNode)) {
      return;
    }
    if (!initialNode.isDeletable) return;

    if (!selectionBefore.isCollapsed) {
      if (selectionBefore.base.nodeId != nodeId ||
          selectionBefore.extent.nodeId != nodeId) {
        return;
      }
      executor.executeCommand(
        DeleteSelectionCommand(affinity: TextAffinity.downstream),
      );
    }

    final updatedSelection = composer.selection;
    if (updatedSelection == null || !updatedSelection.isCollapsed) return;
    final caretPos = updatedSelection.extent.nodePosition;
    if (caretPos is! TextNodePosition) return;

    final node = doc.getNodeById(nodeId);
    if (node is! TextNode || (node is! ListItemNode && node is! TaskNode)) {
      return;
    }

    final isReconciling = persistence.registry.hasSnapshot;
    if (!isReconciling) {
      persistence.ensurePendingMapping(nodeId);
    }

    final nodeDepth = getNodeDepth(node);
    final blockId = persistence.registry.blockIdForNode(nodeId);
    final rawParent = node.metadata['parentBlockId'] as String?;
    final existingSnapshotBlock =
        blockId != null ? persistence.snapshot.getBlock(blockId) : null;
    final resolvedParentBlockId = (rawParent != null && rawParent.isNotEmpty)
        ? (persistence.registry.blockIdForNode(rawParent) ?? rawParent)
        : existingSnapshotBlock?.parentBlockId;

    if (node.text.isEmpty) {
      final directParentIsToggle = isDirectChildOfToggle(
        node,
        doc,
        persistence.registry,
      );
      final canUnindent = !directParentIsToggle &&
          nodeDepth > 0 &&
          resolvedParentBlockId != null &&
          (isReconciling ||
              (existingSnapshotBlock != null &&
                  existingSnapshotBlock.parentBlockId != null));

      persistence.runWithSemanticScope({nodeId}, () {
        if (canUnindent) {
          executor.executeCommand(_KetionUnindentNodeCommand(nodeId: nodeId));
          executor.executeCommand(
            ChangeSelectionCommand(
              DocumentSelection.collapsed(
                position: DocumentPosition(
                  nodeId: nodeId,
                  nodePosition: const TextNodePosition(offset: 0),
                ),
              ),
              SelectionChangeType.placeCaret,
              SelectionReason.userInteraction,
            ),
          );
          executor.executeCommand(ChangeComposingRegionCommand(null));
          if (!isReconciling) {
            persistence.persistMutation(
              UnindentBlockMutation(nodeId: nodeId),
              executor,
            );
          }
          return;
        }

        final preservedMetadata = <String, dynamic>{
          ...node.metadata,
          'depth': nodeDepth,
        };
        if (resolvedParentBlockId != null &&
            resolvedParentBlockId.isNotEmpty) {
          preservedMetadata['parentBlockId'] = resolvedParentBlockId;
          preservedMetadata.remove('forceRootLevel');
        } else {
          preservedMetadata.remove('parentBlockId');
          if (existingSnapshotBlock?.parentBlockId != null) {
            preservedMetadata['forceRootLevel'] = true;
          } else {
            preservedMetadata.remove('forceRootLevel');
          }
        }

        if (node is ListItemNode) {
          executor.executeCommand(
            ConvertListItemToParagraphCommand(
              nodeId: nodeId,
              paragraphMetadata: preservedMetadata,
            ),
          );
        } else if (node is TaskNode) {
          executor.executeCommand(
            ConvertTaskToParagraphCommand(
              nodeId: nodeId,
              paragraphMetadata: preservedMetadata,
            ),
          );
        }

        executor.executeCommand(
          ChangeSelectionCommand(
            DocumentSelection.collapsed(
              position: DocumentPosition(
                nodeId: nodeId,
                nodePosition: const TextNodePosition(offset: 0),
              ),
            ),
            SelectionChangeType.placeCaret,
            SelectionReason.userInteraction,
          ),
        );
        executor.executeCommand(ChangeComposingRegionCommand(null));

        if (!isReconciling) {
          persistence.persistMutation(
            ChangeBlockTypeMutation(nodeId: nodeId),
            executor,
          );
        }
      });
      return;
    }

    final safeOffset = caretPos.offset.clamp(0, node.text.length);
    final endText = safeOffset < node.text.length
        ? node.text.copyText(safeOffset)
        : AttributedText();
    final rawIndent =
        node is ListItemNode ? node.indent : (node as TaskNode).indent;
    final effectiveIndent = rawIndent > 0 ? rawIndent : nodeDepth;
    final newMetadata = <String, dynamic>{
      'depth': nodeDepth,
      if (resolvedParentBlockId != null && resolvedParentBlockId.isNotEmpty)
        'parentBlockId': resolvedParentBlockId,
    };

    final DocumentNode newNode;
    if (node is ListItemNode) {
      newNode = ListItemNode(
        id: newNodeId,
        itemType: node.type,
        text: endText,
        indent: effectiveIndent,
        metadata: newMetadata,
      );
    } else {
      newNode = TaskNode(
        id: newNodeId,
        text: endText,
        isComplete: false,
        indent: effectiveIndent,
        metadata: newMetadata,
      );
    }

    persistence.runWithSemanticScope({nodeId, newNodeId}, () {
      if (safeOffset < node.text.length) {
        executor.executeCommand(
          DeleteContentCommand(
            documentRange: DocumentRange(
              start: DocumentPosition(
                nodeId: nodeId,
                nodePosition: TextNodePosition(offset: safeOffset),
              ),
              end: DocumentPosition(
                nodeId: nodeId,
                nodePosition: TextNodePosition(offset: node.text.length),
              ),
            ),
          ),
        );
      }

      final freshNode = doc.getNodeById(nodeId) ?? node;
      final lastDescendant = BlockTreeService.findLastDescendant(
        doc,
        freshNode,
        getNodeDepth,
      );

      executor
        ..executeCommand(
          InsertNodeAfterNodeCommand(
            existingNodeId: lastDescendant.id,
            newNode: newNode,
          ),
        )
        ..executeCommand(
          ChangeSelectionCommand(
            DocumentSelection.collapsed(
              position: DocumentPosition(
                nodeId: newNodeId,
                nodePosition: const TextNodePosition(offset: 0),
              ),
            ),
            SelectionChangeType.insertContent,
            SelectionReason.userInteraction,
          ),
        )
        ..executeCommand(ChangeComposingRegionCommand(null));

      if (!isReconciling) {
        persistence.ensurePendingMapping(newNodeId);
        persistence.persistMutation(
          SplitBlockMutation(
            originalNodeId: nodeId,
            newNodeId: newNodeId,
          ),
          executor,
        );
      }
    });
  }
}

class _ToggleBodyEnterCommand extends EditCommand {
  _ToggleBodyEnterCommand({
    required this.nodeId,
    required this.caretOffset,
    required this.newNodeId,
    required this.persistence,
  });

  final String nodeId;
  final int caretOffset;
  final String newNodeId;
  final _KetionPersistenceSupport persistence;

  @override
  HistoryBehavior get historyBehavior => HistoryBehavior.undoable;

  @override
  void execute(EditContext context, CommandExecutor executor) {
    final doc = context.document;
    final node = doc.getNodeById(nodeId);
    if (node is! TextNode) return;

    final isReconciling = persistence.registry.hasSnapshot;
    persistence.runWithSemanticScope({nodeId, newNodeId}, () {
      if (isEmptyToggleExitLine(node)) {
        final toggle = findNearestToggleAncestor(
          node: node,
          document: doc,
          registry: persistence.registry,
        );
        if (toggle == null || node is! ParagraphNode) return;

        final toggleDepth = toggle.metadata['depth'] as int? ?? 0;
        final toggleParentBlockId = toggle.metadata['parentBlockId'] as String?;
        final lastDescendant = BlockTreeService.findLastDescendant(
          doc,
          toggle,
          getNodeDepth,
        );
        final lastDescendantIndex = doc.getNodeIndexById(lastDescendant.id);
        if (lastDescendantIndex < 0) return;

        final updatedMetadata = Map<String, dynamic>.from(node.metadata)
          ..['depth'] = toggleDepth;
        if (toggleParentBlockId != null && toggleParentBlockId.isNotEmpty) {
          updatedMetadata['parentBlockId'] = toggleParentBlockId;
          updatedMetadata.remove('forceRootLevel');
        } else {
          updatedMetadata.remove('parentBlockId');
          updatedMetadata['forceRootLevel'] = true;
        }

        if (node.id != lastDescendant.id) {
          executor.executeCommand(
            _MoveSubtreeCommand(
              nodeId: node.id,
              newIndex: lastDescendantIndex,
              registry: persistence.registry,
              snapshot: persistence.snapshot,
            ),
          );
        }

        executor.executeCommand(
          ChangeParagraphMetadataCommand(
            ChangeParagraphMetadataRequest(
              nodeId: node.id,
              metadata: updatedMetadata,
            ),
          ),
        );

        if (!isReconciling) {
          persistence.composer.setSelectionWithReason(
            DocumentSelection.collapsed(
              position: DocumentPosition(
                nodeId: node.id,
                nodePosition: const TextNodePosition(offset: 0),
              ),
            ),
            SelectionReason.userInteraction,
          );
          persistence.persistMutation(
            ChangeBlockTypeMutation(nodeId: node.id),
            executor,
          );
        }
        return;
      }

      final parentBlockId = node.metadata['parentBlockId'] as String?;
      final depth = node.metadata['depth'] as int? ?? 1;
      final textLength = node.text.length;
      final safeOffset = caretOffset.clamp(0, textLength);
      final endText = node.text.copyText(safeOffset);
      final isSplit = safeOffset < textLength;

      String insertAfterId;
      if (isSplit) {
        executor.executeCommand(
          DeleteContentCommand(
            documentRange: DocumentRange(
              start: DocumentPosition(
                nodeId: node.id,
                nodePosition: TextNodePosition(offset: safeOffset),
              ),
              end: DocumentPosition(
                nodeId: node.id,
                nodePosition: TextNodePosition(offset: textLength),
              ),
            ),
          ),
        );
        insertAfterId = node.id;
      } else {
        final freshNode = doc.getNodeById(node.id) ?? node;
        final lastDescendant = BlockTreeService.findLastDescendant(
          doc,
          freshNode,
          getNodeDepth,
        );
        insertAfterId = lastDescendant.id;
      }

      final newSibling = ParagraphNode(
        id: newNodeId,
        text: endText,
        metadata: {
          'depth': depth,
          if (parentBlockId != null && parentBlockId.isNotEmpty)
            'parentBlockId': parentBlockId,
        },
      );

      executor.executeCommand(
        InsertNodeAfterNodeCommand(
          existingNodeId: insertAfterId,
          newNode: newSibling,
        ),
      );

      if (!isReconciling) {
        persistence.composer.setSelectionWithReason(
          DocumentSelection.collapsed(
            position: DocumentPosition(
              nodeId: newNodeId,
              nodePosition: const TextNodePosition(offset: 0),
            ),
          ),
          SelectionReason.userInteraction,
        );
        persistence.ensurePendingMapping(newNodeId);
        if (isSplit) {
          persistence.persistMutation(
            SplitBlockMutation(originalNodeId: node.id, newNodeId: newNodeId),
            executor,
          );
        } else {
          persistence.persistMutation(
            InsertBlockMutation(
              newNodeId: newNodeId,
              insertAfterNodeId: insertAfterId,
            ),
            executor,
          );
        }
      }
    });
  }
}

class _InsertToggleEndCommand extends EditCommand {
  _InsertToggleEndCommand({
    required this.toggleNodeId,
    required this.newNodeId,
    required this.persistence,
  });

  final String toggleNodeId;
  final String newNodeId;
  final _KetionPersistenceSupport persistence;

  @override
  HistoryBehavior get historyBehavior => HistoryBehavior.undoable;

  @override
  void execute(EditContext context, CommandExecutor executor) {
    final doc = context.document;
    final toggleNode = doc.getNodeById(toggleNodeId);
    if (toggleNode is! TextNode) return;

    final isReconciling = persistence.registry.hasSnapshot;
    persistence.runWithSemanticScope({toggleNodeId, newNodeId}, () {
      final isExpanded = toggleNode.metadata['isExpanded'] as bool? ?? true;
      final lastDescendant = BlockTreeService.findLastDescendant(
        doc,
        toggleNode,
        getNodeDepth,
      );

      if (!isExpanded) {
        final toggleDepth = toggleNode.metadata['depth'] as int? ?? 0;
        final parentBlockId = toggleNode.metadata['parentBlockId'] as String?;
        final newNode = ParagraphNode(
          id: newNodeId,
          text: AttributedText(),
          metadata: {
            'depth': toggleDepth,
            if (parentBlockId != null && parentBlockId.isNotEmpty)
              'parentBlockId': parentBlockId,
            if (parentBlockId == null || parentBlockId.isEmpty)
              'forceRootLevel': true,
          },
        );
        executor.executeCommand(
          InsertNodeAfterNodeCommand(
            existingNodeId: lastDescendant.id,
            newNode: newNode,
          ),
        );
      } else {
        var parentBlockId = toggleNode.metadata['blockId'] as String? ??
            persistence.registry.blockIdForNode(toggleNode.id);
        if (parentBlockId == null || parentBlockId.isEmpty) {
          parentBlockId = const Uuid().v7();
          if (!isReconciling) {
            persistence.registry.registerPendingMapping(
              nodeId: toggleNode.id,
              blockId: parentBlockId,
            );
          }
        }
        if (toggleNode is ParagraphNode &&
            toggleNode.metadata['blockId'] != parentBlockId) {
          executor.executeCommand(
            ChangeParagraphMetadataCommand(
              ChangeParagraphMetadataRequest(
                nodeId: toggleNode.id,
                metadata: {
                  ...toggleNode.metadata,
                  'blockId': parentBlockId,
                },
              ),
            ),
          );
        }

        final childDepth = (toggleNode.metadata['depth'] as int? ?? 0) + 1;
        final childNode = ParagraphNode(
          id: newNodeId,
          text: AttributedText(),
          metadata: {
            'depth': childDepth,
            'parentBlockId': parentBlockId,
          },
        );
        executor.executeCommand(
          InsertNodeAfterNodeCommand(
            existingNodeId: lastDescendant.id,
            newNode: childNode,
          ),
        );
      }

      if (!isReconciling) {
        persistence.composer.setSelectionWithReason(
          DocumentSelection.collapsed(
            position: DocumentPosition(
              nodeId: newNodeId,
              nodePosition: const TextNodePosition(offset: 0),
            ),
          ),
          SelectionReason.userInteraction,
        );
        persistence.ensurePendingMapping(newNodeId);
        persistence.persistMutation(
          InsertBlockMutation(
            newNodeId: newNodeId,
            insertAfterNodeId: lastDescendant.id,
          ),
          executor,
        );
      }
    });
  }
}

class _SplitToggleMiddleOfHeaderCommand extends EditCommand {
  _SplitToggleMiddleOfHeaderCommand({
    required this.toggleNodeId,
    required this.splitOffset,
    required this.newNodeId,
    required this.persistence,
  });

  final String toggleNodeId;
  final int splitOffset;
  final String newNodeId;
  final _KetionPersistenceSupport persistence;

  @override
  HistoryBehavior get historyBehavior => HistoryBehavior.undoable;

  @override
  void execute(EditContext context, CommandExecutor executor) {
    final doc = context.document;
    final toggleNode = doc.getNodeById(toggleNodeId);
    if (toggleNode is! TextNode) return;

    final isReconciling = persistence.registry.hasSnapshot;
    persistence.runWithSemanticScope({toggleNodeId, newNodeId}, () {
      final textLength = toggleNode.text.length;
      final safeOffset = splitOffset.clamp(0, textLength);
      final endText = toggleNode.text.copyText(safeOffset);

      if (safeOffset < textLength) {
        executor.executeCommand(
          DeleteContentCommand(
            documentRange: DocumentRange(
              start: DocumentPosition(
                nodeId: toggleNode.id,
                nodePosition: TextNodePosition(offset: safeOffset),
              ),
              end: DocumentPosition(
                nodeId: toggleNode.id,
                nodePosition: TextNodePosition(offset: textLength),
              ),
            ),
          ),
        );
      }

      final freshToggle = doc.getNodeById(toggleNodeId) ?? toggleNode;
      final lastDescendant = BlockTreeService.findLastDescendant(
        doc,
        freshToggle,
        getNodeDepth,
      );
      final depth = freshToggle.metadata['depth'] as int? ?? 0;
      final parentBlockId = freshToggle.metadata['parentBlockId'] as String?;

      final newNode = ParagraphNode(
        id: newNodeId,
        text: endText,
        metadata: {
          'depth': depth,
          if (parentBlockId != null && parentBlockId.isNotEmpty)
            'parentBlockId': parentBlockId,
          if (parentBlockId == null || parentBlockId.isEmpty)
            'forceRootLevel': true,
        },
      );

      executor.executeCommand(
        InsertNodeAfterNodeCommand(
          existingNodeId: lastDescendant.id,
          newNode: newNode,
        ),
      );

      if (!isReconciling) {
        persistence.composer.setSelectionWithReason(
          DocumentSelection.collapsed(
            position: DocumentPosition(
              nodeId: newNodeId,
              nodePosition: const TextNodePosition(offset: 0),
            ),
          ),
          SelectionReason.userInteraction,
        );
        persistence.ensurePendingMapping(newNodeId);
        persistence.persistMutation(
          SplitBlockMutation(
            originalNodeId: toggleNodeId,
            newNodeId: newNodeId,
          ),
          executor,
        );
      }
    });
  }
}

class _KetionIndentNodeCommand extends EditCommand {
  _KetionIndentNodeCommand({required this.nodeId});

  final String nodeId;

  @override
  HistoryBehavior get historyBehavior => HistoryBehavior.undoable;

  @override
  void execute(EditContext context, CommandExecutor executor) {
    final node = context.document.getNodeById(nodeId);
    if (node == null) return;

    if (node is ListItemNode) {
      final newIndent = node.indent + 1;
      final newMetadata = <String, dynamic>{
        ...node.metadata,
        'depth': newIndent,
      };
      final replacement = node.type == ListItemType.ordered
          ? ListItemNode.ordered(
              id: node.id,
              text: node.text,
              indent: newIndent,
              metadata: newMetadata,
            )
          : ListItemNode.unordered(
              id: node.id,
              text: node.text,
              indent: newIndent,
              metadata: newMetadata,
            );
      context.document.replaceNodeById(node.id, replacement);
      executor.logChanges([DocumentEdit(NodeChangeEvent(node.id))]);
    } else if (node is TaskNode) {
      final newIndent = node.indent + 1;
      final newMetadata = <String, dynamic>{
        ...node.metadata,
        'depth': newIndent,
      };
      final replacement = TaskNode(
        id: node.id,
        text: node.text,
        isComplete: node.isComplete,
        indent: newIndent,
        metadata: newMetadata,
      );
      context.document.replaceNodeById(node.id, replacement);
      executor.logChanges([DocumentEdit(NodeChangeEvent(node.id))]);
    } else if (node is ParagraphNode) {
      final currentDepth = node.metadata['depth'] as int? ?? 0;
      final newDepth = currentDepth + 1;
      final newMetadata = <String, dynamic>{
        ...node.metadata,
        'depth': newDepth,
      };
      context.document.replaceNodeById(
        node.id,
        node.copyAndReplaceMetadata(newMetadata),
      );
      executor.logChanges([DocumentEdit(NodeChangeEvent(node.id))]);
    } else {
      final currentDepth = getNodeDepth(node);
      final newDepth = currentDepth + 1;
      final newMetadata = <String, dynamic>{
        ...node.metadata,
        'depth': newDepth,
      };
      final replacement =
          _cloneNodeWithDepthAndMetadata(node, newDepth, newMetadata);
      context.document.replaceNodeById(node.id, replacement);
      executor.logChanges([DocumentEdit(NodeChangeEvent(node.id))]);
    }
  }
}

class _KetionUnindentNodeCommand extends EditCommand {
  _KetionUnindentNodeCommand({required this.nodeId});

  final String nodeId;

  @override
  HistoryBehavior get historyBehavior => HistoryBehavior.undoable;

  @override
  void execute(EditContext context, CommandExecutor executor) {
    final node = context.document.getNodeById(nodeId);
    if (node == null) return;

    if (node is ListItemNode) {
      final newIndent = (node.indent - 1).clamp(0, 99);
      final newMetadata = <String, dynamic>{
        ...node.metadata,
        'depth': newIndent,
      };
      final replacement = node.type == ListItemType.ordered
          ? ListItemNode.ordered(
              id: node.id,
              text: node.text,
              indent: newIndent,
              metadata: newMetadata,
            )
          : ListItemNode.unordered(
              id: node.id,
              text: node.text,
              indent: newIndent,
              metadata: newMetadata,
            );
      context.document.replaceNodeById(node.id, replacement);
      executor.logChanges([DocumentEdit(NodeChangeEvent(node.id))]);
    } else if (node is TaskNode) {
      final newIndent = (node.indent - 1).clamp(0, 99);
      final newMetadata = <String, dynamic>{
        ...node.metadata,
        'depth': newIndent,
      };
      final replacement = TaskNode(
        id: node.id,
        text: node.text,
        isComplete: node.isComplete,
        indent: newIndent,
        metadata: newMetadata,
      );
      context.document.replaceNodeById(node.id, replacement);
      executor.logChanges([DocumentEdit(NodeChangeEvent(node.id))]);
    } else if (node is ParagraphNode) {
      final currentDepth = node.metadata['depth'] as int? ?? 0;
      final newDepth = (currentDepth - 1).clamp(0, 99);
      final newMetadata = <String, dynamic>{
        ...node.metadata,
        'depth': newDepth,
      };
      context.document.replaceNodeById(
        node.id,
        node.copyAndReplaceMetadata(newMetadata),
      );
      executor.logChanges([DocumentEdit(NodeChangeEvent(node.id))]);
    } else {
      final currentDepth = getNodeDepth(node);
      final newDepth = (currentDepth - 1).clamp(0, 99);
      final newMetadata = <String, dynamic>{
        ...node.metadata,
        'depth': newDepth,
      };
      final replacement =
          _cloneNodeWithDepthAndMetadata(node, newDepth, newMetadata);
      context.document.replaceNodeById(node.id, replacement);
      executor.logChanges([DocumentEdit(NodeChangeEvent(node.id))]);
    }
  }
}

DocumentNode _cloneNodeWithDepthAndMetadata(
  DocumentNode node,
  int newDepth,
  Map<String, dynamic> newMetadata,
) {
  if (node is ParagraphNode) {
    return node.copyAndReplaceMetadata(newMetadata);
  } else if (node is ListItemNode) {
    return node.type == ListItemType.ordered
        ? ListItemNode.ordered(
            id: node.id,
            text: node.text,
            indent: newDepth,
            metadata: newMetadata,
          )
        : ListItemNode.unordered(
            id: node.id,
            text: node.text,
            indent: newDepth,
            metadata: newMetadata,
          );
  } else if (node is TaskNode) {
    return TaskNode(
      id: node.id,
      text: node.text,
      isComplete: node.isComplete,
      indent: newDepth,
      metadata: newMetadata,
    );
  } else if (node is KetionTableNode) {
    return node.copyAndReplaceMetadata(newMetadata);
  } else if (node is BlockNode) {
    return node.copyAndReplaceMetadata(newMetadata);
  } else {
    try {
      node.metadata.addAll(newMetadata);
    } catch (_) {}
    return node;
  }
}

class _MoveBlockCommand extends EditCommand {
  _MoveBlockCommand({
    required this.sourceNodeId,
    required this.targetNodeId,
    required this.isBefore,
    required this.registry,
    required this.snapshot,
  });

  final String sourceNodeId;
  final String targetNodeId;
  final bool isBefore;
  final EditorIdentityRegistry registry;
  final EditorPersistenceSnapshot snapshot;

  @override
  HistoryBehavior get historyBehavior => HistoryBehavior.undoable;

  @override
  void execute(EditContext context, CommandExecutor executor) {
    final document = context.document;
    final sourceNode = document.getNodeById(sourceNodeId);
    final targetNode = document.getNodeById(targetNodeId);
    if (sourceNode == null || targetNode == null) return;
    if (sourceNodeId == targetNodeId) return;

    final oldSourceIndex = document.getNodeIndexById(sourceNodeId);
    if (oldSourceIndex == -1) return;
    final sourceDepth = getNodeDepth(sourceNode);

    // Collect all contiguous descendants of sourceNode
    final subtreeNodes = <DocumentNode>[sourceNode];
    for (int i = oldSourceIndex + 1; i < document.nodeCount; i++) {
      final candidate = document.getNodeAt(i);
      if (candidate == null) break;
      final depth = getNodeDepth(candidate);
      if (depth <= sourceDepth) break;
      subtreeNodes.add(candidate);
    }

    // Verify targetNode is not inside the source subtree
    for (final node in subtreeNodes) {
      if (node.id == targetNodeId) return;
    }

    // Determine target parentBlockId, depth, and insertion index
    String? newParentBlockId;
    int newDepth;
    int insertIndex;

    final targetIndex = document.getNodeIndexById(targetNodeId);
    if (targetIndex == -1) return;

    if (isBefore) {
      final rawTargetParent = targetNode.metadata['parentBlockId'] as String?;
      newParentBlockId = rawTargetParent != null
          ? (registry.blockIdForNode(rawTargetParent) ?? rawTargetParent)
          : null;
      newDepth = getNodeDepth(targetNode);
      insertIndex = targetIndex;
    } else {
      final isExpandedToggle =
          KetionToggleComponentBuilder.isToggleNode(targetNode) &&
              targetNode.metadata['isExpanded'] == true;
      if (isExpandedToggle) {
        final targetBlockId = registry.blockIdForNode(targetNode.id) ??
            (targetNode.metadata['blockId'] as String?) ??
            targetNode.id;
        newParentBlockId = targetBlockId;
        newDepth = getNodeDepth(targetNode) + 1;
        insertIndex = targetIndex + 1;
      } else {
        final rawTargetParent = targetNode.metadata['parentBlockId'] as String?;
        newParentBlockId = rawTargetParent != null
            ? (registry.blockIdForNode(rawTargetParent) ?? rawTargetParent)
            : null;
        newDepth = getNodeDepth(targetNode);
        final lastDescendant = BlockTreeService.findLastDescendant(
          document,
          targetNode,
          getNodeDepth,
        );
        insertIndex = document.getNodeIndexById(lastDescendant.id) + 1;
      }
    }

    // Remove subtree nodes from document
    for (final node in subtreeNodes) {
      document.deleteNode(node.id);
    }

    // Adjust insertIndex if source was before target
    if (oldSourceIndex < insertIndex) {
      insertIndex -= subtreeNodes.length;
    }
    insertIndex = insertIndex.clamp(0, document.nodeCount);

    final depthDelta = newDepth - sourceDepth;

    // Prepare updated subtree nodes
    final updatedSubtreeNodes = <DocumentNode>[];
    for (int i = 0; i < subtreeNodes.length; i++) {
      final node = subtreeNodes[i];
      if (i == 0) {
        final newMetadata = <String, dynamic>{
          ...node.metadata,
          'depth': newDepth,
        };
        if (newParentBlockId != null) {
          newMetadata['parentBlockId'] = newParentBlockId;
          newMetadata.remove('forceRootLevel');
        } else {
          newMetadata.remove('parentBlockId');
          newMetadata['forceRootLevel'] = true;
        }
        updatedSubtreeNodes.add(
          _cloneNodeWithDepthAndMetadata(node, newDepth, newMetadata),
        );
      } else {
        final candidateDepth = getNodeDepth(node);
        final updatedDepth = (candidateDepth + depthDelta).clamp(0, 10);
        final newMetadata = <String, dynamic>{
          ...node.metadata,
          'depth': updatedDepth,
        };
        updatedSubtreeNodes.add(
          _cloneNodeWithDepthAndMetadata(node, updatedDepth, newMetadata),
        );
      }
    }

    // Insert updated nodes into document
    for (int i = 0; i < updatedSubtreeNodes.length; i++) {
      final node = updatedSubtreeNodes[i];
      document.insertNodeAt(insertIndex + i, node);
      executor.logChanges([
        DocumentEdit(
          NodeMovedEvent(
            nodeId: node.id,
            from: oldSourceIndex + i,
            to: insertIndex + i,
          ),
        ),
        DocumentEdit(NodeChangeEvent(node.id)),
      ]);
    }
  }
}

class _MoveSubtreeCommand extends EditCommand {
  _MoveSubtreeCommand({
    required this.nodeId,
    required this.newIndex,
    this.registry,
    this.snapshot,
  });

  final String nodeId;
  final int newIndex;
  final EditorIdentityRegistry? registry;
  final EditorPersistenceSnapshot? snapshot;

  @override
  HistoryBehavior get historyBehavior => HistoryBehavior.undoable;

  @override
  void execute(EditContext context, CommandExecutor executor) {
    final document = context.document;
    final oldIndex = document.getNodeIndexById(nodeId);
    if (oldIndex == -1) return;

    final parentNode = document.getNodeAt(oldIndex);
    if (parentNode == null) return;
    final parentDepth = getNodeDepth(parentNode);

    // Collect all contiguous descendants in document order
    final subtreeNodes = <DocumentNode>[parentNode];
    for (int i = oldIndex + 1; i < document.nodeCount; i++) {
      final candidate = document.getNodeAt(i);
      if (candidate == null) break;
      final depth = getNodeDepth(candidate);
      if (depth <= parentDepth) break;
      subtreeNodes.add(candidate);
    }

    // Remove subtree nodes from document
    for (final node in subtreeNodes) {
      document.deleteNode(node.id);
    }

    // Calculate insertion index
    int insertIndex = newIndex;
    if (newIndex > oldIndex) {
      insertIndex = newIndex - subtreeNodes.length + 1;
    }
    insertIndex = insertIndex.clamp(0, document.nodeCount);

    String? newParentBlockId;
    int newDepth = 0;
    if (insertIndex > 0) {
      final prevNode = document.getNodeAt(insertIndex - 1);
      if (prevNode != null) {
        if (KetionToggleComponentBuilder.isToggleNode(prevNode) &&
            prevNode.metadata['isExpanded'] == true) {
          newParentBlockId = registry?.blockIdForNode(prevNode.id) ??
              (prevNode.metadata['blockId'] as String?) ??
              prevNode.id;
          newDepth = getNodeDepth(prevNode) + 1;
        } else {
          newParentBlockId = prevNode.metadata['parentBlockId'] as String?;
          newDepth = getNodeDepth(prevNode);
        }
      }
    }

    final depthDelta = newDepth - parentDepth;

    // Insert all subtree nodes at target index
    for (int i = 0; i < subtreeNodes.length; i++) {
      final node = subtreeNodes[i];
      DocumentNode nodeToInsert;
      if (i == 0) {
        final newMetadata = <String, dynamic>{
          ...node.metadata,
          'depth': newDepth,
        };
        if (newParentBlockId != null) {
          newMetadata['parentBlockId'] = newParentBlockId;
          newMetadata.remove('forceRootLevel');
        } else {
          newMetadata.remove('parentBlockId');
          newMetadata['forceRootLevel'] = true;
        }
        nodeToInsert = _cloneNodeWithDepthAndMetadata(node, newDepth, newMetadata);
      } else {
        final candidateDepth = getNodeDepth(node);
        final updatedDepth = (candidateDepth + depthDelta).clamp(0, 10);
        final newMetadata = <String, dynamic>{
          ...node.metadata,
          'depth': updatedDepth,
        };
        nodeToInsert = _cloneNodeWithDepthAndMetadata(node, updatedDepth, newMetadata);
      }
      document.insertNodeAt(insertIndex + i, nodeToInsert);
      executor.logChanges([
        DocumentEdit(
          NodeMovedEvent(
            nodeId: nodeToInsert.id,
            from: oldIndex + i,
            to: insertIndex + i,
          ),
        ),
        DocumentEdit(NodeChangeEvent(nodeToInsert.id)),
      ]);
    }
  }
}

EditCommand? executeCommandRequestHandler(Editor editor, EditRequest request) {
  if (request is ExecuteCommandRequest) {
    return request.command;
  }
  return null;
}

class UpdateReminderCommand extends EditCommand {
  final String nodeId;
  final String title;
  final String dueAt;
  final bool completed;

  UpdateReminderCommand({
    required this.nodeId,
    required this.title,
    required this.dueAt,
    required this.completed,
  });

  @override
  HistoryBehavior get historyBehavior => HistoryBehavior.undoable;

  @override
  void execute(EditContext context, CommandExecutor executor) {
    final document = context.document;
    final node = document.getNodeById(nodeId);
    if (node is! KetionReminderNode) return;

    document.replaceNodeById(
      node.id,
      KetionReminderNode(
        id: node.id,
        title: title,
        dueAt: dueAt,
        completed: completed,
      ),
    );
  }
}

SemanticMutation? _translateRequest(
  EditRequest request,
  EditorIdentityRegistry registry,
) {
  if (request is ConvertSlashCommandRequest) {
    return _translateRequest(request.innerRequest, registry);
  }

  if (request is ToggleExpandedRequest) {
    return ToggleBlockExpandedMutation(
      nodeId: request.nodeId,
      isExpanded: request.isExpanded,
    );
  }

  // --- Split requests ---
  if (request is SplitParagraphRequest) {
    return SplitBlockMutation(
      originalNodeId: request.nodeId,
      newNodeId: request.newNodeId,
    );
  }
  if (request is SplitListItemRequest) {
    return SplitBlockMutation(
      originalNodeId: request.nodeId,
      newNodeId: request.newNodeId,
    );
  }
  if (request is SplitExistingTaskRequest) {
    final newNodeId = request.newNodeId ?? Editor.createNodeId();
    return SplitBlockMutation(
      originalNodeId: request.existingNodeId,
      newNodeId: newNodeId,
    );
  }
  if (request is SplitCalloutRequest) {
    return SplitBlockMutation(
      originalNodeId: request.nodeId,
      newNodeId: request.newNodeId,
    );
  }

  // --- Merge requests ---
  if (request is CombineParagraphsRequest) {
    return MergeBlocksMutation(
      survivorNodeId: request.firstNodeId,
      victimNodeId: request.secondNodeId,
    );
  }

  // --- Delete requests ---
  if (request is DeleteNodeRequest) {
    return DeleteBlockMutation(nodeId: request.nodeId);
  }

  // --- Insert requests ---
  if (request is InsertNodeAtIndexRequest) {
    return InsertBlockMutation(newNodeId: request.newNode.id);
  }
  if (request is InsertNodeBeforeNodeRequest) {
    return InsertBlockMutation(
      newNodeId: request.newNode.id,
      insertBeforeNodeId: request.existingNodeId,
    );
  }
  if (request is InsertNodeAfterNodeRequest) {
    return InsertBlockMutation(
      newNodeId: request.newNode.id,
      insertAfterNodeId: request.existingNodeId,
    );
  }
  if (request is InsertNodeAtCaretRequest) {
    return InsertBlockMutation(newNodeId: request.node.id);
  }
  if (request is InsertReminderRequest) {
    return InsertBlockMutation(
      newNodeId: Editor.createNodeId(),
      insertAfterNodeId: request.nodeId,
    );
  }

  // --- Move requests ---
  if (request is MoveBlockRequest) {
    return MoveBlockMutation(nodeId: request.sourceNodeId);
  }
  if (request is MoveNodeRequest) {
    return MoveBlockMutation(nodeId: request.nodeId);
  }

  // --- Block type change requests ---
  if (request is ConvertParagraphToListItemRequest) {
    return ChangeBlockTypeMutation(nodeId: request.nodeId);
  }
  if (request is ConvertParagraphToTaskRequest) {
    return ChangeBlockTypeMutation(nodeId: request.nodeId);
  }
  if (request is ChangeParagraphBlockTypeRequest) {
    return ChangeBlockTypeMutation(nodeId: request.nodeId);
  }
  if (request is ConvertListItemToParagraphRequest) {
    return ChangeBlockTypeMutation(nodeId: request.nodeId);
  }
  if (request is ConvertTaskToParagraphRequest) {
    return ChangeBlockTypeMutation(nodeId: request.nodeId);
  }
  if (request is ChangeListItemTypeRequest) {
    return ChangeBlockTypeMutation(nodeId: request.nodeId);
  }
  if (request is ChangeParagraphMetadataRequest) {
    return ChangeBlockTypeMutation(nodeId: request.nodeId);
  }
  if (request is ConvertToCalloutRequest) {
    return ChangeBlockTypeMutation(nodeId: request.nodeId);
  }
  if (request is ConvertCalloutToParagraphRequest) {
    return ChangeBlockTypeMutation(nodeId: request.nodeId);
  }

  // --- Indent / Unindent requests ---
  if (request is IndentListItemRequest) {
    return IndentBlockMutation(nodeId: request.nodeId);
  }
  if (request is UnIndentListItemRequest) {
    return UnindentBlockMutation(nodeId: request.nodeId);
  }
  if (request is IndentTaskRequest) {
    return IndentBlockMutation(nodeId: request.nodeId);
  }
  if (request is UnIndentTaskRequest) {
    return UnindentBlockMutation(nodeId: request.nodeId);
  }
  if (request is IndentParagraphRequest) {
    return IndentBlockMutation(nodeId: request.nodeId);
  }
  if (request is UnIndentParagraphRequest) {
    return UnindentBlockMutation(nodeId: request.nodeId);
  }

  if (request is UpdateReminderRequest) {
    return UpdateReminderMutation(nodeId: request.nodeId);
  }

  if (request is UpdateTableRequest) {
    return UpdateTableMutation(nodeId: request.nodeId);
  }

  return null;
}

String? _validateIdentity(
  SemanticMutation mutation,
  EditorIdentityRegistry registry,
  EditorPersistenceSnapshot snapshot,
) {
  switch (mutation) {
    case SplitBlockMutation(:final originalNodeId):
      if (!registry.containsNode(originalNodeId)) {
        return 'Cannot split: no mapping for $originalNodeId';
      }
      return null;
    case MergeBlocksMutation(:final survivorNodeId, :final victimNodeId):
      if (!registry.containsNode(survivorNodeId)) {
        return 'Cannot merge: no mapping for $survivorNodeId';
      }
      if (!registry.containsNode(victimNodeId)) {
        return 'Cannot merge: no mapping for $victimNodeId';
      }
      return null;
    case DeleteBlockMutation(:final nodeId):
      if (!registry.containsNode(nodeId)) {
        return 'Cannot delete: no mapping for $nodeId';
      }
      return null;
    case InsertBlockMutation():
      return null;
    case MoveBlockMutation(:final nodeId):
      if (!registry.containsNode(nodeId)) {
        return 'Cannot move: no mapping for $nodeId';
      }
      return null;
    case ChangeBlockTypeMutation(:final nodeId):
      if (!registry.containsNode(nodeId)) {
        return 'Cannot change type: no mapping for $nodeId';
      }
      return null;
    case IndentBlockMutation(:final nodeId):
      if (!registry.containsNode(nodeId)) {
        return 'Cannot indent: no mapping for $nodeId';
      }
      final blockId = registry.blockIdForNode(nodeId);
      final block = blockId != null ? snapshot.getBlock(blockId) : null;
      if (block != null) {
        final targetSiblings = snapshot.activeBlocks
            .where((b) => b.parentBlockId == block.parentBlockId)
            .toList()
          ..sort((a, b) => a.position.compareTo(b.position));
        final targetIndex =
            targetSiblings.indexWhere((b) => b.blockId == blockId);
        if (targetIndex <= 0) {
          return 'Cannot indent: no preceding sibling to become parent';
        }
      }
      return null;
    case UnindentBlockMutation(:final nodeId):
      if (!registry.containsNode(nodeId)) {
        return 'Cannot unindent: no mapping for $nodeId';
      }
      final blockId = registry.blockIdForNode(nodeId);
      final block = blockId != null ? snapshot.getBlock(blockId) : null;
      if (block != null && block.parentBlockId == null) {
        return 'Cannot unindent: already at root level';
      }
      return null;
    case ToggleBlockExpandedMutation(:final nodeId):
      if (!registry.containsNode(nodeId)) {
        return 'Cannot toggle: no mapping for $nodeId';
      }
      return null;
    case UpdateReminderMutation(:final nodeId):
      if (!registry.containsNode(nodeId)) {
        return 'Cannot update reminder: no mapping for $nodeId';
      }
      return null;
    case UpdateTableMutation(:final nodeId):
      if (!registry.containsNode(nodeId)) {
        return 'Cannot update table: no mapping for $nodeId';
      }
      return null;
  }
}

class _FizzleCommand extends EditCommand {
  final String reason;

  _FizzleCommand({required this.reason});

  @override
  HistoryBehavior get historyBehavior => HistoryBehavior.nonHistorical;

  @override
  void execute(EditContext context, CommandExecutor executor) {
    debugPrint('KETION: Fizzled structural command: $reason');
  }
}

class _KetionPersistenceSupport {
  final EditorIdentityRegistry registry;
  final String pageId;
  final MutableDocument document;
  final MutableDocumentComposer composer;
  final EditorPersistenceCoordinator coordinator;
  final EditorPersistenceSnapshot snapshot;
  final KetionSuperEditorAdapter adapter;

  const _KetionPersistenceSupport({
    required this.registry,
    required this.pageId,
    required this.document,
    required this.composer,
    required this.coordinator,
    required this.snapshot,
    required this.adapter,
  });

  void runWithSemanticScope(Set<String> nodeIds, void Function() body) {
    final isReconciling = registry.hasSnapshot;
    final scope = isReconciling ? const <String>{} : nodeIds;
    if (scope.isNotEmpty) {
      for (final id in scope) {
        adapter.cancelPendingPersistence(id);
      }
      adapter.beginSemanticMutation(scope);
    }
    try {
      body();
    } finally {
      if (scope.isNotEmpty) {
        Future.microtask(() {
          adapter.endSemanticMutation(scope);
        });
      }
    }
  }

  void ensurePendingMapping(String nodeId) {
    if (!registry.containsNode(nodeId)) {
      registry.registerPendingMapping(
        nodeId: nodeId,
        blockId: const Uuid().v7(),
      );
    }
  }

  String? resolveParentBlockIdForNode(DocumentNode node, String blockId) {
    final meta = node.metadata;
    if (meta['forceRootLevel'] == true || meta['depth'] == 0) {
      return null;
    }
    if (meta.containsKey('parentBlockId')) {
      final rawParent = meta['parentBlockId'] as String?;
      if (rawParent == null || rawParent.isEmpty) return null;
      return registry.blockIdForNode(rawParent) ?? rawParent;
    }
    return snapshot.getBlock(blockId)?.parentBlockId;
  }

  void persistMutation(SemanticMutation mutation, CommandExecutor executor) {
    persistence_mutations.EditorPersistenceMutation? persistenceMutation;
    try {
      switch (mutation) {
        case SplitBlockMutation(:final originalNodeId, :final newNodeId):
          persistenceMutation = _buildSplitPayload(originalNodeId, newNodeId);
        case MergeBlocksMutation(:final survivorNodeId, :final victimNodeId):
          persistenceMutation =
              _buildMergePayload(survivorNodeId, victimNodeId);
        case DeleteBlockMutation(:final nodeId):
          persistenceMutation = _buildDeletePayload(nodeId);
        case InsertBlockMutation m:
          persistenceMutation = _buildInsertPayload(m);
        case MoveBlockMutation(:final nodeId):
          persistenceMutation = _buildMovePayload(nodeId);
        case ChangeBlockTypeMutation(:final nodeId):
          persistenceMutation = _buildChangeBlockTypePayload(nodeId);
        case IndentBlockMutation(:final nodeId):
          persistenceMutation = _buildIndentPayload(nodeId);
        case UnindentBlockMutation(:final nodeId):
          persistenceMutation = _buildUnindentPayload(nodeId);
        case ToggleBlockExpandedMutation(:final nodeId, :final isExpanded):
          persistenceMutation = _buildToggleExpandedPayload(nodeId, isExpanded);
        case UpdateReminderMutation(:final nodeId):
          persistenceMutation = _buildUpdateReminderPayload(nodeId);
        case UpdateTableMutation(:final nodeId):
          persistenceMutation = _buildUpdateTablePayload(nodeId);
      }
    } catch (e) {
      debugPrint(
        'KETION: Payload building failed for ${mutation.runtimeType}: $e',
      );
      return;
    }

    debugPrint(
      'KETION: In persistToKetionSynchronously for ${mutation.runtimeType}, payload=$persistenceMutation',
    );
    if (persistenceMutation == null) return;

    if (!coordinator.enqueue(persistenceMutation)) {
      debugPrint(
        'KETION: Coordinator rejected mutation ${mutation.runtimeType}',
      );
      return;
    }

    snapshot.applyMutation(persistenceMutation);

    if (mutation is IndentBlockMutation || mutation is UnindentBlockMutation) {
      final nodeId = mutation is IndentBlockMutation
          ? mutation.nodeId
          : (mutation as UnindentBlockMutation).nodeId;
      final node = document.getNodeById(nodeId);
      final blockId = registry.blockIdForNode(nodeId);
      if (node != null && blockId != null) {
        final block = snapshot.getBlock(blockId);
        final newDepth = _calculateDepth(block?.parentBlockId, snapshot);
        _updateDocumentNodeMetadata(node, newDepth, block);
        _updateDescendantDepths(blockId, newDepth, executor);
        executor.logChanges([DocumentEdit(NodeChangeEvent(node.id))]);

        if (block?.parentBlockId != null) {
          final parentBlock = snapshot.getBlock(block!.parentBlockId!);
          if (parentBlock != null) {
            final parentNodeId = registry.nodeIdForBlock(parentBlock.blockId);
            final parentNode = parentNodeId != null
                ? document.getNodeById(parentNodeId)
                : null;
            final isToggle = parentBlock.type == 'toggle' ||
                (parentNode != null &&
                    KetionToggleComponentBuilder.isToggleNode(parentNode));
            if (isToggle &&
                parentNode != null &&
                parentNode.metadata['isExpanded'] == false) {
              adapter.restoreSubtree(parentBlock.blockId);
              final updatedParentMetadata = Map<String, dynamic>.from(
                parentNode.metadata,
              )..['isExpanded'] = true;
              if (parentNode is ParagraphNode) {
                document.replaceNodeById(
                  parentNode.id,
                  parentNode.copyAndReplaceMetadata(updatedParentMetadata),
                );
              }
              executor.logChanges([
                DocumentEdit(NodeChangeEvent(parentNode.id)),
              ]);
            }
          }
        }
      }
    } else if (mutation is SplitBlockMutation) {
      final newNodeId = mutation.newNodeId;
      final node = document.getNodeById(newNodeId);
      final blockId = registry.blockIdForNode(newNodeId);
      if (node != null && blockId != null) {
        final block = snapshot.getBlock(blockId);
        final newDepth = _calculateDepth(block?.parentBlockId, snapshot);
        _updateDocumentNodeMetadata(node, newDepth, block);
        executor.logChanges([DocumentEdit(NodeChangeEvent(node.id))]);
      }
    } else if (mutation is InsertBlockMutation) {
      final newNodeId = mutation.newNodeId;
      final node = document.getNodeById(newNodeId);
      final blockId = registry.blockIdForNode(newNodeId);
      if (node != null && blockId != null) {
        final block = snapshot.getBlock(blockId);
        final newDepth = _calculateDepth(block?.parentBlockId, snapshot);
        _updateDocumentNodeMetadata(node, newDepth, block);
        executor.logChanges([DocumentEdit(NodeChangeEvent(node.id))]);
      }
    } else if (mutation is MoveBlockMutation) {
      final nodeId = mutation.nodeId;
      final node = document.getNodeById(nodeId);
      final blockId = registry.blockIdForNode(nodeId);
      if (node != null && blockId != null) {
        final block = snapshot.getBlock(blockId);
        final newDepth = _calculateDepth(block?.parentBlockId, snapshot);
        _updateDocumentNodeMetadata(node, newDepth, block);
        _updateDescendantDepths(blockId, newDepth, executor);
        executor.logChanges([DocumentEdit(NodeChangeEvent(node.id))]);
      }
    } else if (mutation is ChangeBlockTypeMutation) {
      final nodeId = mutation.nodeId;
      final node = document.getNodeById(nodeId);
      final blockId = registry.blockIdForNode(nodeId);
      if (node != null && blockId != null) {
        final block = snapshot.getBlock(blockId);
        final newDepth = _calculateDepth(block?.parentBlockId, snapshot);
        _updateDocumentNodeMetadata(node, newDepth, block);
        _updateDescendantDepths(blockId, newDepth, executor);
        executor.logChanges([DocumentEdit(NodeChangeEvent(node.id))]);
      }
    }
  }

  void _updateDocumentNodeMetadata(
    DocumentNode node,
    int newDepth,
    BlockSnapshot? block,
  ) {
    final newMetadata = <String, dynamic>{
      ...node.metadata,
      'depth': newDepth,
      if (block != null) 'blockId': block.blockId,
      if (block?.parentBlockId != null) 'parentBlockId': block!.parentBlockId,
      if (block != null) 'position': block.position,
    };
    if (block?.parentBlockId == null) {
      newMetadata.remove('parentBlockId');
    }
    newMetadata.remove('forceRootLevel');

    if (node is ParagraphNode) {
      document.replaceNodeById(
        node.id,
        node.copyAndReplaceMetadata(newMetadata),
      );
    } else if (node is ListItemNode) {
      final replacement = node.type == ListItemType.ordered
          ? ListItemNode.ordered(
              id: node.id,
              text: node.text,
              indent: newDepth,
              metadata: newMetadata,
            )
          : ListItemNode.unordered(
              id: node.id,
              text: node.text,
              indent: newDepth,
              metadata: newMetadata,
            );
      document.replaceNodeById(node.id, replacement);
    } else if (node is TaskNode) {
      final replacement = TaskNode(
        id: node.id,
        text: node.text,
        isComplete: node.isComplete,
        indent: newDepth,
        metadata: newMetadata,
      );
      document.replaceNodeById(node.id, replacement);
    } else if (node is KetionTableNode) {
      document.replaceNodeById(
        node.id,
        node.copyAndReplaceMetadata(newMetadata),
      );
    } else {
      try {
        node.metadata['depth'] = newDepth;
        if (block?.parentBlockId != null) {
          node.metadata['parentBlockId'] = block!.parentBlockId;
        } else {
          node.metadata.remove('parentBlockId');
        }
        node.metadata.remove('forceRootLevel');
      } catch (_) {}
    }
  }

  int _calculateDepth(
    String? parentBlockId,
    EditorPersistenceSnapshot snapshot,
  ) {
    int depth = 0;
    String? currentParentId = parentBlockId;
    final visited = <String>{};
    while (currentParentId != null && !visited.contains(currentParentId)) {
      visited.add(currentParentId);
      depth++;
      final parent = snapshot.getBlock(currentParentId);
      if (parent != null) {
        currentParentId = parent.parentBlockId;
      } else {
        final parentNodeId =
            registry.nodeIdForBlock(currentParentId) ?? currentParentId;
        final parentNode = document.getNodeById(parentNodeId);
        final rawParent = parentNode?.metadata['parentBlockId'] as String?;
        currentParentId = rawParent != null
            ? (registry.blockIdForNode(rawParent) ?? rawParent)
            : null;
      }
    }
    return depth;
  }

  void _updateDescendantDepths(
    String parentBlockId,
    int parentDepth,
    CommandExecutor executor, [
    Set<String>? visited,
  ]) {
    final seen = visited ?? <String>{};
    if (seen.contains(parentBlockId)) return;
    seen.add(parentBlockId);

    final children = snapshot.activeBlocks
        .where((b) => b.parentBlockId == parentBlockId)
        .toList();
    for (final child in children) {
      if (seen.contains(child.blockId)) continue;
      final childNodeId = registry.nodeIdForBlock(child.blockId);
      if (childNodeId != null) {
        final childNode = document.getNodeById(childNodeId);
        if (childNode != null) {
          final childDepth = parentDepth + 1;
          _updateDocumentNodeMetadata(childNode, childDepth, child);
          executor.logChanges([DocumentEdit(NodeChangeEvent(childNode.id))]);
          _updateDescendantDepths(child.blockId, childDepth, executor, seen);
        }
      }
    }
  }

  double _calculatePositionInDocument({
    required String nodeId,
    required String? targetParentBlockId,
  }) {
    BlockSnapshot? previousSibling;
    var prevNode = document.getNodeBeforeById(nodeId);
    while (prevNode != null) {
      final pBlockId = registry.blockIdForNode(prevNode.id);
      if (pBlockId != null) {
        final pBlock = snapshot.getBlock(pBlockId);
        if (pBlock != null && !pBlock.deleted) {
          final pParent = prevNode.metadata.containsKey('parentBlockId') ||
                  prevNode.metadata.containsKey('forceRootLevel') ||
                  prevNode.metadata['depth'] == 0
              ? resolveParentBlockIdForNode(prevNode, pBlockId)
              : pBlock.parentBlockId;
          if (pParent == targetParentBlockId) {
            previousSibling = pBlock;
            break;
          }
        }
      }
      prevNode = document.getNodeBeforeById(prevNode.id);
    }

    BlockSnapshot? nextSibling;
    final node = document.getNodeById(nodeId);
    final nodeDepth = node != null ? getNodeDepth(node) : 0;
    var nextNode = document.getNodeAfterById(nodeId);
    while (nextNode != null && getNodeDepth(nextNode) > nodeDepth) {
      nextNode = document.getNodeAfterById(nextNode.id);
    }
    while (nextNode != null) {
      final nBlockId = registry.blockIdForNode(nextNode.id);
      if (nBlockId != null) {
        final nBlock = snapshot.getBlock(nBlockId);
        if (nBlock != null && !nBlock.deleted) {
          final nParent = nextNode.metadata.containsKey('parentBlockId') ||
                  nextNode.metadata.containsKey('forceRootLevel') ||
                  nextNode.metadata['depth'] == 0
              ? resolveParentBlockIdForNode(nextNode, nBlockId)
              : nBlock.parentBlockId;
          if (nParent == targetParentBlockId) {
            nextSibling = nBlock;
            break;
          }
        }
      }
      nextNode = document.getNodeAfterById(nextNode.id);
    }

    return SiblingPositionManager.calculatePositionBetween(
      previousSibling?.position,
      nextSibling?.position,
    );
  }

  persistence_mutations.SplitBlockMutation? _buildSplitPayload(
    String originalNodeId,
    String newNodeId,
  ) {
    final originalBlockId = registry.blockIdForNode(originalNodeId)!;
    final newBlockId = registry.blockIdForNode(newNodeId)!;

    final originalNode = document.getNodeById(originalNodeId);
    final newNode = document.getNodeById(newNodeId);
    if (originalNode == null || newNode == null) {
      throw StateError('Split produced unexpected document state');
    }

    final originalData = BlockDataSerializer.encodeDocumentNode(originalNode);
    final newData = BlockDataSerializer.encodeDocumentNode(newNode);
    final newType = BlockDataSerializer.blockTypeFor(newNode);

    final rawParent = newNode.metadata['parentBlockId'] as String?;
    final origParent = originalNode.metadata['parentBlockId'] as String?;
    final rawFallback = origParent != null
        ? (registry.blockIdForNode(origParent) ?? origParent)
        : null;
    final isRoot =
        newNode.metadata['forceRootLevel'] == true || newNode.metadata['depth'] == 0;
    final providedParentBlockId = isRoot
        ? null
        : (rawParent != null
            ? (registry.blockIdForNode(rawParent) ?? rawParent)
            : rawFallback);

    return StructuralMutationBuilder.buildSplitMutation(
      pageId: pageId,
      originalBlockId: originalBlockId,
      originalData: originalData,
      newBlockId: newBlockId,
      newData: newData,
      newType: newType,
      snapshot: snapshot,
      providedParentBlockId: providedParentBlockId,
    );
  }

  persistence_mutations.MergeBlocksMutation? _buildMergePayload(
    String survivorNodeId,
    String victimNodeId,
  ) {
    final survivorBlockId = registry.blockIdForNode(survivorNodeId)!;
    final victimBlockId = registry.blockIdForNode(victimNodeId)!;

    registry.recordTombstone(nodeId: victimNodeId, blockId: victimBlockId);
    registry.removeMappingForNode(victimNodeId);
    registry.removeContentHash(victimNodeId);

    final survivorNode = document.getNodeById(survivorNodeId);
    if (survivorNode == null) {
      throw StateError('Merge produced unexpected document state');
    }

    final survivorData = BlockDataSerializer.encodeDocumentNode(survivorNode);

    return StructuralMutationBuilder.buildMergeMutation(
      pageId: pageId,
      survivorBlockId: survivorBlockId,
      survivorData: survivorData,
      victimBlockId: victimBlockId,
      snapshot: snapshot,
    );
  }

  persistence_mutations.DeleteBlockMutation? _buildDeletePayload(
    String nodeId,
  ) {
    final blockId = registry.blockIdForNode(nodeId)!;

    registry.recordTombstone(nodeId: nodeId, blockId: blockId);
    registry.removeMappingForNode(nodeId);
    registry.removeContentHash(nodeId);

    return StructuralMutationBuilder.buildDeleteMutation(
      pageId: pageId,
      blockId: blockId,
      snapshot: snapshot,
    );
  }

  persistence_mutations.InsertBlockMutation? _buildInsertPayload(
    InsertBlockMutation mutation,
  ) {
    final newNodeId = mutation.newNodeId;
    final node = document.getNodeById(newNodeId);
    if (node == null) return null;

    final newBlockId = registry.blockIdForNode(newNodeId)!;
    final data = BlockDataSerializer.encodeDocumentNode(node);
    final type = BlockDataSerializer.blockTypeFor(node);

    final rawParent = node.metadata['parentBlockId'] as String?;
    final forceRootLevel = node.metadata['forceRootLevel'] == true ||
        (node.metadata['depth'] == 0 && (rawParent == null || rawParent.isEmpty));

    final providedParentBlockId = forceRootLevel
        ? null
        : (rawParent != null
            ? (registry.blockIdForNode(rawParent) ?? rawParent)
            : null);

    final hasExplicitParent = forceRootLevel || rawParent != null;

    String? previousBlockId;
    String? nextBlockId;

    if (hasExplicitParent) {
      var prevNode = document.getNodeBeforeById(newNodeId);
      while (prevNode != null) {
        final pBlockId = registry.blockIdForNode(prevNode.id);
        if (pBlockId != null) {
          final pBlock = snapshot.getBlock(pBlockId);
          final pParent = pBlock?.parentBlockId ??
              (prevNode.metadata['parentBlockId'] as String?);
          final resolvedPParent = pParent != null
              ? (registry.blockIdForNode(pParent) ?? pParent)
              : null;
          if (resolvedPParent == providedParentBlockId) {
            previousBlockId = pBlockId;
            break;
          }
        }
        prevNode = document.getNodeBeforeById(prevNode.id);
      }

      var nextNode = document.getNodeAfterById(newNodeId);
      while (nextNode != null) {
        final nBlockId = registry.blockIdForNode(nextNode.id);
        if (nBlockId != null) {
          final nBlock = snapshot.getBlock(nBlockId);
          final nParent = nBlock?.parentBlockId ??
              (nextNode.metadata['parentBlockId'] as String?);
          final resolvedNParent = nParent != null
              ? (registry.blockIdForNode(nParent) ?? nParent)
              : null;
          if (resolvedNParent == providedParentBlockId) {
            nextBlockId = nBlockId;
            break;
          }
        }
        nextNode = document.getNodeAfterById(nextNode.id);
      }
    } else {
      final previousNodeId = document.getNodeBeforeById(newNodeId)?.id;
      final nextNodeId = document.getNodeAfterById(newNodeId)?.id;

      previousBlockId =
          previousNodeId != null ? registry.blockIdForNode(previousNodeId) : null;
      nextBlockId =
          nextNodeId != null ? registry.blockIdForNode(nextNodeId) : null;
    }

    final previousNode = previousBlockId != null
        ? resolveNodeByBlockId(
            blockId: previousBlockId,
            document: document,
            registry: registry,
          )
        : null;

    final previousMetadata =
        previousNode?.metadata ?? const <String, dynamic>{};

    final previousBlockIsToggle = previousMetadata['listType'] == 'toggle' ||
        previousMetadata['type'] == 'toggle' ||
        (previousMetadata['blockType'] is NamedAttribution &&
            (previousMetadata['blockType'] as NamedAttribution).name ==
                'toggle');

    return StructuralMutationBuilder.buildInsertMutation(
      pageId: pageId,
      blockId: newBlockId,
      data: data,
      type: type,
      previousBlockId: previousBlockId,
      nextBlockId: nextBlockId,
      providedParentBlockId: providedParentBlockId,
      snapshot: snapshot,
      previousBlockIsToggle: previousBlockIsToggle,
      forceRootLevel: forceRootLevel,
    );
  }

  persistence_mutations.MoveBlockMutation? _buildMovePayload(String nodeId) {
    final blockId = registry.blockIdForNode(nodeId);
    if (blockId == null) return null;

    final node = document.getNodeById(nodeId);
    final rawParent = node?.metadata['parentBlockId'] as String?;
    final forceRootLevel = node?.metadata['forceRootLevel'] == true ||
        (node?.metadata['depth'] == 0 && (rawParent == null || rawParent.isEmpty));

    final providedParentBlockId = forceRootLevel
        ? null
        : (rawParent != null
            ? (registry.blockIdForNode(rawParent) ?? rawParent)
            : null);

    final hasExplicitParent = forceRootLevel || rawParent != null;

    String? previousBlockId;
    String? nextBlockId;

    if (hasExplicitParent) {
      var prevNode = document.getNodeBeforeById(nodeId);
      while (prevNode != null) {
        final pBlockId = registry.blockIdForNode(prevNode.id);
        if (pBlockId != null) {
          final pBlock = snapshot.getBlock(pBlockId);
          final pParent = (prevNode.metadata['parentBlockId'] as String?) ??
              pBlock?.parentBlockId;
          final resolvedPParent = pParent != null
              ? (registry.blockIdForNode(pParent) ?? pParent)
              : null;
          if (resolvedPParent == providedParentBlockId) {
            previousBlockId = pBlockId;
            break;
          }
        }
        prevNode = document.getNodeBeforeById(prevNode.id);
      }

      var nextNode = document.getNodeAfterById(nodeId);
      final nodeDepth = node != null ? getNodeDepth(node) : 0;
      while (nextNode != null && getNodeDepth(nextNode) > nodeDepth) {
        nextNode = document.getNodeAfterById(nextNode.id);
      }
      while (nextNode != null) {
        final nBlockId = registry.blockIdForNode(nextNode.id);
        if (nBlockId != null) {
          final nBlock = snapshot.getBlock(nBlockId);
          final nParent = (nextNode.metadata['parentBlockId'] as String?) ??
              nBlock?.parentBlockId;
          final resolvedNParent = nParent != null
              ? (registry.blockIdForNode(nParent) ?? nParent)
              : null;
          if (resolvedNParent == providedParentBlockId) {
            nextBlockId = nBlockId;
            break;
          }
        }
        nextNode = document.getNodeAfterById(nextNode.id);
      }
    } else {
      final previousNode = document.getNodeBeforeById(nodeId);
      final nextNode = document.getNodeAfterById(nodeId);

      previousBlockId =
          previousNode != null ? registry.blockIdForNode(previousNode.id) : null;
      nextBlockId =
          nextNode != null ? registry.blockIdForNode(nextNode.id) : null;
    }

    final previousNode = previousBlockId != null
        ? resolveNodeByBlockId(
            blockId: previousBlockId,
            document: document,
            registry: registry,
          )
        : null;
    final previousBlockIsToggle = previousNode != null &&
        KetionToggleComponentBuilder.isToggleNode(previousNode);

    return StructuralMutationBuilder.buildMoveMutation(
      pageId: pageId,
      blockId: blockId,
      previousBlockId: previousBlockId,
      nextBlockId: nextBlockId,
      snapshot: snapshot,
      providedParentBlockId: providedParentBlockId,
      previousBlockIsToggle: previousBlockIsToggle,
      forceRootLevel: forceRootLevel,
    );
  }

  persistence_mutations.ChangeBlockTypeMutation? _buildChangeBlockTypePayload(
    String nodeId,
  ) {
    final blockId = registry.blockIdForNode(nodeId);
    if (blockId == null) return null;

    final node = document.getNodeById(nodeId);
    if (node == null) {
      throw StateError('ChangeBlockType produced unexpected document state');
    }

    final data = BlockDataSerializer.encodeDocumentNode(node);
    final type = BlockDataSerializer.blockTypeFor(node);
    final existingBlock = snapshot.getBlock(blockId);
    final resolvedParentBlockId = resolveParentBlockIdForNode(node, blockId);
    final hasExplicitHierarchyChange = existingBlock != null &&
        (existingBlock.parentBlockId != resolvedParentBlockId ||
            node.metadata['forceRootLevel'] == true);

    final newPosition = hasExplicitHierarchyChange
        ? _calculatePositionInDocument(
            nodeId: nodeId,
            targetParentBlockId: resolvedParentBlockId,
          )
        : null;

    return StructuralMutationBuilder.buildChangeBlockTypeMutation(
      pageId: pageId,
      blockId: blockId,
      newData: data,
      newType: type,
      snapshot: snapshot,
      parentBlockId: resolvedParentBlockId,
      position: newPosition,
      updateHierarchy: hasExplicitHierarchyChange,
    );
  }

  persistence_mutations.MoveBlockMutation? _buildIndentPayload(String nodeId) {
    final blockId = registry.blockIdForNode(nodeId);
    if (blockId == null) return null;

    final node = document.getNodeById(nodeId);
    if (node == null) return null;

    return StructuralMutationBuilder.buildIndentMutation(
      pageId: pageId,
      blockId: blockId,
      snapshot: snapshot,
    );
  }

  persistence_mutations.MoveBlockMutation? _buildUnindentPayload(
    String nodeId,
  ) {
    final blockId = registry.blockIdForNode(nodeId);
    if (blockId == null) return null;

    final node = document.getNodeById(nodeId);
    if (node == null) return null;

    final documentBlockOrder = document
        .map((n) => registry.blockIdForNode(n.id))
        .whereType<String>()
        .toList();

    return StructuralMutationBuilder.buildUnindentMutation(
      pageId: pageId,
      blockId: blockId,
      snapshot: snapshot,
      documentBlockOrder: documentBlockOrder,
    );
  }

  persistence_mutations.UpdateToggleMutation? _buildToggleExpandedPayload(
    String nodeId,
    bool isExpanded,
  ) {
    final blockId = registry.blockIdForNode(nodeId)!;

    final node = document.getNodeById(nodeId);
    if (node == null) {
      throw StateError('ToggleExpanded produced unexpected document state');
    }

    final data = BlockDataSerializer.encodeDocumentNode(node);
    final type = BlockDataSerializer.blockTypeFor(node);

    return persistence_mutations.UpdateToggleMutation(
      pageId: pageId,
      blockId: blockId,
      data: data,
      type: type,
      parentBlockId: resolveParentBlockIdForNode(node, blockId),
      position: (node.metadata['position'] as num?)?.toDouble() ??
          snapshot.getBlock(blockId)?.position ??
          0.0,
      expectedVersion: registry.getBlockVersion(blockId),
      blockCreatedAt:
          registry.getBlockCreatedAt(blockId) ?? DateTime.now().toUtc(),
      createdAt: DateTime.now().toUtc(),
      isExpanded: isExpanded,
      contentHash: EditorIdentityRegistry.hashContent(data),
    );
  }

  persistence_mutations.UpdateBlockMutation? _buildUpdateReminderPayload(
    String nodeId,
  ) {
    final blockId = registry.blockIdForNode(nodeId)!;

    final node = document.getNodeById(nodeId);
    if (node == null) {
      throw StateError('UpdateReminder produced unexpected document state');
    }

    final data = BlockDataSerializer.encodeDocumentNode(node);
    final type = BlockDataSerializer.blockTypeFor(node);

    return persistence_mutations.UpdateBlockMutation(
      pageId: pageId,
      blockId: blockId,
      data: data,
      type: type,
      parentBlockId: resolveParentBlockIdForNode(node, blockId),
      position: (node.metadata['position'] as num?)?.toDouble() ??
          snapshot.getBlock(blockId)?.position ??
          0.0,
      expectedVersion: registry.getBlockVersion(blockId),
      blockCreatedAt:
          registry.getBlockCreatedAt(blockId) ?? DateTime.now().toUtc(),
      createdAt: DateTime.now().toUtc(),
      contentHash: EditorIdentityRegistry.hashContent(data),
    );
  }

  persistence_mutations.UpdateBlockMutation? _buildUpdateTablePayload(
    String nodeId,
  ) {
    final blockId = registry.blockIdForNode(nodeId)!;

    final node = document.getNodeById(nodeId);
    if (node == null) {
      throw StateError('UpdateTable produced unexpected document state');
    }

    // Validation to prevent persistence of malformed tables
    final tableNode = node as KetionTableNode;
    final columnCount = tableNode.columnCount;
    final rowsList = tableNode.rows;
    if (columnCount < 1) {
      throw StateError('Table has invalid columnCount: $columnCount');
    }
    if (rowsList.isEmpty) {
      throw StateError('Table has no rows');
    }
    for (int i = 0; i < rowsList.length; i++) {
      final row = rowsList[i];
      final cells = row.cells;
      if (cells.length != columnCount) {
        throw StateError(
          'Table row $i has ${cells.length} cells, expected $columnCount',
        );
      }
      for (int j = 0; j < cells.length; j++) {
        final cell = cells[j];
        if (cell.id.isEmpty) {
          throw StateError('Table cell at $i,$j has no ID');
        }
      }
    }

    final data = BlockDataSerializer.encodeDocumentNode(node);
    final type = BlockDataSerializer.blockTypeFor(node);

    return persistence_mutations.UpdateBlockMutation(
      pageId: pageId,
      blockId: blockId,
      data: data,
      type: type,
      parentBlockId: resolveParentBlockIdForNode(node, blockId),
      position: (node.metadata['position'] as num?)?.toDouble() ??
          snapshot.getBlock(blockId)?.position ??
          0.0,
      expectedVersion: registry.getBlockVersion(blockId),
      blockCreatedAt:
          registry.getBlockCreatedAt(blockId) ?? DateTime.now().toUtc(),
      createdAt: DateTime.now().toUtc(),
      contentHash: EditorIdentityRegistry.hashContent(data),
    );
  }
}

class _KetionDelegatingCommand extends EditCommand {
  final SemanticMutation mutation;
  final EditRequest originalRequest;
  final _KetionPersistenceSupport persistence;
  final void Function(String, KetionReminderNode)? onReminderInserted;

  EditorIdentityRegistry get registry => persistence.registry;
  String get pageId => persistence.pageId;
  MutableDocument get document => persistence.document;
  MutableDocumentComposer get composer => persistence.composer;
  EditorPersistenceCoordinator get coordinator => persistence.coordinator;
  EditorPersistenceSnapshot get snapshot => persistence.snapshot;
  KetionSuperEditorAdapter get adapter => persistence.adapter;

  _KetionDelegatingCommand({
    required this.mutation,
    required this.originalRequest,
    required this.persistence,
    this.onReminderInserted,
  });

  @override
  HistoryBehavior get historyBehavior => HistoryBehavior.undoable;

  @override
  void execute(EditContext context, CommandExecutor executor) {
    final originalCommand = _createOriginalCommand();
    if (originalCommand == null) {
      debugPrint(
        'KETION: Could not create original command for ${mutation.runtimeType}',
      );
      return;
    }

    final request = originalRequest;
    final isReconciling = registry.hasSnapshot;

    final Set<String> scopeNodeIds = {};
    if (!isReconciling) {
      if (mutation is ChangeBlockTypeMutation) {
        scopeNodeIds.add((mutation as ChangeBlockTypeMutation).nodeId);
      } else if (mutation is SplitBlockMutation) {
        scopeNodeIds.add((mutation as SplitBlockMutation).originalNodeId);
        scopeNodeIds.add((mutation as SplitBlockMutation).newNodeId);
      } else if (mutation is MergeBlocksMutation) {
        scopeNodeIds.add((mutation as MergeBlocksMutation).survivorNodeId);
        scopeNodeIds.add((mutation as MergeBlocksMutation).victimNodeId);
      } else if (mutation is InsertBlockMutation) {
        scopeNodeIds.add((mutation as InsertBlockMutation).newNodeId);
      } else if (mutation is DeleteBlockMutation) {
        scopeNodeIds.add((mutation as DeleteBlockMutation).nodeId);
      } else if (mutation is MoveBlockMutation) {
        scopeNodeIds.add((mutation as MoveBlockMutation).nodeId);
      } else if (mutation is IndentBlockMutation) {
        scopeNodeIds.add((mutation as IndentBlockMutation).nodeId);
      } else if (mutation is UnindentBlockMutation) {
        scopeNodeIds.add((mutation as UnindentBlockMutation).nodeId);
      } else if (mutation is ToggleBlockExpandedMutation) {
        scopeNodeIds.add((mutation as ToggleBlockExpandedMutation).nodeId);
      } else if (mutation is UpdateReminderMutation) {
        scopeNodeIds.add((mutation as UpdateReminderMutation).nodeId);
      } else if (mutation is UpdateTableMutation) {
        scopeNodeIds.add((mutation as UpdateTableMutation).nodeId);
      }

      if (scopeNodeIds.isNotEmpty) {
        for (final id in scopeNodeIds) {
          adapter.cancelPendingPersistence(id);
        }
        adapter.beginSemanticMutation(scopeNodeIds);
      }
    }

    try {
      if (request is ConvertSlashCommandRequest) {
        final reqToCreate = request.innerRequest;
        final handlesDeletion = reqToCreate is HandlesSlashDeletion;

        final node = document.getNodeById(request.target.nodeId);
        if (node is TextNode && !handlesDeletion) {
          final textLength = node.text.toPlainText().length;
          final safeStart = request.target.slashStartIndex.clamp(0, textLength);
          final safeEnd = request.target.slashEndIndex.clamp(0, textLength);

          if (safeEnd > safeStart) {
            final deleteCommand = DeleteContentCommand(
              documentRange: DocumentRange(
                start: DocumentPosition(
                  nodeId: request.target.nodeId,
                  nodePosition: TextNodePosition(offset: safeStart),
                ),
                end: DocumentPosition(
                  nodeId: request.target.nodeId,
                  nodePosition: TextNodePosition(offset: safeEnd),
                ),
              ),
            );
            executor.executeCommand(deleteCommand);
          }

          composer.setSelectionWithReason(
            DocumentSelection.collapsed(
              position: DocumentPosition(
                nodeId: request.target.nodeId,
                nodePosition: TextNodePosition(offset: safeStart),
              ),
            ),
          );
        }
      }

      executor.executeCommand(originalCommand);

      if (isReconciling) {
        return; // Skip persistence and side-effects during history replay
      }

      if (mutation is SplitBlockMutation) {
        final newNodeId = (mutation as SplitBlockMutation).newNodeId;
        if (!registry.containsNode(newNodeId)) {
          registry.registerPendingMapping(
            nodeId: newNodeId,
            blockId: const Uuid().v7(),
          );
        }
      } else if (mutation is InsertBlockMutation) {
        final newNodeId = (mutation as InsertBlockMutation).newNodeId;
        if (!registry.containsNode(newNodeId)) {
          registry.registerPendingMapping(
            nodeId: newNodeId,
            blockId: const Uuid().v7(),
          );
        }
      }

      if (request is SplitParagraphRequest) {
        composer.setSelectionWithReason(
          DocumentSelection.collapsed(
            position: DocumentPosition(
              nodeId: request.newNodeId,
              nodePosition: const TextNodePosition(offset: 0),
            ),
          ),
        );
      } else if (request is SplitCalloutRequest) {
        composer.setSelectionWithReason(
          DocumentSelection.collapsed(
            position: DocumentPosition(
              nodeId: request.newNodeId,
              nodePosition: const TextNodePosition(offset: 0),
            ),
          ),
        );
      } else if (request is SplitListItemRequest) {
        composer.setSelectionWithReason(
          DocumentSelection.collapsed(
            position: DocumentPosition(
              nodeId: request.newNodeId,
              nodePosition: const TextNodePosition(offset: 0),
            ),
          ),
        );
      } else if (request is SplitExistingTaskRequest) {
        final newNodeId = (mutation as SplitBlockMutation).newNodeId;
        composer.setSelectionWithReason(
          DocumentSelection.collapsed(
            position: DocumentPosition(
              nodeId: newNodeId,
              nodePosition: const TextNodePosition(offset: 0),
            ),
          ),
        );
      } else if (request is InsertNodeAtCaretRequest) {
        final newNode = request.node;
        if (newNode is TextNode) {
          composer.setSelectionWithReason(
            DocumentSelection.collapsed(
              position: DocumentPosition(
                nodeId: newNode.id,
                nodePosition:
                    TextNodePosition(offset: newNode.text.toPlainText().length),
              ),
            ),
          );
        } else {
          composer.setSelectionWithReason(
            DocumentSelection.collapsed(
              position: DocumentPosition(
                nodeId: newNode.id,
                nodePosition: const UpstreamDownstreamNodePosition.downstream(),
              ),
            ),
          );
        }
      }

      persistToKetionSynchronously(executor);

      if (mutation is IndentBlockMutation ||
          mutation is UnindentBlockMutation) {
        final currentSelection = composer.selection;
        if (currentSelection != null) {
          composer.setSelectionWithReason(
            currentSelection,
            SelectionChangeType.placeCaret,
          );
        }
      }

      if (request is InsertReminderRequest) {
        final newNodeId = (mutation as InsertBlockMutation).newNodeId;
        final node = document.getNodeById(newNodeId);
        if (node is KetionReminderNode) {
          onReminderInserted?.call(pageId, node);
        }
      }
    } finally {
      if (scopeNodeIds.isNotEmpty) {
        Future.microtask(() {
          adapter.endSemanticMutation(scopeNodeIds);
        });
      }
    }
  }

  EditCommand? _createOriginalCommand() {
    final reqToCreate = originalRequest is ConvertSlashCommandRequest
        ? (originalRequest as ConvertSlashCommandRequest).innerRequest
        : originalRequest;

    switch (mutation) {
      case SplitBlockMutation():
        if (reqToCreate is SplitParagraphRequest) {
          final req = reqToCreate;
          final targetNode = document.getNodeById(req.nodeId);
          if (targetNode is KetionCalloutNode) {
            return SplitCalloutCommand(
              SplitCalloutRequest(
                nodeId: req.nodeId,
                newNodeId: req.newNodeId,
                splitOffset: req.splitPosition.offset,
              ),
            );
          }
          return SplitParagraphCommand(
            nodeId: req.nodeId,
            splitPosition: req.splitPosition,
            newNodeId: req.newNodeId,
            replicateExistingMetadata: req.replicateExistingMetadata,
            attributionsToExtendToNewParagraph:
                req.attributionsToExtendToNewParagraph,
          );
        }
        if (reqToCreate is SplitListItemRequest) {
          final req = reqToCreate;
          return SplitListItemCommand(
            nodeId: req.nodeId,
            splitPosition: req.splitPosition,
            newNodeId: req.newNodeId,
          );
        }
        if (reqToCreate is SplitExistingTaskRequest) {
          final req = reqToCreate;
          return SplitExistingTaskCommand(
            nodeId: req.existingNodeId,
            splitOffset: req.splitOffset,
            newNodeId: (mutation as SplitBlockMutation).newNodeId,
          );
        }
        if (reqToCreate is SplitCalloutRequest) {
          final req = reqToCreate;
          return SplitCalloutCommand(
            SplitCalloutRequest(
              nodeId: req.nodeId,
              newNodeId: req.newNodeId,
              splitOffset: req.splitOffset,
            ),
          );
        }
        return null;

      case MergeBlocksMutation():
        if (reqToCreate is CombineParagraphsRequest) {
          final req = reqToCreate;
          return CombineParagraphsCommand(
            firstNodeId: req.firstNodeId,
            secondNodeId: req.secondNodeId,
          );
        }
        return null;

      case DeleteBlockMutation():
        if (reqToCreate is DeleteNodeRequest) {
          final req = reqToCreate;
          return DeleteNodeCommand(nodeId: req.nodeId);
        }
        return null;

      case InsertBlockMutation():
        if (reqToCreate is InsertNodeAtIndexRequest) {
          final req = reqToCreate;
          return InsertNodeAtIndexCommand(
            nodeIndex: req.nodeIndex,
            newNode: req.newNode,
          );
        }
        if (reqToCreate is InsertNodeBeforeNodeRequest) {
          final req = reqToCreate;
          return InsertNodeBeforeNodeCommand(
            existingNodeId: req.existingNodeId,
            newNode: req.newNode,
          );
        }
        if (reqToCreate is InsertNodeAfterNodeRequest) {
          final req = reqToCreate;
          return InsertNodeAfterNodeCommand(
            existingNodeId: req.existingNodeId,
            newNode: req.newNode,
          );
        }
        if (reqToCreate is InsertNodeAtCaretRequest) {
          final req = reqToCreate;
          return InsertNodeAtCaretCommand(newNode: req.node);
        }
        if (reqToCreate is InsertReminderRequest) {
          final req = reqToCreate;
          final newNodeId = (mutation as InsertBlockMutation).newNodeId;
          final dueAt = DateTime.now().add(const Duration(hours: 1));
          final node = KetionReminderNode(
            id: newNodeId,
            title: 'New Reminder',
            dueAt: dueAt.toIso8601String(),
          );
          return InsertNodeAfterNodeCommand(
            existingNodeId: req.nodeId,
            newNode: node,
          );
        }
        return null;

      case MoveBlockMutation():
        if (reqToCreate is MoveBlockRequest) {
          final req = reqToCreate;
          return _MoveBlockCommand(
            sourceNodeId: req.sourceNodeId,
            targetNodeId: req.targetNodeId,
            isBefore: req.isBefore,
            registry: registry,
            snapshot: snapshot,
          );
        }
        if (reqToCreate is MoveNodeRequest) {
          final req = reqToCreate;
          return _MoveSubtreeCommand(
            nodeId: req.nodeId,
            newIndex: req.newIndex,
            registry: registry,
            snapshot: snapshot,
          );
        }
        return null;

      case ChangeBlockTypeMutation():
        if (reqToCreate is ConvertParagraphToListItemRequest) {
          final req = reqToCreate;
          return ConvertParagraphToListItemCommand(
            nodeId: req.nodeId,
            type: req.type,
          );
        }
        if (reqToCreate is ConvertParagraphToTaskRequest) {
          final req = reqToCreate;
          return ConvertParagraphToTaskCommand(nodeId: req.nodeId);
        }
        if (reqToCreate is ChangeParagraphBlockTypeRequest) {
          final req = reqToCreate;
          return ChangeParagraphBlockTypeCommand(
            nodeId: req.nodeId,
            blockType: req.blockType,
          );
        }
        if (reqToCreate is ConvertListItemToParagraphRequest) {
          final req = reqToCreate;
          final node = document.getNodeById(req.nodeId);
          final metadata = <String, dynamic>{
            if (node != null) ...node.metadata,
            if (req.paragraphMetadata != null) ...req.paragraphMetadata!,
          };
          return ConvertListItemToParagraphCommand(
            nodeId: req.nodeId,
            paragraphMetadata: metadata,
          );
        }
        if (reqToCreate is ConvertTaskToParagraphRequest) {
          final req = reqToCreate;
          final node = document.getNodeById(req.nodeId);
          return ConvertTaskToParagraphCommand(
            nodeId: req.nodeId,
            paragraphMetadata:
                node != null ? Map<String, dynamic>.from(node.metadata) : null,
          );
        }
        if (reqToCreate is ChangeListItemTypeRequest) {
          final req = reqToCreate;
          return ChangeListItemTypeCommand(
            nodeId: req.nodeId,
            newType: req.newType,
          );
        }
        if (reqToCreate is ConvertToCalloutRequest) {
          final req = reqToCreate;
          int? startIndex;
          int? endIndex;
          if (originalRequest is ConvertSlashCommandRequest) {
            startIndex = (originalRequest as ConvertSlashCommandRequest)
                .target
                .slashStartIndex;
            endIndex = (originalRequest as ConvertSlashCommandRequest)
                .target
                .slashEndIndex;
          }
          return ConvertToCalloutCommand(
            ConvertToCalloutRequest(
              nodeId: req.nodeId,
              icon: req.icon,
              color: req.color,
              slashStartIndex: startIndex,
              slashEndIndex: endIndex,
            ),
          );
        }
        if (reqToCreate is ConvertCalloutToParagraphRequest) {
          final req = reqToCreate;
          return ConvertCalloutToParagraphCommand(
            ConvertCalloutToParagraphRequest(nodeId: req.nodeId),
          );
        }
        if (reqToCreate is ChangeParagraphMetadataRequest) {
          return ChangeParagraphMetadataCommand(reqToCreate);
        }
        return null;

      case IndentBlockMutation():
        final nodeId = (mutation as IndentBlockMutation).nodeId;
        return _KetionIndentNodeCommand(nodeId: nodeId);

      case UnindentBlockMutation():
        final nodeId = (mutation as UnindentBlockMutation).nodeId;
        return _KetionUnindentNodeCommand(nodeId: nodeId);

      case ToggleBlockExpandedMutation():
        if (reqToCreate is ToggleExpandedRequest) {
          final req = reqToCreate;
          final node = document.getNodeById(req.nodeId);
          if (node != null) {
            final blockId = registry.blockIdForNode(req.nodeId) ??
                (node.metadata['blockId'] as String?) ??
                req.nodeId;
            if (req.isExpanded) {
              adapter.restoreSubtree(blockId);
            } else {
              adapter.hideSubtree(blockId);
            }
            return ChangeParagraphMetadataCommand(
              ChangeParagraphMetadataRequest(
                nodeId: req.nodeId,
                metadata: {
                  ...node.metadata,
                  'isExpanded': req.isExpanded,
                },
              ),
            );
          }
        }
        return null;

      case UpdateReminderMutation():
        if (reqToCreate is UpdateReminderRequest) {
          final req = reqToCreate;
          return UpdateReminderCommand(
            nodeId: req.nodeId,
            title: req.title,
            dueAt: req.dueAt,
            completed: req.completed,
          );
        }
        return null;

      case UpdateTableMutation():
        if (reqToCreate is UpdateTableRequest) {
          return reqToCreate.innerCommand;
        }
        return null;
    }
  }

  void persistToKetionSynchronously(CommandExecutor executor) {
    persistence.persistMutation(mutation, executor);
  }
}

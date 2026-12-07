import 'package:flutter/services.dart';
import 'package:super_editor/super_editor.dart';
import 'package:uuid/uuid.dart';

import '../../domain/commands/change_paragraph_metadata.dart';
import '../../domain/services/block_tree_service.dart';
import 'depth_wrapping_component_builder.dart';
import 'editor_identity_registry.dart';
import 'ketion_callout_node.dart';
import 'ketion_edit_requests.dart';
import 'ketion_toggle_component.dart';

/// Resolves the persistent block ID for [toggleNode] using [registry].
///
/// If [toggleNode] does not have a `blockId` in its metadata and cannot be
/// resolved via [registry], a new UUID v7 is allocated, registered as pending,
/// and assigned to `toggleNode.metadata['blockId']`.
///
/// Never falls back to `toggleNode.id`.
String resolveToggleBlockId({
  required TextNode toggleNode,
  Document? document,
  EditorIdentityRegistry? registry,
}) {
  var blockId = toggleNode.metadata['blockId'] as String? ??
      registry?.blockIdForNode(toggleNode.id);

  if (blockId == null || blockId.isEmpty) {
    blockId = const Uuid().v7();
    registry?.registerPendingMapping(
      nodeId: toggleNode.id,
      blockId: blockId,
    );
    if (document is MutableDocument && toggleNode is ParagraphNode) {
      document.replaceNodeById(
        toggleNode.id,
        toggleNode.copyWithAddedMetadata({'blockId': blockId}),
      );
    }
  }
  return blockId;
}

/// Inserts a new child block under [toggleNode] at the end of its subtree.
///
/// Both hardware Enter and IME Enter share this unified helper.
///
/// Ensures the toggle's persistent block ID is resolved through [registry],
/// expanding the toggle if collapsed, inserting the new child after the toggle's
/// last descendant, and placing the caret at offset 0 of the new child.
ParagraphNode insertToggleChild({
  required Editor editor,
  required Document document,
  required TextNode toggleNode,
  EditorIdentityRegistry? registry,
  String? newNodeId,
}) {
  final parentBlockId = resolveToggleBlockId(
    toggleNode: toggleNode,
    document: document,
    registry: registry,
  );

  final isExpanded = toggleNode.metadata['isExpanded'] == true;
  if (!isExpanded) {
    editor.execute([
      ToggleExpandedRequest(nodeId: toggleNode.id, isExpanded: true),
    ]);
  }

  final childId = newNodeId ?? Editor.createNodeId();
  final depth = toggleNode.metadata['depth'] as int? ?? 0;
  final childDepth = depth + 1;

  final lastDescendant = BlockTreeService.findLastDescendant(
    document,
    toggleNode,
    getNodeDepth,
  );

  final childNode = ParagraphNode(
    id: childId,
    text: AttributedText(),
    metadata: {
      'depth': childDepth,
      'parentBlockId': parentBlockId,
    },
  );

  editor.execute([
    InsertNodeAfterNodeRequest(
      existingNodeId: lastDescendant.id,
      newNode: childNode,
    ),
    ChangeSelectionRequest(
      DocumentSelection.collapsed(
        position: DocumentPosition(
          nodeId: childId,
          nodePosition: const TextNodePosition(offset: 0),
        ),
      ),
      SelectionChangeType.placeCaret,
      SelectionReason.userInteraction,
    ),
  ]);

  return childNode;
}

/// Splits [toggleNode] at [splitOffset] in the middle of its header.
///
/// Retains toggle metadata on the original header with text up to [splitOffset],
/// and inserts a new regular paragraph with the remaining text after the toggle's
/// entire child subtree with the toggle's depth and parentBlockId (outside the toggle subtree).
ParagraphNode splitToggleMiddleOfHeader({
  required Editor editor,
  required Document document,
  required TextNode toggleNode,
  required int splitOffset,
  EditorIdentityRegistry? registry,
  String? newNodeId,
}) {
  final text = toggleNode.text;
  final startText = text.copyText(0, splitOffset);
  final endText = text.copyText(splitOffset);

  // 1. Truncate toggle header text to startText
  final updatedToggle = (toggleNode as ParagraphNode).copyParagraphWith(text: startText);
  (document as MutableDocument).replaceNodeById(toggleNode.id, updatedToggle);

  // 2. Resolve sibling metadata: same depth and parentBlockId as the toggle
  final depth = toggleNode.metadata['depth'] as int? ?? 0;
  final parentBlockId = toggleNode.metadata['parentBlockId'] as String?;

  // 3. Find the last descendant so the new sibling is outside the toggle's subtree
  final lastDescendant = BlockTreeService.findLastDescendant(
    document,
    updatedToggle,
    getNodeDepth,
  );

  final newSiblingId = newNodeId ?? Editor.createNodeId();

  // If registry is provided, register pending mapping for the new paragraph
  if (registry != null && registry.blockIdForNode(newSiblingId) == null) {
    registry.registerPendingMapping(
      nodeId: newSiblingId,
      blockId: const Uuid().v7(),
    );
  }

  // 4. Create new normal sibling paragraph (NO toggle metadata)
  final newNode = ParagraphNode(
    id: newSiblingId,
    text: endText,
    metadata: {
      'depth': depth,
      if (parentBlockId != null && parentBlockId.isNotEmpty)
        'parentBlockId': parentBlockId,
      if (parentBlockId == null || parentBlockId.isEmpty)
        'forceRootLevel': true,
    },
  );

  // 5. Insert new node after lastDescendant and place caret at offset 0
  editor.execute([
    InsertNodeAfterNodeRequest(
      existingNodeId: lastDescendant.id,
      newNode: newNode,
    ),
    ChangeSelectionRequest(
      DocumentSelection.collapsed(
        position: DocumentPosition(
          nodeId: newSiblingId,
          nodePosition: const TextNodePosition(offset: 0),
        ),
      ),
      SelectionChangeType.placeCaret,
      SelectionReason.userInteraction,
    ),
  ]);

  return newNode;
}

/// Resolves a [DocumentNode] by looking up [blockId] in [registry],
/// falling back to scanning [document] for matching `node.metadata['blockId']` or `node.id`.
DocumentNode? resolveNodeByBlockId({
  required String blockId,
  required Document document,
  EditorIdentityRegistry? registry,
}) {
  final nodeId = registry?.nodeIdForBlock(blockId);
  if (nodeId != null) {
    final node = document.getNodeById(nodeId);
    if (node != null) return node;
  }
  return findDocumentNode(document, blockId);
}

/// Finds the nearest enclosing toggle ancestor for [node] by walking
/// the persistent `parentBlockId` chain.
///
/// Returns null if [node] is not inside any toggle.
TextNode? findNearestToggleAncestor({
  required DocumentNode node,
  required Document document,
  EditorIdentityRegistry? registry,
}) {
  String? currentParentId = node.metadata['parentBlockId'] as String?;
  final visited = <String>{};

  while (currentParentId != null &&
      currentParentId.isNotEmpty &&
      !visited.contains(currentParentId)) {
    visited.add(currentParentId);
    final parentNode = resolveNodeByBlockId(
      blockId: currentParentId,
      document: document,
      registry: registry,
    );
    if (parentNode == null) break;

    if (parentNode is TextNode &&
        KetionToggleComponentBuilder.isToggleNode(parentNode)) {
      return parentNode;
    }

    currentParentId = parentNode.metadata['parentBlockId'] as String?;
  }

  // Structural fallback: if parentBlockId chain is incomplete, search backwards
  // for the nearest valid toggle at the expected depth.
  final nodeDepth = node.metadata['depth'] as int? ?? 0;
  if (nodeDepth > 0) {
    final nodeIndex = document.getNodeIndexById(node.id);
    if (nodeIndex > 0) {
      for (int i = nodeIndex - 1; i >= 0; i--) {
        final prevNode = document.getNodeAt(i);
        if (prevNode == null) continue;
        final prevDepth = prevNode.metadata['depth'] as int? ?? 0;
        if (prevDepth < nodeDepth) {
          if (prevNode is TextNode &&
              KetionToggleComponentBuilder.isToggleNode(prevNode)) {
            return prevNode;
          }
          // Stopped at nearest lower-depth structural boundary
          break;
        }
      }
    }
  }
  return null;
}

/// Resolves the immediate parent node of [node] via its persistent `parentBlockId`,
/// falling back to the nearest preceding lower-depth node in [document].
DocumentNode? resolveImmediateParentNode({
  required DocumentNode node,
  required Document document,
  EditorIdentityRegistry? registry,
}) {
  final parentBlockId = node.metadata['parentBlockId'] as String?;
  if (parentBlockId != null && parentBlockId.isNotEmpty) {
    final parent = resolveNodeByBlockId(
      blockId: parentBlockId,
      document: document,
      registry: registry,
    );
    if (parent != null) {
      return parent;
    }
  }

  final nodeDepth = getNodeDepth(node);
  if (nodeDepth <= 0) return null;

  final nodeIndex = document.getNodeIndexById(node.id);
  for (int i = nodeIndex - 1; i >= 0; i--) {
    final prev = document.getNodeAt(i);
    if (prev == null) continue;
    if (getNodeDepth(prev) < nodeDepth) {
      return prev;
    }
  }
  return null;
}

/// Checks whether [node] is a direct child of a toggle block (as opposed to
/// being nested under another non-toggle block inside a toggle).
bool isDirectChildOfToggle(
  DocumentNode node,
  Document document, [
  EditorIdentityRegistry? registry,
]) {
  final parent = resolveImmediateParentNode(
    node: node,
    document: document,
    registry: registry,
  );
  return parent != null && KetionToggleComponentBuilder.isToggleNode(parent);
}

/// Checks whether [node] is inside the body of a toggle by walking its persistent parent chain.
bool isInsideToggleBody(
  DocumentNode node,
  Document document, [
  EditorIdentityRegistry? registry,
]) {
  return findNearestToggleAncestor(
    node: node,
    document: document,
    registry: registry,
  ) != null;
}

/// Implements list-like exit behavior when Enter is pressed on an empty toggle body paragraph.
///
/// Moves the paragraph outside the innermost toggle subtree, updating its persistent
/// parentBlockId, depth, and sibling position.
ParagraphNode? exitToggleBodyOnEmpty({
  required Editor editor,
  required Document document,
  required TextNode node,
  EditorIdentityRegistry? registry,
}) {
  final toggle = findNearestToggleAncestor(
    node: node,
    document: document,
    registry: registry,
  );

  if (toggle == null || node is! ParagraphNode) {
    return null;
  }

  final toggleDepth = toggle.metadata['depth'] as int? ?? 0;
  final toggleParentBlockId =
      toggle.metadata['parentBlockId'] as String?;

  final lastDescendant = BlockTreeService.findLastDescendant(
    document,
    toggle,
    getNodeDepth,
  );

  final lastDescendantIndex =
      document.getNodeIndexById(lastDescendant.id);

  if (lastDescendantIndex < 0) {
    return null;
  }

  final updatedMetadata = Map<String, dynamic>.from(node.metadata)
    ..['depth'] = toggleDepth;

  if (toggleParentBlockId != null &&
      toggleParentBlockId.isNotEmpty) {
    updatedMetadata['parentBlockId'] = toggleParentBlockId;
    updatedMetadata.remove('forceRootLevel');
  } else {
    updatedMetadata.remove('parentBlockId');
    updatedMetadata['forceRootLevel'] = true;
  }

  final requests = <EditRequest>[
    // Move the existing paragraph after the complete toggle subtree first
    // so ChangeParagraphMetadataRequest applies final metadata without being
    // overwritten by _MoveSubtreeCommand.
    if (node.id != lastDescendant.id)
      MoveNodeRequest(
        nodeId: node.id,
        newIndex: lastDescendantIndex,
      ),

    ChangeParagraphMetadataRequest(
      nodeId: node.id,
      metadata: updatedMetadata,
    ),

    ChangeSelectionRequest(
      DocumentSelection.collapsed(
        position: DocumentPosition(
          nodeId: node.id,
          nodePosition: const TextNodePosition(offset: 0),
        ),
      ),
      SelectionChangeType.placeCaret,
      SelectionReason.userInteraction,
    ),
  ];

  try {
    editor.execute(requests);
  } catch (_) {
    // Fallback when editor lacks custom Ketion handlers (e.g. unit tests with only defaultRequestHandlers)
    if (document is MutableDocument) {
      document.replaceNodeById(
        node.id,
        node.copyAndReplaceMetadata(updatedMetadata),
      );
    }
    editor.execute([
      if (node.id != lastDescendant.id)
        MoveNodeRequest(
          nodeId: node.id,
          newIndex: lastDescendantIndex,
        ),
      ChangeSelectionRequest(
        DocumentSelection.collapsed(
          position: DocumentPosition(
            nodeId: node.id,
            nodePosition: const TextNodePosition(offset: 0),
          ),
        ),
        SelectionChangeType.placeCaret,
        SelectionReason.userInteraction,
      ),
    ]);
  }

  return node.copyAndReplaceMetadata(updatedMetadata);
}

/// Handles pressing Enter inside a toggle body block.
///
/// Shared between hardware Enter and Android IME newline request.
/// Moves the paragraph outside the innermost toggle subtree on Escape,
/// preserving its text content.
ParagraphNode? insertExitParagraphAfterToggle({
  required Editor editor,
  required Document document,
  required TextNode toggleNode,
  EditorIdentityRegistry? registry,
  String? newNodeId,
}) {
  final lastDescendant = BlockTreeService.findLastDescendant(
    document,
    toggleNode,
    getNodeDepth,
  );

  final toggleDepth = toggleNode.metadata['depth'] as int? ?? 0;
  final parentBlockId = toggleNode.metadata['parentBlockId'] as String?;

  final effectiveNewNodeId = newNodeId ?? Editor.createNodeId();

  final newNode = ParagraphNode(
    id: effectiveNewNodeId,
    text: AttributedText(),
    metadata: {
      'depth': toggleDepth,
      if (parentBlockId != null && parentBlockId.isNotEmpty)
        'parentBlockId': parentBlockId,
      if (parentBlockId == null || parentBlockId.isEmpty)
        'forceRootLevel': true,
    },
  );

  if (registry != null) {
    registry.registerPendingMapping(
      nodeId: effectiveNewNodeId,
      blockId: const Uuid().v7(),
    );
  }

  editor.execute([
    InsertNodeAfterNodeRequest(
      existingNodeId: lastDescendant.id,
      newNode: newNode,
    ),
    ChangeSelectionRequest(
      DocumentSelection.collapsed(
        position: DocumentPosition(
          nodeId: effectiveNewNodeId,
          nodePosition: const TextNodePosition(offset: 0),
        ),
      ),
      SelectionChangeType.placeCaret,
      SelectionReason.userInteraction,
    ),
  ]);

  return newNode;
}

ParagraphNode? exitToggleBodyOnEscape({
  required Editor editor,
  required Document document,
  required TextNode node,
  EditorIdentityRegistry? registry,
}) {
  final toggle = findNearestToggleAncestor(
    node: node,
    document: document,
    registry: registry,
  );

  if (toggle == null) return null;

  return insertExitParagraphAfterToggle(
    editor: editor,
    document: document,
    toggleNode: toggle,
    registry: registry,
  );
}

bool isEmptyToggleExitLine(TextNode node) =>
    node.text.toPlainText().trim().isEmpty;

ParagraphNode? executeToggleBodyEnter({
  required Editor editor,
  required Document document,
  required TextNode node,
  required int caretOffset,
  EditorIdentityRegistry? registry,
  String? newNodeId,
}) {
  // Empty paragraph: exit the innermost toggle
  if (isEmptyToggleExitLine(node)) {
    return exitToggleBodyOnEmpty(
      editor: editor,
      document: document,
      node: node,
      registry: registry,
    );
  }

  final parentBlockId = node.metadata['parentBlockId'] as String?;
  final depth = node.metadata['depth'] as int? ?? 1;

  // Caret at the end of paragraph: insert empty sibling inside the same parent
  if (caretOffset == node.text.length) {
    final lastDescendant = BlockTreeService.findLastDescendant(
      document,
      node,
      getNodeDepth,
    );

    final childId = newNodeId ?? Editor.createNodeId();
    if (registry != null && registry.blockIdForNode(childId) == null) {
      registry.registerPendingMapping(
        nodeId: childId,
        blockId: const Uuid().v7(),
      );
    }

    final newSibling = ParagraphNode(
      id: childId,
      text: AttributedText(),
      metadata: {
        'depth': depth,
        if (parentBlockId != null && parentBlockId.isNotEmpty)
          'parentBlockId': parentBlockId,
      },
    );

    editor.execute([
      InsertNodeAfterNodeRequest(
        existingNodeId: lastDescendant.id,
        newNode: newSibling,
      ),
      ChangeSelectionRequest(
        DocumentSelection.collapsed(
          position: DocumentPosition(
            nodeId: childId,
            nodePosition: const TextNodePosition(offset: 0),
          ),
        ),
        SelectionChangeType.placeCaret,
        SelectionReason.userInteraction,
      ),
    ]);

    return newSibling;
  }

  // Caret in the middle of paragraph: split text at caret inside the same parent
  final text = node.text;
  final startText = text.copyText(0, caretOffset);
  final endText = text.copyText(caretOffset);

  if (document is MutableDocument && node is ParagraphNode) {
    document.replaceNodeById(
      node.id,
      node.copyParagraphWith(text: startText),
    );
  }

  final newSiblingId = newNodeId ?? Editor.createNodeId();
  if (registry != null && registry.blockIdForNode(newSiblingId) == null) {
    registry.registerPendingMapping(
      nodeId: newSiblingId,
      blockId: const Uuid().v7(),
    );
  }

  final newSibling = ParagraphNode(
    id: newSiblingId,
    text: endText,
    metadata: {
      'depth': depth,
      if (parentBlockId != null && parentBlockId.isNotEmpty)
        'parentBlockId': parentBlockId,
    },
  );

  editor.execute([
    InsertNodeAfterNodeRequest(
      existingNodeId: node.id,
      newNode: newSibling,
    ),
    ChangeSelectionRequest(
      DocumentSelection.collapsed(
        position: DocumentPosition(
          nodeId: newSiblingId,
          nodePosition: const TextNodePosition(offset: 0),
        ),
      ),
      SelectionChangeType.placeCaret,
      SelectionReason.userInteraction,
    ),
  ]);

  return newSibling;
}

ExecutionInstruction handleToggleBodyEnter({
  required SuperEditorContext editContext,
  required TextNode node,
  EditorIdentityRegistry? registry,
}) {
  final selection = editContext.composer.selection;
  if (selection == null || !selection.isCollapsed) {
    return ExecutionInstruction.continueExecution;
  }

  final position = selection.extent.nodePosition;
  if (position is! TextNodePosition) {
    return ExecutionInstruction.continueExecution;
  }

  final movedNode = executeToggleBodyEnter(
    editor: editContext.editor,
    document: editContext.document,
    node: node,
    caretOffset: position.offset,
    registry: registry,
  );

  return movedNode == null
      ? ExecutionInstruction.continueExecution
      : ExecutionInstruction.haltExecution;
}

ExecutionInstruction exitToggleBodyWhenEscapePressed({
  required SuperEditorContext editContext,
  required KeyEvent keyEvent,
  EditorIdentityRegistry? registry,
}) {
  if (keyEvent.logicalKey != LogicalKeyboardKey.escape ||
      keyEvent is! KeyDownEvent) {
    return ExecutionInstruction.continueExecution;
  }

  final selection = editContext.composer.selection;
  if (selection == null || !selection.isCollapsed) {
    return ExecutionInstruction.continueExecution;
  }

  final node = editContext.document.getNodeById(selection.extent.nodeId);
  if (node is! TextNode ||
      !isInsideToggleBody(node, editContext.document, registry)) {
    return ExecutionInstruction.continueExecution;
  }

  final movedNode = exitToggleBodyOnEscape(
    editor: editContext.editor,
    document: editContext.document,
    node: node,
    registry: registry,
  );

  return movedNode == null
      ? ExecutionInstruction.continueExecution
      : ExecutionInstruction.haltExecution;
}

ExecutionInstruction splitToggleWhenEnterPressed({
  required SuperEditorContext editContext,
  required KeyEvent keyEvent,
  EditorIdentityRegistry? registry,
}) {
  if (keyEvent.logicalKey != LogicalKeyboardKey.enter &&
      keyEvent.logicalKey != LogicalKeyboardKey.numpadEnter) {
    return ExecutionInstruction.continueExecution;
  }

  if (keyEvent is! KeyDownEvent) {
    return ExecutionInstruction.continueExecution;
  }

  try {
    if (HardwareKeyboard.instance.isShiftPressed) {
      return ExecutionInstruction.continueExecution;
    }
  } catch (_) {
    // HardwareKeyboard not initialized in some test environments
  }

  final selection = editContext.composer.selection;
  if (selection == null || !selection.isCollapsed) {
    return ExecutionInstruction.continueExecution;
  }

  final node = editContext.document.getNodeById(selection.extent.nodeId);
  if (node is! TextNode) {
    return ExecutionInstruction.continueExecution;
  }

  if (KetionToggleComponentBuilder.isToggleNode(node)) {
    final text = node.text;
    final position = selection.extent.nodePosition as TextNodePosition;

    if (position.offset == text.length) {
      final isExpanded =
          node.metadata['isExpanded'] as bool? ?? true;

      if (!isExpanded) {
        insertExitParagraphAfterToggle(
          editor: editContext.editor,
          document: editContext.document,
          toggleNode: node,
          registry: registry,
        );
      } else {
        insertToggleChild(
          editor: editContext.editor,
          document: editContext.document,
          toggleNode: node,
          registry: registry,
        );
      }

      return ExecutionInstruction.haltExecution;
    }

    splitToggleMiddleOfHeader(
      editor: editContext.editor,
      document: editContext.document,
      toggleNode: node,
      splitOffset: position.offset,
      registry: registry,
    );
    return ExecutionInstruction.haltExecution;
  }

  if (isInsideToggleBody(node, editContext.document, registry)) {
    if (node is ListItemNode || node is TaskNode) {
      return ExecutionInstruction.continueExecution;
    }
    return handleToggleBodyEnter(
      editContext: editContext,
      node: node,
      registry: registry,
    );
  }

  return ExecutionInstruction.continueExecution;
}

ExecutionInstruction indentParagraphWhenTabPressed({
  required SuperEditorContext editContext,
  required KeyEvent keyEvent,
}) {
  if (keyEvent.logicalKey != LogicalKeyboardKey.tab) {
    return ExecutionInstruction.continueExecution;
  }

  if (keyEvent is! KeyDownEvent && keyEvent is! KeyRepeatEvent) {
    return ExecutionInstruction.continueExecution;
  }

  final hardwareKeyboard = HardwareKeyboard.instance;
  if (hardwareKeyboard.isControlPressed ||
      hardwareKeyboard.isAltPressed ||
      hardwareKeyboard.isMetaPressed ||
      hardwareKeyboard.isShiftPressed) {
    return ExecutionInstruction.continueExecution;
  }

  final selection = editContext.composer.selection;
  if (selection == null || selection.base.nodeId != selection.extent.nodeId) {
    return ExecutionInstruction.haltExecution;
  }

  final node = editContext.document.getNodeById(selection.extent.nodeId);
  if (node == null) {
    return ExecutionInstruction.haltExecution;
  }

  if (node is ListItemNode) {
    editContext.editor.execute([IndentListItemRequest(nodeId: node.id)]);
  } else if (node is TaskNode) {
    editContext.editor.execute([IndentTaskRequest(node.id)]);
  } else if (node is ParagraphNode || node is KetionCalloutNode) {
    editContext.editor.execute([IndentParagraphRequest(node.id)]);
  }

  return ExecutionInstruction.haltExecution;
}

ExecutionInstruction unindentParagraphWhenShiftTabPressed({
  required SuperEditorContext editContext,
  required KeyEvent keyEvent,
}) {
  if (keyEvent.logicalKey != LogicalKeyboardKey.tab) {
    return ExecutionInstruction.continueExecution;
  }

  if (keyEvent is! KeyDownEvent && keyEvent is! KeyRepeatEvent) {
    return ExecutionInstruction.continueExecution;
  }

  final hardwareKeyboard = HardwareKeyboard.instance;
  if (hardwareKeyboard.isControlPressed ||
      hardwareKeyboard.isAltPressed ||
      hardwareKeyboard.isMetaPressed ||
      !hardwareKeyboard.isShiftPressed) {
    return ExecutionInstruction.continueExecution;
  }

  final selection = editContext.composer.selection;
  if (selection == null || selection.base.nodeId != selection.extent.nodeId) {
    return ExecutionInstruction.haltExecution;
  }

  final node = editContext.document.getNodeById(selection.extent.nodeId);
  if (node == null) {
    return ExecutionInstruction.haltExecution;
  }

  if (node is ListItemNode) {
    editContext.editor.execute([UnIndentListItemRequest(nodeId: node.id)]);
  } else if (node is TaskNode) {
    editContext.editor.execute([UnIndentTaskRequest(node.id)]);
  } else if (node is ParagraphNode || node is KetionCalloutNode) {
    editContext.editor.execute([UnIndentParagraphRequest(node.id)]);
  }

  return ExecutionInstruction.haltExecution;
}

ExecutionInstruction unindentParagraphWhenBackspacePressed({
  required SuperEditorContext editContext,
  required KeyEvent keyEvent,
}) {
  if (keyEvent.logicalKey != LogicalKeyboardKey.backspace) {
    return ExecutionInstruction.continueExecution;
  }

  if (keyEvent is! KeyDownEvent) {
    return ExecutionInstruction.continueExecution;
  }

  final selection = editContext.composer.selection;
  if (selection == null || !selection.isCollapsed) {
    return ExecutionInstruction.continueExecution;
  }

  final position = selection.extent.nodePosition;
  if (position is! TextNodePosition || position.offset > 0) {
    // Non-empty item where Backspace should delete text
    return ExecutionInstruction.continueExecution;
  }

  final node = editContext.document.getNodeById(selection.extent.nodeId);
  if (node == null) {
    return ExecutionInstruction.continueExecution;
  }

  if (node is ListItemNode) {
    final indent = node.metadata['depth'] as int? ?? node.indent;
    if (indent > 0) {
      // Nested bullet that should first outdent
      editContext.editor.execute([
        UnIndentListItemRequest(nodeId: node.id),
      ]);
      return ExecutionInstruction.haltExecution;
    } else if (node.text.isEmpty) {
      // First-level empty bullet converts to normal paragraph
      editContext.editor.execute([
        ConvertListItemToParagraphRequest(nodeId: node.id),
      ]);
      return ExecutionInstruction.haltExecution;
    }
    return ExecutionInstruction.continueExecution;
  }

  if (node is TaskNode) {
    final indent = node.metadata['depth'] as int? ?? node.indent;
    if (indent > 0) {
      // Nested task that should first outdent
      editContext.editor.execute([
        UnIndentTaskRequest(node.id),
      ]);
      return ExecutionInstruction.haltExecution;
    } else if (node.text.isEmpty) {
      // First-level empty task converts to normal paragraph
      editContext.editor.execute([
        ConvertTaskToParagraphRequest(nodeId: node.id),
      ]);
      return ExecutionInstruction.haltExecution;
    }
    return ExecutionInstruction.continueExecution;
  }

  if (node is ParagraphNode) {
    final depth = node.metadata['depth'] as int? ?? 0;
    if (depth > 0) {
      editContext.editor.execute([
        UnIndentParagraphRequest(node.id),
      ]);
      return ExecutionInstruction.haltExecution;
    }
  }

  return ExecutionInstruction.continueExecution;
}

ExecutionInstruction unindentParagraphWhenEnterPressedOnEmpty({
  required SuperEditorContext editContext,
  required KeyEvent keyEvent,
}) {
  if (keyEvent.logicalKey != LogicalKeyboardKey.enter &&
      keyEvent.logicalKey != LogicalKeyboardKey.numpadEnter) {
    return ExecutionInstruction.continueExecution;
  }

  if (keyEvent is! KeyDownEvent) {
    return ExecutionInstruction.continueExecution;
  }

  final hardwareKeyboard = HardwareKeyboard.instance;
  if (hardwareKeyboard.isShiftPressed) {
    return ExecutionInstruction.continueExecution;
  }

  final selection = editContext.composer.selection;
  if (selection == null || !selection.isCollapsed) {
    return ExecutionInstruction.continueExecution;
  }

  final node = editContext.document.getNodeById(selection.extent.nodeId);
  if (node == null) {
    return ExecutionInstruction.continueExecution;
  }

  if (node is TextNode && (node is TaskNode || node is ListItemNode)) {
    final indent = node.metadata['depth'] as int? ??
        (node is TaskNode ? node.indent : (node as ListItemNode).indent);
    final hasParent = node.metadata['parentBlockId'] is String &&
        (node.metadata['parentBlockId'] as String).isNotEmpty;
    if (indent > 0 &&
        node.text.isEmpty &&
        hasParent &&
        !isDirectChildOfToggle(node, editContext.document)) {
      editContext.editor.execute([
        if (node is TaskNode)
          UnIndentTaskRequest(node.id)
        else
          UnIndentListItemRequest(nodeId: node.id),
      ]);
      return ExecutionInstruction.haltExecution;
    }
    return ExecutionInstruction.continueExecution;
  }

  if (node is! ParagraphNode) {
    return ExecutionInstruction.continueExecution;
  }

  if (KetionToggleComponentBuilder.isToggleNode(node)) {
    return ExecutionInstruction.continueExecution;
  }

  if (isInsideToggleBody(node, editContext.document)) {
    return ExecutionInstruction.continueExecution;
  }

  final depth = node.metadata['depth'] as int? ?? 0;
  if (depth > 0 && node.text.isEmpty) {
    editContext.editor.execute([
      UnIndentParagraphRequest(node.id),
    ]);
    return ExecutionInstruction.haltExecution;
  }

  return ExecutionInstruction.continueExecution;
}

import 'dart:async';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:super_editor/super_editor.dart';
import 'package:ketion/features/editor/presentation/widgets/depth_wrapping_component_builder.dart';
import 'package:ketion/features/editor/presentation/widgets/ketion_list_item_component.dart';
import 'package:ketion/features/editor/presentation/widgets/ketion_toggle_component.dart';
import 'package:ketion/features/editor/presentation/widgets/editor_identity_registry.dart';
import 'package:ketion/features/editor/presentation/widgets/ketion_toggle_keyboard_actions.dart';
import 'package:ketion/features/editor/services/editor_persistence_coordinator.dart';
import 'package:ketion/features/editor/services/editor_persistence_mutations.dart';
import 'package:ketion/features/editor/services/editor_persistence_snapshot.dart';
import 'package:ketion/features/editor/services/structural_mutation_builder.dart';

class FakeSuperEditorContext implements SuperEditorContext {
  @override
  final Editor editor;
  @override
  final Document document;
  @override
  final DocumentComposer composer;

  FakeSuperEditorContext({
    required this.editor,
    required this.document,
    required this.composer,
  });

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class TestPersistenceCoordinator implements EditorPersistenceCoordinator {
  final List<EditorPersistenceMutation> mutations = [];
  final _controller = StreamController<EditorPersistenceMutation>.broadcast();

  @override
  bool enqueue(EditorPersistenceMutation mutation) {
    mutations.add(mutation);
    _controller.add(mutation);
    return true;
  }

  @override
  Stream<EditorPersistenceMutation> get onMutationSuccess => _controller.stream;

  @override
  Future<bool> flush() async => true;

  @override
  void close() {}

  @override
  EditorPersistenceGateway get gateway => throw UnimplementedError();

  @override
  bool get hasFailedMutations => false;

  @override
  String? get lastError => null;

  @override
  bool get hasPendingMutations => false;

  @override
  List<EditorPersistenceMutation> get failedMutations => const [];

  @override
  Future<bool> retryFailed() async => true;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Toggle Behavior & Interactions', () {
    test(
        'KetionToggleComponentBuilder recognizes toggle nodes in expanded & collapsed states',
        () {
      final document = MutableDocument();
      final editor = Editor(editables: {Editor.documentKey: document});
      final builder = KetionToggleComponentBuilder(editor);

      final collapsedNode = ParagraphNode(
        id: 'toggle-collapsed',
        text: AttributedText('Collapsed toggle'),
        metadata: const {
          'blockType': NamedAttribution('toggle'),
          'isExpanded': false,
        },
      );

      final expandedNode = ParagraphNode(
        id: 'toggle-expanded',
        text: AttributedText('Expanded toggle'),
        metadata: const {
          'blockType': 'toggle',
          'isExpanded': true,
        },
      );

      final collapsedVm = builder.createViewModel(document, collapsedNode)
          as KetionToggleComponentViewModel?;
      final expandedVm = builder.createViewModel(document, expandedNode)
          as KetionToggleComponentViewModel?;

      expect(collapsedVm, isNotNull);
      expect(collapsedVm!.isExpanded, isFalse);

      expect(expandedVm, isNotNull);
      expect(expandedVm!.isExpanded, isTrue);
    });

    test('Enter at the end of a toggle heading creates child when none exists',
        () {
      final toggleNode = ParagraphNode(
        id: 'toggle-1',
        text: AttributedText('Toggle Header'),
        metadata: const {
          'blockId': 'toggle-1',
          'blockType': NamedAttribution('toggle'),
          'isExpanded': true,
          'depth': 0,
        },
      );

      final document = MutableDocument(nodes: [toggleNode]);
      final composer = MutableDocumentComposer(
        initialSelection: const DocumentSelection.collapsed(
          position: DocumentPosition(
            nodeId: 'toggle-1',
            nodePosition:
                TextNodePosition(offset: 13), // end of "Toggle Header"
          ),
        ),
      );

      final editor = Editor(
        editables: {
          Editor.documentKey: document,
          Editor.composerKey: composer,
        },
        requestHandlers: [
          ...defaultRequestHandlers.whereType<EditRequestHandler>(),
        ],
      );

      final editContext = FakeSuperEditorContext(
        editor: editor,
        document: document,
        composer: composer,
      );

      final result = splitToggleWhenEnterPressed(
        editContext: editContext,
        keyEvent: const KeyDownEvent(
          physicalKey: PhysicalKeyboardKey.enter,
          logicalKey: LogicalKeyboardKey.enter,
          timeStamp: Duration.zero,
        ),
      );

      expect(result, ExecutionInstruction.haltExecution);
      expect(document.nodeCount, 2);

      final childNode = document.getNodeAt(1)!;
      expect(childNode.metadata['parentBlockId'], 'toggle-1');
      expect(childNode.metadata['depth'], 1);
      expect(composer.selection?.extent.nodeId, childNode.id);
      expect(
        (composer.selection?.extent.nodePosition as TextNodePosition).offset,
        0,
      );
    });

    test(
        'Hardware Enter when node ID differs from persistent block ID resolves block ID and does not use node ID fallback',
        () {
      final toggleNode = ParagraphNode(
        id: 'editor-node-123',
        text: AttributedText('Toggle header'),
        metadata: const {
          'blockId': 'persistent-block-456',
          'blockType': NamedAttribution('toggle'),
          'listType': 'toggle',
          'isExpanded': true,
          'depth': 0,
        },
      );

      final document = MutableDocument(nodes: [toggleNode]);
      final composer = MutableDocumentComposer(
        initialSelection: const DocumentSelection.collapsed(
          position: DocumentPosition(
            nodeId: 'editor-node-123',
            nodePosition: TextNodePosition(offset: 13),
          ),
        ),
      );

      final editor = Editor(
        editables: {
          Editor.documentKey: document,
          Editor.composerKey: composer,
        },
        requestHandlers: [
          ...defaultRequestHandlers.whereType<EditRequestHandler>(),
        ],
      );

      final editContext = FakeSuperEditorContext(
        editor: editor,
        document: document,
        composer: composer,
      );

      final result = splitToggleWhenEnterPressed(
        editContext: editContext,
        keyEvent: const KeyDownEvent(
          physicalKey: PhysicalKeyboardKey.enter,
          logicalKey: LogicalKeyboardKey.enter,
          timeStamp: Duration.zero,
        ),
      );

      expect(result, ExecutionInstruction.haltExecution);
      expect(document.nodeCount, 2);

      final childNode = document.getNodeAt(1)!;
      expect(childNode.metadata['parentBlockId'], 'persistent-block-456');
      expect(childNode.metadata['parentBlockId'], isNot('editor-node-123'));
    });

    test(
        'Hardware Enter when persistent block ID is initially absent allocates UUID v7 and registers pending mapping',
        () {
      final toggleNode = ParagraphNode(
        id: 'editor-node-no-id',
        text: AttributedText('Toggle header'),
        metadata: const {
          'blockType': NamedAttribution('toggle'),
          'listType': 'toggle',
          'isExpanded': true,
          'depth': 0,
        },
      );

      final document = MutableDocument(nodes: [toggleNode]);
      final composer = MutableDocumentComposer(
        initialSelection: const DocumentSelection.collapsed(
          position: DocumentPosition(
            nodeId: 'editor-node-no-id',
            nodePosition: TextNodePosition(offset: 13),
          ),
        ),
      );

      final editor = Editor(
        editables: {
          Editor.documentKey: document,
          Editor.composerKey: composer,
        },
        requestHandlers: [
          ...defaultRequestHandlers.whereType<EditRequestHandler>(),
        ],
      );

      final registry = EditorIdentityRegistry();

      final editContext = FakeSuperEditorContext(
        editor: editor,
        document: document,
        composer: composer,
      );

      final result = splitToggleWhenEnterPressed(
        editContext: editContext,
        keyEvent: const KeyDownEvent(
          physicalKey: PhysicalKeyboardKey.enter,
          logicalKey: LogicalKeyboardKey.enter,
          timeStamp: Duration.zero,
        ),
        registry: registry,
      );

      expect(result, ExecutionInstruction.haltExecution);
      expect(document.nodeCount, 2);

      final childNode = document.getNodeAt(1)!;
      final toggleInDoc = document.getNodeById('editor-node-no-id')!;
      final allocatedBlockId = toggleInDoc.metadata['blockId'] as String?;
      expect(allocatedBlockId, isNotNull);
      expect(allocatedBlockId, isNotEmpty);
      expect(allocatedBlockId, isNot('editor-node-no-id'));
      expect(childNode.metadata['parentBlockId'], allocatedBlockId);
      expect(childNode.metadata['parentBlockId'], isNot('editor-node-no-id'));
      expect(registry.blockIdForNode('editor-node-no-id'), allocatedBlockId);
    });

    test(
        'Enter in middle of toggle header splits text and creates regular sibling outside toggle subtree',
        () {
      final toggleNode = ParagraphNode(
        id: 'toggle-header-node',
        text: AttributedText('Alpha Beta'),
        metadata: const {
          'blockId': 'toggle-header-block',
          'blockType': NamedAttribution('toggle'),
          'listType': 'toggle',
          'isExpanded': true,
          'depth': 0,
        },
      );

      final childNode1 = ParagraphNode(
        id: 'toggle-child-node',
        text: AttributedText('Child content'),
        metadata: const {
          'blockId': 'child-block-1',
          'parentBlockId': 'toggle-header-block',
          'depth': 1,
        },
      );

      final document = MutableDocument(nodes: [toggleNode, childNode1]);
      // Place caret between 'Alpha ' and 'Beta' (offset 6)
      final composer = MutableDocumentComposer(
        initialSelection: const DocumentSelection.collapsed(
          position: DocumentPosition(
            nodeId: 'toggle-header-node',
            nodePosition: TextNodePosition(offset: 6),
          ),
        ),
      );

      final editor = Editor(
        editables: {
          Editor.documentKey: document,
          Editor.composerKey: composer,
        },
        requestHandlers: [
          ...defaultRequestHandlers.whereType<EditRequestHandler>(),
        ],
      );

      final editContext = FakeSuperEditorContext(
        editor: editor,
        document: document,
        composer: composer,
      );

      final result = splitToggleWhenEnterPressed(
        editContext: editContext,
        keyEvent: const KeyDownEvent(
          physicalKey: PhysicalKeyboardKey.enter,
          logicalKey: LogicalKeyboardKey.enter,
          timeStamp: Duration.zero,
        ),
      );

      expect(result, ExecutionInstruction.haltExecution);
      expect(document.nodeCount, 3);

      // 1. Original node remains the toggle, retaining toggle metadata and startText
      final originalNode =
          document.getNodeById('toggle-header-node') as ParagraphNode;
      expect(originalNode.text.toPlainText(), 'Alpha ');
      expect(
        originalNode.metadata['blockType'],
        const NamedAttribution('toggle'),
      );
      expect(originalNode.metadata['listType'], 'toggle');
      expect(originalNode.metadata['isExpanded'], true);
      expect(originalNode.metadata['blockId'], 'toggle-header-block');

      // 2. Child remains in toggle subtree at index 1
      expect(document.getNodeAt(1)!.id, 'toggle-child-node');

      // 3. New node is inserted after last descendant of toggle (outside toggle subtree)
      final newNode = document.getNodeAt(2) as ParagraphNode;
      expect(newNode.text.toPlainText(), 'Beta');
      // Must NOT be a toggle
      expect(
        newNode.metadata['blockType'],
        isNot(const NamedAttribution('toggle')),
      );
      expect(newNode.metadata['listType'], isNot('toggle'));
      expect(newNode.metadata['isExpanded'], isNull);
      // Same depth and parentBlockId as toggle (top-level sibling)
      expect(newNode.metadata['depth'], 0);
      expect(newNode.metadata['parentBlockId'], isNull);

      // Caret placed at offset 0 of new node
      expect(composer.selection?.extent.nodeId, newNode.id);
      expect(
        (composer.selection?.extent.nodePosition as TextNodePosition).offset,
        0,
      );
    });

    test('Enter at the end of a toggle heading creates child node under toggle',
        () {
      final toggleNode = ParagraphNode(
        id: 'toggle-1',
        text: AttributedText('Toggle Header'),
        metadata: const {
          'blockId': 'toggle-1',
          'blockType': NamedAttribution('toggle'),
          'isExpanded': true,
          'depth': 0,
        },
      );
      final existingChild = ParagraphNode(
        id: 'child-1',
        text: AttributedText('Existing child content'),
        metadata: const {
          'parentBlockId': 'toggle-1',
          'depth': 1,
        },
      );

      final document = MutableDocument(nodes: [toggleNode, existingChild]);
      final composer = MutableDocumentComposer(
        initialSelection: const DocumentSelection.collapsed(
          position: DocumentPosition(
            nodeId: 'toggle-1',
            nodePosition: TextNodePosition(offset: 13),
          ),
        ),
      );

      final editor = Editor(
        editables: {
          Editor.documentKey: document,
          Editor.composerKey: composer,
        },
        requestHandlers: [
          ...defaultRequestHandlers.whereType<EditRequestHandler>(),
        ],
      );

      final editContext = FakeSuperEditorContext(
        editor: editor,
        document: document,
        composer: composer,
      );

      final result = splitToggleWhenEnterPressed(
        editContext: editContext,
        keyEvent: const KeyDownEvent(
          physicalKey: PhysicalKeyboardKey.enter,
          logicalKey: LogicalKeyboardKey.enter,
          timeStamp: Duration.zero,
        ),
      );

      expect(result, ExecutionInstruction.haltExecution);
      expect(document.nodeCount, 3);
      final newChild = document.getNodeAt(2)!;
      expect(newChild.metadata['depth'], 1);
      expect(newChild.metadata['parentBlockId'], 'toggle-1');
      expect(composer.selection?.extent.nodeId, newChild.id);
      expect(
        (composer.selection?.extent.nodePosition as TextNodePosition).offset,
        0,
      );
    });

    test(
        'Double-click / exitToggle inside nested item moves caret outside the toggle',
        () {
      final toggleNode = ParagraphNode(
        id: 'toggle-1',
        text: AttributedText('Toggle Header'),
        metadata: const {
          'blockType': NamedAttribution('toggle'),
          'isExpanded': true,
          'depth': 0,
        },
      );
      final child1 = ParagraphNode(
        id: 'child-1',
        text: AttributedText('Child 1'),
        metadata: const {'parentBlockId': 'toggle-1', 'depth': 1},
      );
      final child2 = ParagraphNode(
        id: 'child-2',
        text: AttributedText('Child 2'),
        metadata: const {'parentBlockId': 'toggle-1', 'depth': 1},
      );
      final outsideNode = ParagraphNode(
        id: 'outside-1',
        text: AttributedText('Outside paragraph'),
        metadata: const {'depth': 0},
      );

      final document =
          MutableDocument(nodes: [toggleNode, child1, child2, outsideNode]);
      final composer = MutableDocumentComposer(
        initialSelection: const DocumentSelection.collapsed(
          position: DocumentPosition(
            nodeId: 'child-1',
            nodePosition: TextNodePosition(offset: 2),
          ),
        ),
      );

      final editor = Editor(
        editables: {
          Editor.documentKey: document,
          Editor.composerKey: composer,
        },
        requestHandlers: [
          ...defaultRequestHandlers.whereType<EditRequestHandler>(),
        ],
      );

      expect(isNodeInsideToggle(child1, document), isTrue);
      expect(isNodeInsideToggle(child2, document), isTrue);
      expect(isNodeInsideToggle(outsideNode, document), isFalse);

      exitToggle(
        editor: editor,
        document: document,
        nodeId: 'child-1',
      );

      expect(composer.selection?.extent.nodeId, 'outside-1');
      expect(
        (composer.selection?.extent.nodePosition as TextNodePosition).offset,
        0,
      );
    });

    test(
        'exitToggle at end of document inserts new paragraph outside toggle and places caret',
        () {
      final toggleNode = ParagraphNode(
        id: 'toggle-end',
        text: AttributedText('Toggle Header'),
        metadata: const {
          'blockType': NamedAttribution('toggle'),
          'isExpanded': true,
          'depth': 0,
        },
      );
      final child = ParagraphNode(
        id: 'child-end',
        text: AttributedText('Last Child'),
        metadata: const {'parentBlockId': 'toggle-end', 'depth': 1},
      );

      final document = MutableDocument(nodes: [toggleNode, child]);
      final composer = MutableDocumentComposer(
        initialSelection: const DocumentSelection.collapsed(
          position: DocumentPosition(
            nodeId: 'child-end',
            nodePosition: TextNodePosition(offset: 0),
          ),
        ),
      );

      final editor = Editor(
        editables: {
          Editor.documentKey: document,
          Editor.composerKey: composer,
        },
        requestHandlers: [
          ...defaultRequestHandlers.whereType<EditRequestHandler>(),
        ],
      );

      exitToggle(
        editor: editor,
        document: document,
        nodeId: 'child-end',
      );

      expect(document.nodeCount, 3);
      final newOutsideNode = document.getNodeAt(2)!;
      expect(newOutsideNode.metadata['depth'], 0);
      expect(newOutsideNode.metadata['parentBlockId'], isNull);
      expect(composer.selection?.extent.nodeId, newOutsideNode.id);
    });
  });

  group('Numbered Lists Hierarchy & Ordinal Calculation', () {
    test(
        'computeKetionListItemOrdinalValue maintains numbering across nested child blocks',
        () {
      // 1. Item 1
      //    1. Child 1
      //    2. Child 2
      // 2. Item 2
      final item1 = ListItemNode.ordered(
        id: 'item-1',
        text: AttributedText('Item 1'),
        indent: 0,
        metadata: const {'depth': 0},
      );
      final child1 = ListItemNode.ordered(
        id: 'child-1',
        text: AttributedText('Child 1'),
        indent: 1,
        metadata: const {'depth': 1, 'parentBlockId': 'item-1'},
      );
      final child2 = ListItemNode.ordered(
        id: 'child-2',
        text: AttributedText('Child 2'),
        indent: 1,
        metadata: const {'depth': 1, 'parentBlockId': 'item-1'},
      );
      final item2 = ListItemNode.ordered(
        id: 'item-2',
        text: AttributedText('Item 2'),
        indent: 0,
        metadata: const {'depth': 0},
      );

      final document = MutableDocument(nodes: [item1, child1, child2, item2]);

      expect(computeKetionListItemOrdinalValue(item1, document), 1);
      expect(computeKetionListItemOrdinalValue(child1, document), 1);
      expect(computeKetionListItemOrdinalValue(child2, document), 2);
      expect(computeKetionListItemOrdinalValue(item2, document), 2);
    });

    test(
        'computeKetionListItemOrdinalValue resets when separated by non-ordered sibling',
        () {
      final item1 = ListItemNode.ordered(
        id: 'item-1',
        text: AttributedText('Item 1'),
        indent: 0,
        metadata: const {'depth': 0},
      );
      final para = ParagraphNode(
        id: 'para-1',
        text: AttributedText('Break paragraph'),
        metadata: const {'depth': 0},
      );
      final item2 = ListItemNode.ordered(
        id: 'item-2',
        text: AttributedText('Item 2 after paragraph'),
        indent: 0,
        metadata: const {'depth': 0},
      );

      final document = MutableDocument(nodes: [item1, para, item2]);

      expect(computeKetionListItemOrdinalValue(item1, document), 1);
      expect(computeKetionListItemOrdinalValue(item2, document), 1);
    });

    test(
        'StructuralMutationBuilder buildIndentMutation and buildUnindentMutation update parent-child relationships',
        () {
      final snapshot = EditorPersistenceSnapshot('page-1', {
        'item-1': BlockSnapshot(
          blockId: 'item-1',
          pageId: 'page-1',
          type: 'list',
          parentBlockId: null,
          position: 10.0,
          version: 1,
          createdAt: DateTime.now(),
          deleted: false,
        ),
        'item-2': BlockSnapshot(
          blockId: 'item-2',
          pageId: 'page-1',
          type: 'list',
          parentBlockId: null,
          position: 20.0,
          version: 1,
          createdAt: DateTime.now(),
          deleted: false,
        ),
      });

      // Indent item-2 -> becomes child of item-1
      final indentMutation = StructuralMutationBuilder.buildIndentMutation(
        pageId: 'page-1',
        blockId: 'item-2',
        snapshot: snapshot,
      );

      expect(indentMutation, isNotNull);
      expect(indentMutation!.parentBlockId, 'item-1');

      // Now simulate snapshot with item-2 as child of item-1
      snapshot.applyMutation(indentMutation);

      // Unindent item-2 -> returns to parent's sibling level (null)
      final unindentMutation = StructuralMutationBuilder.buildUnindentMutation(
        pageId: 'page-1',
        blockId: 'item-2',
        snapshot: snapshot,
      );

      expect(unindentMutation, isNotNull);
      expect(unindentMutation!.parentBlockId, isNull);
      expect(unindentMutation.position > 10.0, isTrue);
    });

    test(
        'StructuralMutationBuilder buildInsertMutation correctly assigns toggle as parent',
        () {
      final snapshot = EditorPersistenceSnapshot('page-1', {
        'toggle-1': BlockSnapshot(
          blockId: 'toggle-1',
          pageId: 'page-1',
          type: 'list',
          parentBlockId: null,
          position: 10.0,
          version: 1,
          createdAt: DateTime.now(),
          deleted: false,
        ),
      });

      final insertInsideToggle = StructuralMutationBuilder.buildInsertMutation(
        pageId: 'page-1',
        blockId: 'child-1',
        data: 'item',
        type: 'list',
        previousBlockId: 'toggle-1',
        nextBlockId: null,
        snapshot: snapshot,
        previousBlockIsToggle: true,
      );

      expect(insertInsideToggle, isNotNull);
      expect(insertInsideToggle!.parentBlockId, 'toggle-1');

      snapshot.applyMutation(insertInsideToggle);

      final insertSiblingInsideToggle =
          StructuralMutationBuilder.buildInsertMutation(
        pageId: 'page-1',
        blockId: 'child-2',
        data: 'second',
        type: 'text',
        previousBlockId: 'child-1',
        nextBlockId: null,
        snapshot: snapshot,
        previousBlockIsToggle: false,
      );

      expect(insertSiblingInsideToggle, isNotNull);
      expect(insertSiblingInsideToggle!.parentBlockId, 'toggle-1');

      final normalSnapshot = EditorPersistenceSnapshot('page-1', {
        'root-1': BlockSnapshot(
          blockId: 'root-1',
          pageId: 'page-1',
          type: 'paragraph',
          parentBlockId: null,
          position: 10.0,
          version: 1,
          createdAt: DateTime.now(),
          deleted: false,
        ),
      });

      final insertAfterRoot = StructuralMutationBuilder.buildInsertMutation(
        pageId: 'page-1',
        blockId: 'root-2',
        data: 'root2',
        type: 'paragraph',
        previousBlockId: 'root-1',
        nextBlockId: null,
        snapshot: normalSnapshot,
        previousBlockIsToggle: false,
      );

      expect(insertAfterRoot, isNotNull);
      expect(insertAfterRoot!.parentBlockId, isNull);
    });

    test('Nested list ordinals restart within each parent group', () {
      // 1. Parent 1
      //    1. Child 1.1
      //    2. Child 1.2
      // 2. Parent 2
      //    1. Child 2.1 (restarts!)
      //    2. Child 2.2
      final p1 = ListItemNode.ordered(
        id: 'p1',
        text: AttributedText('Parent 1'),
        indent: 0,
        metadata: const {'depth': 0},
      );
      final c11 = ListItemNode.ordered(
        id: 'c11',
        text: AttributedText('Child 1.1'),
        indent: 1,
        metadata: const {'depth': 1, 'parentBlockId': 'p1'},
      );
      final c12 = ListItemNode.ordered(
        id: 'c12',
        text: AttributedText('Child 1.2'),
        indent: 1,
        metadata: const {'depth': 1, 'parentBlockId': 'p1'},
      );
      final p2 = ListItemNode.ordered(
        id: 'p2',
        text: AttributedText('Parent 2'),
        indent: 0,
        metadata: const {'depth': 0},
      );
      final c21 = ListItemNode.ordered(
        id: 'c21',
        text: AttributedText('Child 2.1'),
        indent: 1,
        metadata: const {'depth': 1, 'parentBlockId': 'p2'},
      );
      final c22 = ListItemNode.ordered(
        id: 'c22',
        text: AttributedText('Child 2.2'),
        indent: 1,
        metadata: const {'depth': 1, 'parentBlockId': 'p2'},
      );

      final document = MutableDocument(nodes: [p1, c11, c12, p2, c21, c22]);

      expect(computeKetionListItemOrdinalValue(p1, document), 1);
      expect(computeKetionListItemOrdinalValue(c11, document), 1);
      expect(computeKetionListItemOrdinalValue(c12, document), 2);
      expect(computeKetionListItemOrdinalValue(p2, document), 2);
      expect(computeKetionListItemOrdinalValue(c21, document), 1); // restarted!
      expect(computeKetionListItemOrdinalValue(c22, document), 2);
    });

    test('Unindenting multiple consecutive children preserves sibling order',
        () {
      // Parent at 10.0, Child 1 under Parent, Child 2 under Parent, OtherBlock at 40.0
      final snapshot = EditorPersistenceSnapshot('page-1', {
        'parent': BlockSnapshot(
          blockId: 'parent',
          pageId: 'page-1',
          type: 'paragraph',
          parentBlockId: null,
          position: 10.0,
          version: 1,
          createdAt: DateTime.now(),
          deleted: false,
        ),
        'c1': BlockSnapshot(
          blockId: 'c1',
          pageId: 'page-1',
          type: 'list',
          parentBlockId: 'parent',
          position: 10.0,
          version: 1,
          createdAt: DateTime.now(),
          deleted: false,
        ),
        'c2': BlockSnapshot(
          blockId: 'c2',
          pageId: 'page-1',
          type: 'list',
          parentBlockId: 'parent',
          position: 20.0,
          version: 1,
          createdAt: DateTime.now(),
          deleted: false,
        ),
        'other': BlockSnapshot(
          blockId: 'other',
          pageId: 'page-1',
          type: 'paragraph',
          parentBlockId: null,
          position: 40.0,
          version: 1,
          createdAt: DateTime.now(),
          deleted: false,
        ),
      });

      final documentBlockOrder = ['parent', 'c1', 'c2', 'other'];

      // Unindent c1
      final unindentC1 = StructuralMutationBuilder.buildUnindentMutation(
        pageId: 'page-1',
        blockId: 'c1',
        snapshot: snapshot,
        documentBlockOrder: documentBlockOrder,
      );
      expect(unindentC1, isNotNull);
      expect(unindentC1!.parentBlockId, isNull);
      snapshot.applyMutation(unindentC1);

      // Unindent c2
      final unindentC2 = StructuralMutationBuilder.buildUnindentMutation(
        pageId: 'page-1',
        blockId: 'c2',
        snapshot: snapshot,
        documentBlockOrder: documentBlockOrder,
      );
      expect(unindentC2, isNotNull);
      expect(unindentC2!.parentBlockId, isNull);

      // Sibling ordering must be preserved: parent < c1 < c2 < other
      expect(unindentC1.position > 10.0, isTrue);
      expect(
        unindentC2.position > unindentC1.position,
        isTrue,
        reason: 'c2 must be placed after c1 in document order',
      );
      expect(unindentC2.position < 40.0, isTrue);
    });

    test(
        'getNodeDepth correctly reads indent from TaskNode, ListItemNode, and metadata',
        () {
      final taskNode = TaskNode(
        id: 't1',
        text: AttributedText('Task item'),
        isComplete: false,
        indent: 2,
      );
      final listNode = ListItemNode.unordered(
        id: 'l1',
        text: AttributedText('List item'),
        indent: 3,
      );
      final pNode = ParagraphNode(
        id: 'p1',
        text: AttributedText('Paragraph'),
        metadata: const {'depth': 1},
      );

      expect(getNodeDepth(taskNode), 2);
      expect(getNodeDepth(listNode), 3);
      expect(getNodeDepth(pNode), 1);
    });

    test('Backspace on nested bullet at offset 0 outdents bullet', () {
      final nestedBullet = ListItemNode.unordered(
        id: 'b-nested',
        text: AttributedText('Nested item'),
        indent: 1,
      );
      final document = MutableDocument(nodes: [nestedBullet]);
      final composer = MutableDocumentComposer(
        initialSelection: const DocumentSelection.collapsed(
          position: DocumentPosition(
            nodeId: 'b-nested',
            nodePosition: TextNodePosition(offset: 0),
          ),
        ),
      );
      final executedRequests = <EditRequest>[];
      final editor = Editor(
        editables: {
          Editor.documentKey: document,
          Editor.composerKey: composer,
        },
        requestHandlers: [
          (ed, req) {
            executedRequests.add(req);
            return null;
          },
          ...defaultRequestHandlers.whereType<EditRequestHandler>(),
        ],
      );
      final editContext = FakeSuperEditorContext(
        editor: editor,
        document: document,
        composer: composer,
      );

      final result = unindentParagraphWhenBackspacePressed(
        editContext: editContext,
        keyEvent: const KeyDownEvent(
          physicalKey: PhysicalKeyboardKey.backspace,
          logicalKey: LogicalKeyboardKey.backspace,
          timeStamp: Duration.zero,
        ),
      );

      expect(result, ExecutionInstruction.haltExecution);
      expect(executedRequests.any((r) => r is UnIndentListItemRequest), isTrue);
    });

    test(
        'Backspace on first-level empty bullet at offset 0 converts to paragraph',
        () {
      final emptyBullet = ListItemNode.unordered(
        id: 'b-empty',
        text: AttributedText(),
        indent: 0,
      );
      final document = MutableDocument(nodes: [emptyBullet]);
      final composer = MutableDocumentComposer(
        initialSelection: const DocumentSelection.collapsed(
          position: DocumentPosition(
            nodeId: 'b-empty',
            nodePosition: TextNodePosition(offset: 0),
          ),
        ),
      );
      final executedRequests = <EditRequest>[];
      final editor = Editor(
        editables: {
          Editor.documentKey: document,
          Editor.composerKey: composer,
        },
        requestHandlers: [
          (ed, req) {
            executedRequests.add(req);
            return null;
          },
          ...defaultRequestHandlers.whereType<EditRequestHandler>(),
        ],
      );
      final editContext = FakeSuperEditorContext(
        editor: editor,
        document: document,
        composer: composer,
      );

      final result = unindentParagraphWhenBackspacePressed(
        editContext: editContext,
        keyEvent: const KeyDownEvent(
          physicalKey: PhysicalKeyboardKey.backspace,
          logicalKey: LogicalKeyboardKey.backspace,
          timeStamp: Duration.zero,
        ),
      );

      expect(result, ExecutionInstruction.haltExecution);
      expect(
        executedRequests.any((r) => r is ConvertListItemToParagraphRequest),
        isTrue,
      );
    });

    test(
        'Backspace on non-empty bullet at offset > 0 continues execution for normal deletion',
        () {
      final bullet = ListItemNode.unordered(
        id: 'b-text',
        text: AttributedText('Hello'),
        indent: 0,
      );
      final document = MutableDocument(nodes: [bullet]);
      final composer = MutableDocumentComposer(
        initialSelection: const DocumentSelection.collapsed(
          position: DocumentPosition(
            nodeId: 'b-text',
            nodePosition: TextNodePosition(offset: 3),
          ),
        ),
      );
      final editor = Editor(
        editables: {
          Editor.documentKey: document,
          Editor.composerKey: composer,
        },
      );
      final editContext = FakeSuperEditorContext(
        editor: editor,
        document: document,
        composer: composer,
      );

      final result = unindentParagraphWhenBackspacePressed(
        editContext: editContext,
        keyEvent: const KeyDownEvent(
          physicalKey: PhysicalKeyboardKey.backspace,
          logicalKey: LogicalKeyboardKey.backspace,
          timeStamp: Duration.zero,
        ),
      );

      expect(result, ExecutionInstruction.continueExecution);
    });
  });

  group('Collapsed Toggle Enter and Persistence Placement', () {
    test('Enter at end of collapsed toggle heading inserts new regular paragraph after toggle subtree', () {
      final toggle = ParagraphNode(
        id: 'toggle-header',
        text: AttributedText('My Collapsed Toggle'),
        metadata: const {
          'blockId': 'block-toggle',
          'blockType': 'toggle',
          'depth': 0,
          'isExpanded': false,
        },
      );
      final child1 = ParagraphNode(
        id: 'toggle-child-1',
        text: AttributedText('Child 1'),
        metadata: const {
          'blockId': 'block-child-1',
          'parentBlockId': 'block-toggle',
          'depth': 1,
        },
      );
      final child2 = ParagraphNode(
        id: 'toggle-child-2',
        text: AttributedText('Child 2'),
        metadata: const {
          'blockId': 'block-child-2',
          'parentBlockId': 'block-toggle',
          'depth': 1,
        },
      );
      final document = MutableDocument(nodes: [toggle, child1, child2]);
      final composer = MutableDocumentComposer(
        initialSelection: DocumentSelection.collapsed(
          position: DocumentPosition(
            nodeId: 'toggle-header',
            nodePosition: TextNodePosition(offset: toggle.text.length),
          ),
        ),
      );
      final editor = Editor(
        editables: {
          Editor.documentKey: document,
          Editor.composerKey: composer,
        },
        requestHandlers: [
          ...defaultRequestHandlers.whereType<EditRequestHandler>(),
        ],
      );
      final registry = EditorIdentityRegistry();
      registry.registerMapping(nodeId: 'toggle-header', blockId: 'block-toggle');
      registry.registerMapping(nodeId: 'toggle-child-1', blockId: 'block-child-1');
      registry.registerMapping(nodeId: 'toggle-child-2', blockId: 'block-child-2');

      final editContext = FakeSuperEditorContext(
        editor: editor,
        document: document,
        composer: composer,
      );

      final result = splitToggleWhenEnterPressed(
        editContext: editContext,
        keyEvent: const KeyDownEvent(
          physicalKey: PhysicalKeyboardKey.enter,
          logicalKey: LogicalKeyboardKey.enter,
          timeStamp: Duration.zero,
        ),
        registry: registry,
      );

      expect(result, ExecutionInstruction.haltExecution);
      expect(document.nodeCount, equals(4));

      final newNode = document.getNodeAt(3) as ParagraphNode;
      expect(newNode.text.toPlainText(), isEmpty);
      expect(newNode.metadata['depth'], equals(0));
      expect(newNode.metadata.containsKey('parentBlockId'), isFalse);
      expect(newNode.metadata['forceRootLevel'], isTrue);
      expect(composer.selection?.extent.nodeId, equals(newNode.id));
      expect((composer.selection?.extent.nodePosition as TextNodePosition).offset, equals(0));
    });

    test('Enter at end of expanded toggle heading continues to insert child under toggle', () {
      final toggle = ParagraphNode(
        id: 'toggle-header-exp',
        text: AttributedText('Expanded Toggle'),
        metadata: const {
          'blockId': 'block-toggle-exp',
          'blockType': 'toggle',
          'depth': 0,
          'isExpanded': true,
        },
      );
      final document = MutableDocument(nodes: [toggle]);
      final composer = MutableDocumentComposer(
        initialSelection: DocumentSelection.collapsed(
          position: DocumentPosition(
            nodeId: 'toggle-header-exp',
            nodePosition: TextNodePosition(offset: toggle.text.length),
          ),
        ),
      );
      final editor = Editor(
        editables: {
          Editor.documentKey: document,
          Editor.composerKey: composer,
        },
        requestHandlers: [
          ...defaultRequestHandlers.whereType<EditRequestHandler>(),
        ],
      );
      final registry = EditorIdentityRegistry();
      registry.registerMapping(nodeId: 'toggle-header-exp', blockId: 'block-toggle-exp');

      final editContext = FakeSuperEditorContext(
        editor: editor,
        document: document,
        composer: composer,
      );

      final result = splitToggleWhenEnterPressed(
        editContext: editContext,
        keyEvent: const KeyDownEvent(
          physicalKey: PhysicalKeyboardKey.enter,
          logicalKey: LogicalKeyboardKey.enter,
          timeStamp: Duration.zero,
        ),
        registry: registry,
      );

      expect(result, ExecutionInstruction.haltExecution);
      expect(document.nodeCount, equals(2));

      final child = document.getNodeAt(1) as ParagraphNode;
      expect(child.metadata['depth'], equals(1));
      expect(child.metadata['parentBlockId'], equals('block-toggle-exp'));
    });

    test('StructuralMutationBuilder.buildInsertMutation with forceRootLevel assigns parentBlockId null and resolves position after toggle', () {
      final snapshot = EditorPersistenceSnapshot('page-1', {
        'block-toggle': BlockSnapshot(
          pageId: 'page-1',
          blockId: 'block-toggle',
          version: 1,
          type: 'toggle',
          parentBlockId: null,
          position: 1000.0,
          createdAt: DateTime.now().toUtc(),
          deleted: false,
        ),
        'block-child-1': BlockSnapshot(
          pageId: 'page-1',
          blockId: 'block-child-1',
          version: 1,
          type: 'paragraph',
          parentBlockId: 'block-toggle',
          position: 1000.0,
          createdAt: DateTime.now().toUtc(),
          deleted: false,
        ),
        'block-next-root': BlockSnapshot(
          pageId: 'page-1',
          blockId: 'block-next-root',
          version: 1,
          type: 'paragraph',
          parentBlockId: null,
          position: 2000.0,
          createdAt: DateTime.now().toUtc(),
          deleted: false,
        ),
      });

      final mutation = StructuralMutationBuilder.buildInsertMutation(
        pageId: 'page-1',
        blockId: 'block-new-p',
        data: '{"text":""}',
        type: 'paragraph',
        previousBlockId: 'block-toggle',
        nextBlockId: 'block-next-root',
        snapshot: snapshot,
        forceRootLevel: true,
      );

      expect(mutation, isNotNull);
      expect(mutation!.parentBlockId, isNull);
      expect(mutation.position, greaterThan(1000.0));
      expect(mutation.position, lessThan(2000.0));
    });

    test('StructuralMutationBuilder.buildInsertMutation for nested toggle exit inherits outer toggle parent', () {
      final snapshot = EditorPersistenceSnapshot('page-1', {
        'block-outer': BlockSnapshot(
          pageId: 'page-1',
          blockId: 'block-outer',
          version: 1,
          type: 'toggle',
          parentBlockId: null,
          position: 1000.0,
          createdAt: DateTime.now().toUtc(),
          deleted: false,
        ),
        'block-inner': BlockSnapshot(
          pageId: 'page-1',
          blockId: 'block-inner',
          version: 1,
          type: 'toggle',
          parentBlockId: 'block-outer',
          position: 1000.0,
          createdAt: DateTime.now().toUtc(),
          deleted: false,
        ),
        'block-inner-child': BlockSnapshot(
          pageId: 'page-1',
          blockId: 'block-inner-child',
          version: 1,
          type: 'paragraph',
          parentBlockId: 'block-inner',
          position: 1000.0,
          createdAt: DateTime.now().toUtc(),
          deleted: false,
        ),
      });

      final mutation = StructuralMutationBuilder.buildInsertMutation(
        pageId: 'page-1',
        blockId: 'block-new-p',
        data: '{"text":""}',
        type: 'paragraph',
        previousBlockId: 'block-inner',
        nextBlockId: null,
        providedParentBlockId: 'block-outer',
        snapshot: snapshot,
      );

      expect(mutation, isNotNull);
      expect(mutation!.parentBlockId, equals('block-outer'));
      expect(mutation.position, greaterThan(1000.0));
    });
  });
}

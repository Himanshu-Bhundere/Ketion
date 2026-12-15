import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:super_editor/super_editor.dart';
import 'package:ketion/features/blocks/domain/entities/block.dart';
import 'package:ketion/features/editor/domain/models/media_nodes.dart';
import 'package:ketion/features/editor/domain/services/block_data_serializer.dart';
import 'package:ketion/features/editor/presentation/widgets/ketion_edit_request_handler.dart';
import 'package:ketion/features/editor/presentation/widgets/super_editor_adapter.dart';
import 'package:ketion/features/editor/services/editor_persistence_coordinator.dart';
import 'package:ketion/features/editor/services/editor_persistence_mutations.dart';
import 'package:ketion/features/editor/services/editor_persistence_snapshot.dart';

class _RecordingGateway implements EditorPersistenceGateway {
  final List<EditorPersistenceMutation> mutations = [];

  @override
  Future<void> executeMutation(EditorPersistenceMutation mutation) async {
    mutations.add(mutation);
  }
}

class _EditorHarness {
  final MutableDocument document;
  final MutableDocumentComposer composer;
  final Editor editor;
  final _RecordingGateway gateway;
  final EditorPersistenceCoordinator coordinator;
  final List<String> blockedNodeIds;

  _EditorHarness._({
    required this.document,
    required this.composer,
    required this.editor,
    required this.gateway,
    required this.coordinator,
    required this.blockedNodeIds,
  });

  factory _EditorHarness.fromBlocks(
    List<Block> blocks, {
    bool Function()? isSyncBlocked,
  }) {
    final gateway = _RecordingGateway();
    final coordinator = EditorPersistenceCoordinator(gateway: gateway);
    final initialMap = <String, BlockSnapshot>{
      for (final b in blocks)
        b.id: BlockSnapshot(
          blockId: b.id,
          pageId: b.pageId,
          version: b.version,
          parentBlockId: b.parentBlockId,
          position: b.position,
          type: b.type,
          createdAt: b.createdAt,
          deleted: false,
        ),
    };
    final snapshot = EditorPersistenceSnapshot('page-1', initialMap);
    final adapter = KetionSuperEditorAdapter(
      pageId: 'page-1',
      coordinator: coordinator,
      snapshot: snapshot,
    );
    final document = adapter.createDocument(blocks);
    final composer = MutableDocumentComposer();
    final blockedNodeIds = <String>[];

    final ketionHandler = createKetionRequestHandler(
      registry: adapter.registry,
      pageId: 'page-1',
      document: document,
      composer: composer,
      coordinator: coordinator,
      snapshot: snapshot,
      adapter: adapter,
      isSyncBlocked: isSyncBlocked,
      onMediaDeleteBlockedBySync: (nodeId, {caretAnchorNodeId}) {
        blockedNodeIds.add(nodeId);
      },
    );

    final editor = Editor(
      editables: {
        Editor.documentKey: document,
        Editor.composerKey: composer,
      },
      requestHandlers: <EditRequestHandler>[
        executeCommandRequestHandler,
        ketionHandler,
        ...defaultRequestHandlers.cast<EditRequestHandler>(),
      ],
    );
    adapter.bind(document, editor);

    return _EditorHarness._(
      document: document,
      composer: composer,
      editor: editor,
      gateway: gateway,
      coordinator: coordinator,
      blockedNodeIds: blockedNodeIds,
    );
  }
}

Block _textBlock(String id, double position, String text) {
  final now = DateTime.now();
  return Block(
    id: id,
    pageId: 'page-1',
    type: 'text',
    position: position,
    data: BlockDataSerializer.encodeDocumentNode(
      ParagraphNode(id: id, text: AttributedText(text)),
    ),
    createdAt: now,
    updatedAt: now,
  );
}

Block _block(String id, String type, double position, Map<String, dynamic> data) {
  final now = DateTime.now();
  return Block(
    id: id,
    pageId: 'page-1',
    type: type,
    position: position,
    data: jsonEncode(data),
    createdAt: now,
    updatedAt: now,
  );
}

void main() {
  group('Media block Backspace deletion', () {
    test(
      'deletes image, video, audio, pdf, and file blocks from offset 0 of the line below',
      () async {
        final mediaCases = <({String id, String type, Map<String, dynamic> data})>[
          (
            id: 'img-1',
            type: 'image',
            data: {'attachmentId': 'att-img', 'url': 'att-img'},
          ),
          (
            id: 'vid-1',
            type: 'video',
            data: {'attachmentId': 'att-vid'},
          ),
          (
            id: 'aud-1',
            type: 'audio',
            data: {'attachmentId': 'att-aud'},
          ),
          (
            id: 'pdf-1',
            type: 'pdf',
            data: {'attachmentId': 'att-pdf'},
          ),
          (
            id: 'file-1',
            type: 'file',
            data: {'attachmentId': 'att-file'},
          ),
        ];

        for (final media in mediaCases) {
          final harness = _EditorHarness.fromBlocks([
            _textBlock('top', 1000, 'Above'),
            _block(media.id, media.type, 2000, media.data),
            _textBlock('bottom', 3000, 'Below'),
          ]);

          final bottomNode = harness.document.getNodeAt(2)! as TextNode;
          final mediaNode = harness.document.getNodeAt(1)!;
          expect(isMediaBlockNode(mediaNode), isTrue);

          harness.composer.setSelectionWithReason(
            DocumentSelection.collapsed(
              position: DocumentPosition(
                nodeId: bottomNode.id,
                nodePosition: const TextNodePosition(offset: 0),
              ),
            ),
          );

          harness.editor.execute([
            DeleteUpstreamAtBeginningOfNodeRequest(bottomNode),
          ]);
          await harness.coordinator.flush();

          expect(
            harness.document.getNodeById(mediaNode.id),
            isNull,
            reason: '${media.type} should be deleted by Backspace from below',
          );
          expect(harness.document.nodeCount, equals(2));
          expect(
            (harness.document.getNodeById(bottomNode.id)! as TextNode)
                .text
                .toPlainText(),
            equals('Below'),
          );
          expect(
            harness.composer.selection?.extent.nodeId,
            equals(bottomNode.id),
          );
          expect(
            (harness.composer.selection?.extent.nodePosition
                    as TextNodePosition)
                .offset,
            equals(0),
          );
          expect(
            harness.gateway.mutations.whereType<DeleteBlockMutation>().length,
            equals(1),
          );
        }
      },
    );

    test(
      'deletes selected video block via DeleteUpstreamRequest and moves caret to previous node',
      () async {
        final harness = _EditorHarness.fromBlocks([
          _textBlock('top', 1000, 'Hello'),
          _block('vid-1', 'video', 2000, {'attachmentId': 'att-vid'}),
        ]);

        final topNode = harness.document.getNodeAt(0)! as TextNode;
        final videoNode = harness.document.getNodeAt(1)! as KetionVideoNode;

        harness.composer.setSelectionWithReason(
          DocumentSelection.collapsed(
            position: DocumentPosition(
              nodeId: videoNode.id,
              nodePosition: const UpstreamDownstreamNodePosition.downstream(),
            ),
          ),
        );

        harness.editor.execute([const DeleteUpstreamRequest()]);
        await harness.coordinator.flush();

        expect(harness.document.getNodeById(videoNode.id), isNull);
        expect(harness.document.nodeCount, equals(1));
        expect(harness.composer.selection?.extent.nodeId, equals(topNode.id));
        expect(
          (harness.composer.selection?.extent.nodePosition as TextNodePosition)
              .offset,
          equals(5),
        );
        expect(
          harness.gateway.mutations.whereType<DeleteBlockMutation>().length,
          equals(1),
        );
      },
    );

    test(
      'replaces sole media block with an empty paragraph and persists both mutations',
      () async {
        final harness = _EditorHarness.fromBlocks([
          _block('file-1', 'file', 1000, {'attachmentId': 'att-file'}),
        ]);

        final fileNode = harness.document.getNodeAt(0)! as KetionFileNode;
        harness.composer.setSelectionWithReason(
          DocumentSelection.collapsed(
            position: DocumentPosition(
              nodeId: fileNode.id,
              nodePosition: const UpstreamDownstreamNodePosition.downstream(),
            ),
          ),
        );

        harness.editor.execute([
          ReplaceNodeWithEmptyParagraphWithCaretRequest(nodeId: fileNode.id),
        ]);
        await harness.coordinator.flush();

        expect(harness.document.getNodeById(fileNode.id), isNull);
        expect(harness.document.nodeCount, equals(1));
        expect(harness.document.getNodeAt(0), isA<ParagraphNode>());
        expect(
          harness.gateway.mutations.whereType<InsertBlockMutation>().length,
          equals(1),
        );
        expect(
          harness.gateway.mutations.whereType<DeleteBlockMutation>().length,
          equals(1),
        );
      },
    );

    test(
      'blocks media Backspace deletion and triggers callback while sync is active',
      () async {
        final harness = _EditorHarness.fromBlocks(
          [
            _block('img-1', 'image', 1000, {
              'attachmentId': 'att-img',
              'url': 'att-img',
            }),
            _textBlock('bottom', 2000, ''),
          ],
          isSyncBlocked: () => true,
        );

        final imgNode = harness.document.getNodeAt(0)!;
        final bottomNode = harness.document.getNodeAt(1)! as TextNode;

        harness.composer.setSelectionWithReason(
          DocumentSelection.collapsed(
            position: DocumentPosition(
              nodeId: bottomNode.id,
              nodePosition: const TextNodePosition(offset: 0),
            ),
          ),
        );

        harness.editor.execute([const DeleteUpstreamCharacterRequest()]);
        await harness.coordinator.flush();

        expect(harness.document.getNodeById(imgNode.id), isNotNull);
        expect(harness.blockedNodeIds, equals([imgNode.id]));
        expect(harness.gateway.mutations, isEmpty);
      },
    );

    test(
      'preserves normal editing when caret is mid-line, indented, or in empty list/task',
      () {
        final doc = MutableDocument(
          nodes: [
            ImageNode(id: 'img-1', imageUrl: 'att-img'),
            ParagraphNode(
              id: 'p-1',
              text: AttributedText('Hello'),
            ),
            ParagraphNode(
              id: 'p-indented',
              text: AttributedText('Nested'),
              metadata: const {'depth': 1},
            ),
            ListItemNode(
              id: 'li-empty',
              itemType: ListItemType.unordered,
              text: AttributedText(''),
            ),
            TaskNode(
              id: 'task-empty',
              text: AttributedText(''),
              isComplete: false,
            ),
          ],
        );

        expect(
          resolveMediaBlockBackspaceTarget(
            doc,
            const DocumentSelection.collapsed(
              position: DocumentPosition(
                nodeId: 'p-1',
                nodePosition: TextNodePosition(offset: 2),
              ),
            ),
          ),
          isNull,
        );
        expect(
          resolveMediaBlockBackspaceTarget(
            doc,
            const DocumentSelection.collapsed(
              position: DocumentPosition(
                nodeId: 'p-indented',
                nodePosition: TextNodePosition(offset: 0),
              ),
            ),
          ),
          isNull,
        );
        expect(
          resolveMediaBlockBackspaceTarget(
            doc,
            const DocumentSelection.collapsed(
              position: DocumentPosition(
                nodeId: 'li-empty',
                nodePosition: TextNodePosition(offset: 0),
              ),
            ),
          ),
          isNull,
        );
        expect(
          resolveMediaBlockBackspaceTarget(
            doc,
            const DocumentSelection.collapsed(
              position: DocumentPosition(
                nodeId: 'task-empty',
                nodePosition: TextNodePosition(offset: 0),
              ),
            ),
          ),
          isNull,
        );
      },
    );
  });
}

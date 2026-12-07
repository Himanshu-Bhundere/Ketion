import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart' hide Page;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ketion/core/database/app_database.dart' hide Block, Page;
import 'package:ketion/core/utils/logger.dart';
import 'package:ketion/features/blocks/data/repositories/block_repository_impl.dart';
import 'package:ketion/features/blocks/domain/entities/block.dart';
import 'package:ketion/features/blocks/presentation/providers/block_providers.dart';
import 'package:ketion/features/editor/presentation/pages/editor_page.dart';
import 'package:ketion/features/editor/presentation/widgets/depth_wrapping_component_builder.dart';
import 'package:ketion/features/editor/presentation/widgets/slash_command_popup.dart';
import 'package:ketion/features/pages/data/repositories/page_repository_impl.dart';
import 'package:ketion/features/pages/domain/entities/page.dart';
import 'package:ketion/features/pages/presentation/providers/page_providers.dart';
import 'package:ketion/features/sync/data/repositories/sync_queue_repository_impl.dart';
import 'package:super_editor/super_editor.dart';

Future<void> _pumpUntilEditorReady(WidgetTester tester) async {
  var attempts = 0;
  while (find.byType(SuperEditor).evaluate().isEmpty && attempts < 60) {
    await tester.pump(const Duration(milliseconds: 50));
    attempts++;
  }
  expect(find.byType(SuperEditor), findsOneWidget);
  await tester.pump(const Duration(milliseconds: 100));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late PageRepositoryImpl pageRepo;
  late BlockRepositoryImpl blockRepo;

  setUp(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    db = AppDatabase.forTesting(NativeDatabase.memory());
    final syncQueueRepo = SyncQueueRepositoryImpl(db);
    pageRepo = PageRepositoryImpl(db, syncQueueRepo, appLogger);
    blockRepo = BlockRepositoryImpl(db, syncQueueRepo, appLogger);
  });

  tearDown(() async {
    await db.close();
  });

  Future<void> pumpEditor(
    WidgetTester tester, {
    required String pageId,
    required String initialText,
  }) async {
    final now = DateTime.now().toUtc();
    final page = Page(
      id: pageId,
      title: 'Test Page',
      createdAt: now,
      updatedAt: now,
    );
    await pageRepo.createPage(page);

    // pageRepo.createPage auto-creates an initial block at position 0.0.
    // Adding block-0 (child of initial block at depth 1) and block-1 allows
    // testing multi-level Tab / Shift+Tab indentation as well as text editing.
    final existingResult = await blockRepo.getBlocksForPage(pageId);
    final existingBlocks = existingResult.valueOrNull;
    final initialBlockId =
        existingBlocks != null && existingBlocks.isNotEmpty
            ? existingBlocks.first.id
            : null;

    if (initialBlockId != null) {
      await blockRepo.createBlock(
        Block(
          id: 'block-0-child',
          pageId: pageId,
          parentBlockId: initialBlockId,
          type: 'text',
          data: jsonEncode({
            'runtimeType': 'text',
            'spans': [
              {'text': 'Parent sibling'},
            ],
          }),
          position: 500.0,
          createdAt: now,
          updatedAt: now,
        ),
      );
    }

    await blockRepo.createBlock(
      Block(
        id: 'block-1',
        pageId: pageId,
        type: 'text',
        data: jsonEncode({
          'runtimeType': 'text',
          'spans': [
            {'text': initialText},
          ],
        }),
        position: 1000.0,
        createdAt: now,
        updatedAt: now,
      ),
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          pageRepositoryProvider.overrideWithValue(pageRepo),
          blockRepositoryProvider.overrideWithValue(blockRepo),
        ],
        child: MaterialApp(
          home: EditorPage(pageId: pageId),
        ),
      ),
    );
    await _pumpUntilEditorReady(tester);
  }

  Future<void> focusLastParagraph(WidgetTester tester) async {
    final superEditor = tester.widget<SuperEditor>(find.byType(SuperEditor));
    final lastNode = superEditor.editor.document.last as TextNode;
    superEditor.editor.execute([
      ChangeSelectionRequest(
        DocumentSelection.collapsed(
          position: DocumentPosition(
            nodeId: lastNode.id,
            nodePosition: TextNodePosition(offset: lastNode.text.length),
          ),
        ),
        SelectionChangeType.placeCaret,
        SelectionReason.userInteraction,
      ),
    ]);
    superEditor.focusNode?.requestFocus();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
  }

  void insertAtEndAndMoveCaret(Editor editor, String nodeId, String text) {
    final node = editor.document.getNodeById(nodeId)! as TextNode;
    final startOffset = node.text.length;
    editor.execute([
      InsertTextRequest(
        documentPosition: DocumentPosition(
          nodeId: nodeId,
          nodePosition: TextNodePosition(offset: startOffset),
        ),
        textToInsert: text,
        attributions: const {},
      ),
      ChangeSelectionRequest(
        DocumentSelection.collapsed(
          position: DocumentPosition(
            nodeId: nodeId,
            nodePosition: TextNodePosition(offset: startOffset + text.length),
          ),
        ),
        SelectionChangeType.placeCaret,
        SelectionReason.userInteraction,
      ),
    ]);
  }

  group('Editor Keyboard, Slash Menu & Undo/Redo', () {
    testWidgets('Ctrl+Z, Ctrl+Shift+Z, and Undo/Redo toolbar buttons work',
        (tester) async {
      await pumpEditor(
        tester,
        pageId: 'page-undo-redo',
        initialText: 'Initial',
      );
      await focusLastParagraph(tester);

      final superEditor = tester.widget<SuperEditor>(find.byType(SuperEditor));
      final targetNodeId = superEditor.editor.document.last.id;

      insertAtEndAndMoveCaret(superEditor.editor, targetNodeId, ' Edited');
      await tester.pump(const Duration(milliseconds: 50));
      expect(
        (superEditor.editor.document.last as TextNode).text.toPlainText(),
        equals('Initial Edited'),
      );

      // Ctrl+Z undoes the edit
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyZ);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyZ);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump(const Duration(milliseconds: 50));
      expect(
        (superEditor.editor.document.last as TextNode).text.toPlainText(),
        equals('Initial'),
      );

      // Ctrl+Shift+Z redoes the edit
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyZ);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyZ);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump(const Duration(milliseconds: 50));
      expect(
        (superEditor.editor.document.last as TextNode).text.toPlainText(),
        equals('Initial Edited'),
      );

      // Toolbar Undo & Redo icons work without stealing focus from SuperEditor
      await tester.tap(find.byIcon(Icons.undo));
      await tester.pump(const Duration(milliseconds: 50));
      expect(
        (superEditor.editor.document.last as TextNode).text.toPlainText(),
        equals('Initial'),
      );
      expect(superEditor.focusNode?.hasFocus, isTrue);

      await tester.tap(find.byIcon(Icons.redo));
      await tester.pump(const Duration(milliseconds: 50));
      expect(
        (superEditor.editor.document.last as TextNode).text.toPlainText(),
        equals('Initial Edited'),
      );
      expect(superEditor.focusNode?.hasFocus, isTrue);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 2));
    });

    testWidgets(
        'Slash menu responds to ArrowDown, ArrowUp, Enter, and Escape keys',
        (tester) async {
      await pumpEditor(
        tester,
        pageId: 'page-slash-keys',
        initialText: '',
      );
      await focusLastParagraph(tester);

      final superEditor = tester.widget<SuperEditor>(find.byType(SuperEditor));
      final targetNodeId = superEditor.editor.document.last.id;

      // Type '/' and move caret after '/'
      insertAtEndAndMoveCaret(superEditor.editor, targetNodeId, '/');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.byType(SlashCommandPopup), findsOneWidget);

      // Escape dismisses menu cleanly
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byType(SlashCommandPopup), findsNothing);

      // Clear text and re-place caret at 0 before typing '/' again
      superEditor.editor.execute([
        DeleteContentRequest(
          documentRange: DocumentRange(
            start: DocumentPosition(
              nodeId: targetNodeId,
              nodePosition: const TextNodePosition(offset: 0),
            ),
            end: DocumentPosition(
              nodeId: targetNodeId,
              nodePosition: TextNodePosition(
                offset: (superEditor.editor.document.last as TextNode)
                    .text
                    .length,
              ),
            ),
          ),
        ),
        ChangeSelectionRequest(
          DocumentSelection.collapsed(
            position: DocumentPosition(
              nodeId: targetNodeId,
              nodePosition: const TextNodePosition(offset: 0),
            ),
          ),
          SelectionChangeType.placeCaret,
          SelectionReason.userInteraction,
        ),
      ]);
      insertAtEndAndMoveCaret(superEditor.editor, targetNodeId, '/');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byType(SlashCommandPopup), findsOneWidget);

      // ArrowDown twice then ArrowUp once selects index 1 (Heading 2)
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pump();

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.byType(SlashCommandPopup), findsNothing);
      final updatedNode = superEditor.editor.document.last as ParagraphNode;
      expect(updatedNode.metadata['blockType'], equals(header2Attribution));

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 2));
    });

    testWidgets(
        'Consecutive Tab and Shift+Tab presses reliably indent and unindent without losing focus',
        (tester) async {
      await pumpEditor(
        tester,
        pageId: 'page-tab-reliable',
        initialText: 'Indent target',
      );
      await focusLastParagraph(tester);

      final superEditor = tester.widget<SuperEditor>(find.byType(SuperEditor));

      // Press Tab twice consecutively: 0 -> 1 -> 2 (never bouncing focus out)
      for (var expectedDepth = 1; expectedDepth <= 2; expectedDepth++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump(const Duration(milliseconds: 50));
        expect(
          getNodeDepth(superEditor.editor.document.last),
          equals(expectedDepth),
        );
        expect(superEditor.focusNode?.hasFocus, isTrue);
      }

      // Press Shift+Tab twice consecutively: 2 -> 1 -> 0
      for (var expectedDepth = 1; expectedDepth >= 0; expectedDepth--) {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.tab);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.tab);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await tester.pump(const Duration(milliseconds: 50));
        expect(
          getNodeDepth(superEditor.editor.document.last),
          equals(expectedDepth),
        );
        expect(superEditor.focusNode?.hasFocus, isTrue);
      }

      // Repeat Tab / Shift+Tab back-to-back 3 more cycles (6 keystrokes)
      for (var cycle = 0; cycle < 3; cycle++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump(const Duration(milliseconds: 50));
        expect(getNodeDepth(superEditor.editor.document.last), equals(1));

        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.tab);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.tab);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await tester.pump(const Duration(milliseconds: 50));
        expect(getNodeDepth(superEditor.editor.document.last), equals(0));
      }

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 2));
    });
  });
}

import 'dart:convert';
import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:ketion/features/blocks/domain/entities/block.dart';
import 'package:ketion/features/blocks/domain/usecases/get_page_blocks_usecase.dart';
import 'package:ketion/features/blocks/domain/repositories/block_repository.dart';
import 'package:ketion/features/blocks/presentation/providers/block_providers.dart';
import 'package:ketion/core/utils/result.dart';
import 'package:ketion/features/editor/domain/models/drop_intent.dart';
import 'package:ketion/features/editor/presentation/widgets/editor_history_controller.dart';
import 'package:ketion/features/editor/presentation/widgets/super_editor_host.dart';
import 'package:ketion/features/pages/domain/entities/page.dart' as page_entity;
import 'package:ketion/features/pages/domain/repositories/page_repository.dart';
import 'package:ketion/features/pages/presentation/providers/page_providers.dart';
import 'package:ketion/features/editor/presentation/table/ketion_table_component.dart';

List<Block> testBlocks = [];

class MockGetPageBlocksUseCase implements GetPageBlocksUseCase {
  MockGetPageBlocksUseCase(List<Block> initialBlocks) {
    testBlocks = List.from(initialBlocks);
  }
  @override
  Future<Result<List<Block>>> call(String pageId) async {
    return Success(testBlocks);
  }
}

class _MockPageRepo implements PageRepository {
  final page_entity.Page page;
  _MockPageRepo(this.page);

  @override
  Future<Result<page_entity.Page>> getPage(String id) async => Success(page);
  @override
  Future<Result<page_entity.Page>> createPage(
    page_entity.Page newPage, {
    String initialBlockType = 'text',
  }) async =>
      Success(page);
  @override
  Future<Result<void>> deletePage(String id) async => const Success(null);
  Future<Result<List<page_entity.Page>>> getPages() async => Success([page]);
  @override
  Future<Result<page_entity.Page>> updatePage(
    page_entity.Page updatedPage,
  ) async =>
      Success(updatedPage);
  @override
  Future<Result<List<page_entity.Page>>> getChildPages(String parentId) async =>
      const Success([]);
  @override
  Future<Result<List<page_entity.Page>>> getFavoritePages() async =>
      const Success([]);
  @override
  Future<Result<List<page_entity.Page>>> getRecentPages() async =>
      const Success([]);
  @override
  Future<Result<List<page_entity.Page>>> getTemplatePages() async =>
      const Success([]);
  @override
  Future<Result<void>> restorePage(String id) async => const Success(null);
  @override
  Future<Result<void>> permanentlyDeletePage(String id) async =>
      const Success(null);
  @override
  Future<Result<void>> emptyTrash() async => const Success(null);
  @override
  Future<Result<List<page_entity.Page>>> getDeletedPages() async =>
      const Success([]);
  @override
  Future<Result<List<page_entity.Page>>> getAllPages() async =>
      const Success([]);
  @override
  Future<Result<void>> updateCoverPosition(
          String pageId, double offset,) async =>
      const Success(null);
}

class DummyBlockRepository implements BlockRepository {
  @override
  Future<Result<Block>> createBlock(Block block) async {
    testBlocks.add(block);
    return Success(block);
  }

  @override
  Future<Result<void>> deleteBlock(
    String id, {
    required int expectedVersion,
  }) async {
    testBlocks.removeWhere((b) => b.id == id);
    return const Success(null);
  }

  @override
  Future<Result<Block>> getBlock(String id) async {
    final block = testBlocks.firstWhere((b) => b.id == id);
    return Success(block);
  }

  Future<Result<List<Block>>> getPageBlocks(String pageId) async {
    final sorted = List<Block>.from(testBlocks)
      ..sort((a, b) => a.position.compareTo(b.position));
    return Success(sorted);
  }

  @override
  Future<Result<List<Block>>> getBlocksForPage(String pageId) async {
    final sorted = List<Block>.from(testBlocks)
      ..sort((a, b) => a.position.compareTo(b.position));
    return Success(sorted);
  }

  @override
  Future<Result<List<Block>>> getChildBlocks(String parentBlockId) async {
    return Success(
      testBlocks
          .where((b) => b.parentBlockId == parentBlockId && !b.deleted)
          .toList(),
    );
  }

  @override
  Future<Result<void>> updateBlock(
    Block block, {
    required int expectedVersion,
  }) async {
    final index = testBlocks.indexWhere((b) => b.id == block.id);
    if (index != -1) {
      testBlocks[index] = block;
    }
    return const Success(null);
  }

  @override
  Future<Result<List<Block>>> moveBlock(
    String sourceBlockId,
    DropIntent intent,
  ) async {
    return const Success([]);
  }

  @override
  Future<Result<void>> splitBlock({
    required Block updatedOriginalBlock,
    required int originalExpectedVersion,
    required Block newBlock,
  }) async {
    testBlocks.add(newBlock);
    return const Success(null);
  }

  @override
  Future<Result<void>> mergeBlocks({
    required Block mergedBlock,
    required int survivorExpectedVersion,
    required String deletedBlockId,
    required int victimExpectedVersion,
  }) async {
    testBlocks.removeWhere((b) => b.id == deletedBlockId);
    return const Success(null);
  }

  Future<Result<void>> updateBlocks(List<Block> blocks) async {
    for (final block in blocks) {
      final index = testBlocks.indexWhere((b) => b.id == block.id);
      if (index != -1) {
        testBlocks[index] = block;
      }
    }
    return const Success(null);
  }

  Future<Result<void>> deleteBlocks(List<String> ids) async =>
      const Success(null);
  Future<Result<void>> hardDeleteBlock(String id) async => const Success(null);
  @override
  Future<Result<void>> restoreBlock(
    String id,
    String data,
    String? parentBlockId,
    double position,
  ) async {
    return const Success(null);
  }
}

Future<void> pumpUntilInitialized(WidgetTester tester) async {
  int attempts = 0;
  while (find.byType(CircularProgressIndicator).evaluate().isNotEmpty &&
      attempts < 50) {
    await tester.pump(const Duration(milliseconds: 50));
    attempts++;
  }
  if (attempts >= 50) {
    throw Exception('pumpUntilInitialized timed out');
  }
  await tester.pump(const Duration(milliseconds: 50));
}

void main() {
  const pageId = 'test-page';

  Widget buildTestApp({
    required List<Block> blocks,
    required page_entity.Page testPage,
    double width = 800,
    double height = 600,
    ThemeData? theme,
  }) {
    return ProviderScope(
      overrides: [
        getPageBlocksUseCaseProvider
            .overrideWithValue(MockGetPageBlocksUseCase(blocks)),
        blockRepositoryProvider.overrideWithValue(DummyBlockRepository()),
        pageRepositoryProvider.overrideWithValue(_MockPageRepo(testPage)),
      ],
      child: MaterialApp(
        theme: theme,
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: width,
              height: height,
              child: Consumer(
                builder: (context, ref, child) {
                  ref.watch(editorHistoryControllerProvider(pageId));
                  return SuperEditorHost(
                    pageId: pageId,
                    onTitleChanged: (title) async => const Success(null),
                    onIconChanged: (icon) async => const Success(null),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }

  final testPage = page_entity.Page(
    id: pageId,
    title: 'Test',
    createdAt: DateTime.now(),
    updatedAt: DateTime.now(),
  );

  List<Block> createInitialTableBlock() {
    return [
      Block(
        id: 'table1',
        pageId: pageId,
        type: 'table',
        data: jsonEncode({
          'columnCount': 2,
          'rows': <Map<String, dynamic>>[
            {
              'id': 'row_1',
              'cells': <Map<String, dynamic>>[
                {'id': 'cell_1_1', 'spans': <dynamic>[]},
                {'id': 'cell_1_2', 'spans': <dynamic>[]},
              ],
            },
            {
              'id': 'row_2',
              'cells': <Map<String, dynamic>>[
                {'id': 'cell_2_1', 'spans': <dynamic>[]},
                {'id': 'cell_2_2', 'spans': <dynamic>[]},
              ],
            },
          ],
        }),
        position: 1000,
        createdAt: DateTime.now(),
        updatedAt: DateTime.now(),
      ),
    ];
  }

  testWidgets(
      'Matrix Test: FocusNode and Controller Identity Checks during structural mutation',
      (tester) async {
    await tester.pumpWidget(
      buildTestApp(blocks: createInitialTableBlock(), testPage: testPage),
    );
    await pumpUntilInitialized(tester);
    await tester.pumpAndSettle();

    final textFieldsFinder = find.descendant(
      of: find.byType(KetionTableComponent),
      matching: find.byType(TextField),
    );
    expect(textFieldsFinder, findsNWidgets(4));

    // Retrieve original controllers and focus nodes for the first cell
    final originalTextField = tester.widget<TextField>(textFieldsFinder.at(0));
    final originalFocusNode = originalTextField.focusNode;
    final originalController = originalTextField.controller;

    expect(originalFocusNode, isNotNull);
    expect(originalController, isNotNull);

    // Give it focus
    originalFocusNode!.requestFocus();
    await tester.pumpAndSettle();

    // Add row below the first row
    final rowMenuButton = find.byIcon(Icons.more_horiz).first;
    await tester.tap(rowMenuButton);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Insert row below'));
    await tester.pumpAndSettle(const Duration(milliseconds: 1000));

    // Now there should be 6 text fields
    final newTextFieldsFinder = find.descendant(
      of: find.byType(KetionTableComponent),
      matching: find.byType(TextField),
    );
    expect(newTextFieldsFinder, findsNWidgets(6));

    // The first cell should still be the exact same FocusNode and Controller
    final preservedTextField =
        tester.widget<TextField>(newTextFieldsFinder.at(0));
    expect(preservedTextField.focusNode, same(originalFocusNode));
    expect(preservedTextField.controller, same(originalController));

    // The newly created row should now have focus
    final newTextField = tester.widget<TextField>(newTextFieldsFinder.at(2));
    expect(newTextField.focusNode!.hasFocus, true);
  });

  testWidgets('Matrix Test: Geometry recalculation on structural changes',
      (tester) async {
    await tester.pumpWidget(
      buildTestApp(blocks: createInitialTableBlock(), testPage: testPage),
    );
    await pumpUntilInitialized(tester);
    await tester.pumpAndSettle();

    final tableComponentFinder = find.byType(KetionTableComponent);
    final ketionTableComponentState =
        tester.state(tableComponentFinder) as dynamic;

    // Should have valid geometry initially
    expect(ketionTableComponentState.geometry, isNotNull);
    final initialTableHeight = ketionTableComponentState.geometry.tableHeight;
    final initialRowRects = ketionTableComponentState.geometry.rowRects.length;

    expect(initialRowRects, 2);

    // Add row
    final rowMenuButton = find.byIcon(Icons.more_horiz).first;
    await tester.tap(rowMenuButton);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Insert row below'));
    await tester.pumpAndSettle(const Duration(milliseconds: 1000));

    // Geometry should be updated
    final updatedGeometry = ketionTableComponentState.geometry;
    expect(updatedGeometry.rowRects.length, 3);
    expect(updatedGeometry.tableHeight, greaterThan(initialTableHeight as num));
  });

  testWidgets('Matrix Test: Undo identity tests', (tester) async {
    await tester.pumpWidget(
      buildTestApp(blocks: createInitialTableBlock(), testPage: testPage),
    );
    await pumpUntilInitialized(tester);
    await tester.pumpAndSettle();

    final textFieldsFinder = find.descendant(
      of: find.byType(KetionTableComponent),
      matching: find.byType(TextField),
    );

    final originalTextField = tester.widget<TextField>(textFieldsFinder.at(0));
    final originalController = originalTextField.controller;
    final originalFocusNode = originalTextField.focusNode;

    // Add row
    final rowMenuButton = find.byIcon(Icons.more_horiz).first;
    await tester.tap(rowMenuButton);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Insert row below'));
    await tester.pumpAndSettle(const Duration(milliseconds: 1000));

    expect(
      find.descendant(
        of: find.byType(KetionTableComponent),
        matching: find.byType(TextField),
      ),
      findsNWidgets(6),
    );

    // Simulate Cmd/Ctrl+Z for Undo.
    // Instead of raw keys that might get intercepted by focus, invoke undo directly
    final superEditorHostState =
        tester.state(find.byType(SuperEditorHost)) as dynamic;
    superEditorHostState.historyController.undo();
    superEditorHostState.historyController.undo();
    await tester.pumpAndSettle(const Duration(milliseconds: 1000));

    // Should be back to 4 text fields
    final revertedTextFieldsFinder = find.descendant(
      of: find.byType(KetionTableComponent),
      matching: find.byType(TextField),
    );
    expect(revertedTextFieldsFinder, findsNWidgets(4));

    // The first cell should still be the exact same Controller and FocusNode
    final revertedTextField =
        tester.widget<TextField>(revertedTextFieldsFinder.at(0));
    expect(revertedTextField.controller, same(originalController));
    expect(revertedTextField.focusNode, same(originalFocusNode));
  });

  testWidgets('Test A: Windows uses ordinary Draggable', (tester) async {
    await tester.pumpWidget(
      buildTestApp(
        blocks: createInitialTableBlock(),
        testPage: testPage,
        theme: ThemeData(platform: TargetPlatform.windows),
      ),
    );
    await pumpUntilInitialized(tester);
    await tester.pumpAndSettle();

    expect(find.byType(Draggable<String>), findsWidgets);
    expect(find.byType(LongPressDraggable<String>), findsNothing);
  });

  testWidgets('Test B: Android uses LongPressDraggable', (tester) async {
    await tester.pumpWidget(
      buildTestApp(
        blocks: createInitialTableBlock(),
        testPage: testPage,
        theme: ThemeData(platform: TargetPlatform.android),
      ),
    );
    await pumpUntilInitialized(tester);
    await tester.pumpAndSettle();

    expect(find.byType(LongPressDraggable<String>), findsWidgets);
  });

  testWidgets('Test C: iOS uses LongPressDraggable', (tester) async {
    await tester.pumpWidget(
      buildTestApp(
        blocks: createInitialTableBlock(),
        testPage: testPage,
        theme: ThemeData(platform: TargetPlatform.iOS),
      ),
    );
    await pumpUntilInitialized(tester);
    await tester.pumpAndSettle();

    expect(find.byType(LongPressDraggable<String>), findsWidgets);
  });

  testWidgets('Test D: Actual Windows row dragging', (tester) async {
    await tester.pumpWidget(
      buildTestApp(
        blocks: createInitialTableBlock(),
        testPage: testPage,
        theme: ThemeData(platform: TargetPlatform.windows),
      ),
    );
    await pumpUntilInitialized(tester);
    await tester.pumpAndSettle();

    final handle = find.byIcon(Icons.drag_indicator).first;
    expect(handle, findsOneWidget);

    final gesture = await tester.startGesture(
      tester.getCenter(handle),
      kind: PointerDeviceKind.mouse,
    );

    await gesture.moveBy(const Offset(0, 80));
    await tester.pumpAndSettle();

    await gesture.up();
    await tester.pumpAndSettle();
  });

  testWidgets('First row cells render with bold heading font weight',
      (tester) async {
    await tester.pumpWidget(
      buildTestApp(blocks: createInitialTableBlock(), testPage: testPage),
    );
    await pumpUntilInitialized(tester);
    await tester.pumpAndSettle();

    final textFieldsFinder = find.descendant(
      of: find.byType(KetionTableComponent),
      matching: find.byType(TextField),
    );
    expect(textFieldsFinder, findsNWidgets(4));

    // Row 0 cells (indices 0, 1) must be bold headings
    final headerCell0 = tester.widget<TextField>(textFieldsFinder.at(0));
    final headerCell1 = tester.widget<TextField>(textFieldsFinder.at(1));
    expect(headerCell0.style?.fontWeight, equals(FontWeight.bold));
    expect(headerCell1.style?.fontWeight, equals(FontWeight.bold));

    // Row 1 cells (indices 2, 3) must remain normal weight
    final bodyCell0 = tester.widget<TextField>(textFieldsFinder.at(2));
    final bodyCell1 = tester.widget<TextField>(textFieldsFinder.at(3));
    expect(bodyCell0.style?.fontWeight, equals(FontWeight.normal));
    expect(bodyCell1.style?.fontWeight, equals(FontWeight.normal));
  });
}

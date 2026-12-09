import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:super_editor/super_editor.dart';

import 'package:ketion/features/editor/presentation/widgets/depth_wrapping_component_builder.dart';
import 'package:ketion/features/editor/presentation/widgets/ketion_callout_component.dart';
import 'package:ketion/features/editor/presentation/widgets/ketion_callout_node.dart';

Widget _buildEditor({
  required Editor editor,
  required Document document,
  required DocumentComposer composer,
  required FocusNode focusNode,
  required DocumentGestureMode gestureMode,
}) {
  return MaterialApp(
    home: Scaffold(
      body: SuperEditor(
        editor: editor,
        focusNode: focusNode,
        gestureMode: gestureMode,
        componentBuilders: [
          const KetionCalloutComponentBuilder(),
          ...defaultComponentBuilders,
        ]
            .map(
              (builder) => DepthWrappingComponentBuilder(
                builder,
                document,
                editor: editor,
                composer: composer,
              ),
            )
            .toList(),
      ),
    ),
  );
}

void main() {
  for (final mode in [
    DocumentGestureMode.mouse,
    DocumentGestureMode.android,
    DocumentGestureMode.iOS,
  ]) {
    testWidgets(
      'tapping paragraph and callout lines focuses editor and places caret ($mode)',
      (tester) async {
        final document = MutableDocument(
          nodes: [
            ParagraphNode(
              id: 'p1',
              text: AttributedText('First paragraph line'),
            ),
            ParagraphNode(
              id: 'p2',
              text: AttributedText('Second paragraph line'),
            ),
            KetionCalloutNode(
              id: 'c1',
              text: AttributedText('Callout line'),
            ),
          ],
        );
        final composer = MutableDocumentComposer();
        final editor = createDefaultDocumentEditor(
          document: document,
          composer: composer,
        );
        final focusNode = FocusNode();
        addTearDown(focusNode.dispose);
        addTearDown(composer.dispose);

        await tester.pumpWidget(
          _buildEditor(
            editor: editor,
            document: document,
            composer: composer,
            focusNode: focusNode,
            gestureMode: mode,
          ),
        );
        await tester.pumpAndSettle();

        expect(focusNode.hasFocus, isFalse);
        expect(composer.selection, isNull);

        // Tap second paragraph line.
        await tester.tap(
          find.byType(ParagraphComponent).at(1),
          warnIfMissed: false,
        );
        await tester.pumpAndSettle();

        expect(focusNode.hasFocus, isTrue);
        expect(composer.selection, isNotNull);
        expect(composer.selection!.extent.nodeId, 'p2');

        // Advance past TapSequenceGestureRecognizer's double-tap window.
        await tester.pump(const Duration(milliseconds: 500));

        // Tap right-side empty area of the first paragraph line.
        final p1Rect = tester.getRect(find.byType(ParagraphComponent).at(0));
        await tester.tapAt(Offset(p1Rect.right - 8, p1Rect.center.dy));
        await tester.pumpAndSettle();

        expect(focusNode.hasFocus, isTrue);
        expect(composer.selection, isNotNull);
        expect(composer.selection!.extent.nodeId, 'p1');

        // Advance past TapSequenceGestureRecognizer's double-tap window.
        await tester.pump(const Duration(milliseconds: 500));

        // Clear focus and selection, then tap inside callout background area.
        focusNode.unfocus();
        editor.execute([const ClearSelectionRequest()]);
        await tester.pumpAndSettle();

        expect(focusNode.hasFocus, isFalse);
        expect(composer.selection, isNull);

        await tester.tap(
          find.byType(KetionCalloutComponent),
          warnIfMissed: false,
        );
        await tester.pumpAndSettle();

        expect(focusNode.hasFocus, isTrue);
        expect(composer.selection, isNotNull);
        expect(composer.selection!.extent.nodeId, 'c1');
      },
    );
  }
}

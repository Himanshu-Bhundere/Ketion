import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ketion/features/pages/domain/entities/page.dart' as entity;
import 'package:ketion/features/pages/presentation/providers/page_providers.dart';
import 'package:ketion/features/pages/presentation/widgets/page_tree_section.dart';

entity.Page _makePage(
  String id,
  String title, {
  String? parentPageId,
  String? icon,
  required DateTime createdAt,
}) {
  return entity.Page(
    id: id,
    parentPageId: parentPageId,
    title: title,
    icon: icon,
    createdAt: createdAt,
    updatedAt: createdAt,
  );
}

void main() {
  final base = DateTime(2026, 12, 1, 10, 0);

  group('buildPageTree', () {
    test('groups nested pages under parents and orders siblings by createdAt',
        () {
      final pages = [
        _makePage('child-2', 'Child 2', parentPageId: 'root-1', createdAt: base.add(const Duration(minutes: 3))),
        _makePage('root-2', 'Root 2', createdAt: base.add(const Duration(minutes: 4))),
        _makePage('child-1', 'Child 1', parentPageId: 'root-1', createdAt: base.add(const Duration(minutes: 2))),
        _makePage('root-1', 'Root 1', createdAt: base.add(const Duration(minutes: 1))),
        _makePage('grandchild', 'Grandchild', parentPageId: 'child-1', createdAt: base.add(const Duration(minutes: 5))),
      ];

      final tree = buildPageTree(pages);
      expect(tree.roots.map((p) => p.id).toList(), equals(['root-1', 'root-2']));
      expect(
        tree.childrenByParentId['root-1']?.map((p) => p.id).toList(),
        equals(['child-1', 'child-2']),
      );
      expect(
        tree.childrenByParentId['child-1']?.map((p) => p.id).toList(),
        equals(['grandchild']),
      );
    });

    test('treats orphaned and self-referencing pages as roots', () {
      final pages = [
        _makePage('orphan', 'Orphan', parentPageId: 'missing', createdAt: base),
        _makePage('self', 'Self', parentPageId: 'self', createdAt: base.add(const Duration(minutes: 1))),
      ];

      final tree = buildPageTree(pages);
      expect(tree.roots.map((p) => p.id).toList(), equals(['orphan', 'self']));
      expect(tree.childrenByParentId, isEmpty);
    });
  });

  group('PageTreeSection widget', () {
    testWidgets('expands/collapses section and nested rows and opens tapped page',
        (tester) async {
      final pages = [
        _makePage('root-1', 'Work Notes', icon: '💼', createdAt: base),
        _makePage(
          'child-1',
          'Q1 Plan',
          parentPageId: 'root-1',
          createdAt: base.add(const Duration(minutes: 1)),
        ),
      ];
      entity.Page? openedPage;

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            allPagesProvider.overrideWith((ref) async => pages),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: PageTreeSection(
                headerLabel: 'Pages',
                onOpenPage: (page) => openedPage = page,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Work Notes'), findsOneWidget);
      expect(find.text('Q1 Plan'), findsNothing);

      // Expand root row to reveal nested child note.
      await tester.tap(find.byIcon(Icons.keyboard_arrow_right));
      await tester.pumpAndSettle();
      expect(find.text('Q1 Plan'), findsOneWidget);

      // Tapping nested note triggers onOpenPage.
      await tester.tap(find.text('Q1 Plan'));
      await tester.pumpAndSettle();
      expect(openedPage?.id, equals('child-1'));

      // Collapsing the section header hides the list.
      await tester.tap(find.text('Pages'));
      await tester.pumpAndSettle();
      expect(find.text('Work Notes'), findsNothing);
    });
  });
}

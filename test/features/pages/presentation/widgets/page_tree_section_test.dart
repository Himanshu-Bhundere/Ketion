import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ketion/core/utils/result.dart';
import 'package:ketion/features/collections/domain/entities/collection.dart';
import 'package:ketion/features/collections/domain/repositories/collection_repository.dart';
import 'package:ketion/features/collections/presentation/providers/collection_providers.dart';
import 'package:ketion/features/pages/domain/entities/page.dart' as entity;
import 'package:ketion/features/pages/presentation/providers/page_providers.dart';
import 'package:ketion/features/pages/presentation/widgets/page_tree_section.dart';

class _FakeCollectionRepository implements CollectionRepository {
  final List<Collection> collections = [];
  final Map<String, Set<String>> pageIdsByCollection = {};

  @override
  Future<Result<void>> createCollection(Collection collection) async {
    collections.add(collection);
    pageIdsByCollection.putIfAbsent(collection.id, () => <String>{});
    return const Success(null);
  }

  @override
  Future<Result<Collection>> getCollection(String id) async {
    final c = collections.firstWhere((e) => e.id == id);
    return Success(c);
  }

  @override
  Future<Result<void>> updateCollection(Collection collection) async {
    final idx = collections.indexWhere((e) => e.id == collection.id);
    if (idx != -1) collections[idx] = collection;
    return const Success(null);
  }

  @override
  Future<Result<void>> deleteCollection(String id) async {
    collections.removeWhere((e) => e.id == id);
    pageIdsByCollection.remove(id);
    return const Success(null);
  }

  @override
  Future<Result<List<Collection>>> getAllCollections() async {
    return Success(List.unmodifiable(collections));
  }

  @override
  Future<Result<List<Collection>>> getCollectionsForPage(String pageId) async {
    final ids = pageIdsByCollection.entries
        .where((e) => e.value.contains(pageId))
        .map((e) => e.key)
        .toSet();
    return Success(collections.where((c) => ids.contains(c.id)).toList());
  }

  @override
  Future<Result<void>> assignCollectionToPage(
    String pageId,
    String collectionId,
  ) async {
    pageIdsByCollection.putIfAbsent(collectionId, () => <String>{}).add(pageId);
    return const Success(null);
  }

  @override
  Future<Result<void>> removeCollectionFromPage(
    String pageId,
    String collectionId,
  ) async {
    pageIdsByCollection[collectionId]?.remove(pageId);
    return const Success(null);
  }

  @override
  Future<Result<void>> setPageCollections(
    String pageId,
    List<String> collectionIds,
  ) async {
    for (final entry in pageIdsByCollection.entries) {
      entry.value.remove(pageId);
    }
    for (final cid in collectionIds) {
      pageIdsByCollection.putIfAbsent(cid, () => <String>{}).add(pageId);
    }
    return const Success(null);
  }
}

void main() {
  final base = DateTime(2026, 12, 1, 10, 0);

  Widget buildTreeHarness({
    required _FakeCollectionRepository repo,
    required List<entity.Page> pages,
    void Function(entity.Page page, {bool focusTitle})? onOpenPage,
  }) {
    final pageById = {for (final p in pages) p.id: p};
    return ProviderScope(
      overrides: [
        collectionRepositoryProvider.overrideWithValue(repo),
        allPagesProvider.overrideWith((ref) async => pages),
        listPagesMapProvider.overrideWith((ref) async {
          final cols = await ref.watch(collectionsFutureProvider.future);
          final result = <String, List<entity.Page>>{};
          for (final c in cols) {
            final ids = repo.pageIdsByCollection[c.id] ?? const <String>{};
            result[c.id] = ids
                .map((id) => pageById[id])
                .whereType<entity.Page>()
                .toList();
          }
          return result;
        }),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: PageTreeSection(
            headerLabel: 'Pages',
            onOpenPage: onOpenPage,
          ),
        ),
      ),
    );
  }

  testWidgets(
    'Pages + creates a named list without opening editor and notes have no toggle',
    (tester) async {
      final repo = _FakeCollectionRepository();
      final note = entity.Page(
        id: 'n-1',
        title: 'Sprint Plan',
        createdAt: base,
        updatedAt: base,
      );
      entity.Page? openedNote;

      await tester.pumpWidget(
        buildTreeHarness(
          repo: repo,
          pages: [note],
          onOpenPage: (page, {bool focusTitle = false}) => openedNote = page,
        ),
      );
      await tester.pumpAndSettle();

      // Clicking + on Pages header prompts for list name (does not open editor).
      await tester.tap(find.byTooltip('New list'));
      await tester.pumpAndSettle();
      expect(find.text('New List'), findsOneWidget);

      await tester.enterText(find.byType(TextField), 'Work');
      await tester.tap(find.widgetWithText(FilledButton, 'Create'));
      await tester.pumpAndSettle();

      expect(find.text('Work'), findsOneWidget);
      expect(openedNote, isNull);

      // Put a note inside Work and refresh provider state.
      repo.pageIdsByCollection[repo.collections.single.id] = {'n-1'};
      final container = ProviderScope.containerOf(
        tester.element(find.byType(PageTreeSection)),
      );
      container.invalidate(listPagesMapProvider);
      await tester.pumpAndSettle();

      // Expand list -> note appears with NO chevron toggle and NO + button.
      await tester.tap(find.text('Work'));
      await tester.pumpAndSettle();
      expect(find.text('Sprint Plan'), findsOneWidget);
      // Only the Pages header + and the Work list + exist (none on Sprint Plan).
      expect(find.byIcon(Icons.add), findsNWidgets(2));
      expect(find.byIcon(Icons.keyboard_arrow_right), findsNothing);

      // Tapping the note opens it.
      await tester.tap(find.text('Sprint Plan'));
      await tester.pumpAndSettle();
      expect(openedNote?.id, equals('n-1'));
    },
  );

  testWidgets(
    'rename list updates title, non-empty delete shows error, empty delete succeeds',
    (tester) async {
      final repo = _FakeCollectionRepository();
      final col = Collection(
        id: 'c-1',
        name: 'Personal',
        createdAt: base,
        updatedAt: base,
      );
      repo.collections.add(col);
      repo.pageIdsByCollection['c-1'] = {'n-1'};
      final note = entity.Page(
        id: 'n-1',
        title: 'Groceries',
        createdAt: base,
        updatedAt: base,
      );

      await tester.pumpWidget(
        buildTreeHarness(repo: repo, pages: [note]),
      );
      await tester.pumpAndSettle();

      // Rename list.
      await tester.tap(find.byTooltip('List options'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Rename list'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Home Tasks');
      await tester.tap(find.widgetWithText(FilledButton, 'Save'));
      await tester.pumpAndSettle();
      expect(find.text('Home Tasks'), findsOneWidget);

      // Attempt deleting non-empty list -> blocked with error dialog.
      await tester.tap(find.byTooltip('List options'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete list'));
      await tester.pumpAndSettle();
      expect(find.text('Cannot delete list'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, 'OK'));
      await tester.pumpAndSettle();
      expect(find.text('Home Tasks'), findsOneWidget);

      // Empty the list and delete -> succeeds.
      repo.pageIdsByCollection['c-1'] = {};
      final container = ProviderScope.containerOf(
        tester.element(find.byType(PageTreeSection)),
      );
      container.invalidate(listPagesMapProvider);
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('List options'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete list'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
      await tester.pumpAndSettle();
      expect(find.text('Home Tasks'), findsNothing);
    },
  );

  testWidgets('dragging a note onto another list moves it', (tester) async {
    final repo = _FakeCollectionRepository();
    repo.collections.addAll([
      Collection(id: 'c-a', name: 'List A', createdAt: base, updatedAt: base),
      Collection(
        id: 'c-b',
        name: 'List B',
        createdAt: base.add(const Duration(minutes: 1)),
        updatedAt: base.add(const Duration(minutes: 1)),
      ),
    ]);
    repo.pageIdsByCollection['c-a'] = {'n-1'};
    repo.pageIdsByCollection['c-b'] = {};
    final note = entity.Page(
      id: 'n-1',
      title: 'Move Me',
      createdAt: base,
      updatedAt: base,
    );

    await tester.pumpWidget(
      buildTreeHarness(repo: repo, pages: [note]),
    );
    await tester.pumpAndSettle();

    // Expand List A to expose note.
    await tester.tap(find.text('List A'));
    await tester.pumpAndSettle();
    expect(find.text('Move Me'), findsOneWidget);

    // Long-press drag (mobile default platform in tests) from note to List B.
    final start = tester.getCenter(find.text('Move Me'));
    final end = tester.getCenter(find.text('List B'));
    final gesture = await tester.startGesture(start);
    await tester.pump(const Duration(milliseconds: 600));
    await gesture.moveTo(end);
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();

    expect(repo.pageIdsByCollection['c-a'], isEmpty);
    expect(repo.pageIdsByCollection['c-b'], equals({'n-1'}));
    expect(find.text('Move Me'), findsOneWidget);
  });
}

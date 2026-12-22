import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ketion/core/errors/failures.dart';
import 'package:ketion/core/utils/result.dart';
import 'package:ketion/features/collections/domain/entities/collection.dart';
import 'package:ketion/features/collections/domain/repositories/collection_repository.dart';
import 'package:ketion/features/collections/presentation/providers/collection_providers.dart';
import 'package:ketion/features/pages/domain/entities/page.dart' as entity;
import 'package:ketion/features/pages/domain/repositories/page_repository.dart';
import 'package:ketion/features/pages/presentation/providers/page_providers.dart';
import 'package:ketion/features/pages/presentation/widgets/list_dialogs.dart';
import 'package:ketion/features/pages/presentation/widgets/page_tree_section.dart';
import 'package:ketion/features/publish/presentation/providers/publish_providers.dart';

class _RecordingPublishController extends PublishController {
  final List<String> unpublishedPageIds = [];

  _RecordingPublishController(super.ref);

  @override
  Future<void> unpublish(String pageId) async {
    unpublishedPageIds.add(pageId);
  }
}

class _FakePageRepository implements PageRepository {
  final List<entity.Page> createdPages = [];
  final Map<String, entity.Page> pagesById = {};
  final Set<String> deletedPageIds = {};

  void seed(List<entity.Page> pages) {
    for (final p in pages) {
      pagesById[p.id] = p;
    }
  }

  @override
  Future<Result<void>> createPage(
    entity.Page page, {
    String initialBlockType = 'text',
  }) async {
    createdPages.add(page);
    pagesById[page.id] = page;
    return const Success(null);
  }

  @override
  Future<Result<entity.Page>> getPage(String id) async {
    final page = pagesById[id];
    if (page == null || deletedPageIds.contains(id)) {
      return Error(StorageFailure('Page not found: $id'));
    }
    return Success(page);
  }

  @override
  Future<Result<void>> updatePage(entity.Page page) async {
    pagesById[page.id] = page;
    return const Success(null);
  }

  @override
  Future<Result<void>> deletePage(String id) async {
    deletedPageIds.add(id);
    pagesById.remove(id);
    return const Success(null);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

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
    _FakePageRepository? pageRepo,
    bool compact = false,
    void Function(entity.Page page, {bool focusTitle})? onOpenPage,
  }) {
    final activePageRepo = pageRepo ?? (_FakePageRepository()..seed(pages));
    return ProviderScope(
      overrides: [
        collectionRepositoryProvider.overrideWithValue(repo),
        pageRepositoryProvider.overrideWithValue(activePageRepo),
        allPagesProvider.overrideWith(
          (ref) async => activePageRepo.pagesById.values.toList(),
        ),
        listPagesMapProvider.overrideWith((ref) async {
          final cols = await ref.watch(collectionsFutureProvider.future);
          final result = <String, List<entity.Page>>{};
          for (final c in cols) {
            final ids = repo.pageIdsByCollection[c.id] ?? const <String>{};
            result[c.id] = ids
                .map((id) => activePageRepo.pagesById[id])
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
            compact: compact,
            showHeader: !compact,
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

  test('findCollectionByName matches case-insensitively and honors excludeId',
      () {
    final collections = [
      Collection(id: 'c-1', name: 'Work', createdAt: base, updatedAt: base),
      Collection(id: 'c-2', name: 'Personal', createdAt: base, updatedAt: base),
    ];

    expect(findCollectionByName(collections, '  work ')?.id, 'c-1');
    expect(
      findCollectionByName(collections, 'Work', excludeId: 'c-1'),
      isNull,
    );
    expect(findCollectionByName(collections, 'Ideas'), isNull);
  });

  testWidgets(
    'showCreateListAndNoteDialog displays existing lists and reuses selected or matching list',
    (tester) async {
      final colRepo = _FakeCollectionRepository()
        ..collections.addAll([
          Collection(id: 'c-w', name: 'Work', createdAt: base, updatedAt: base),
          Collection(
            id: 'c-p',
            name: 'Personal',
            createdAt: base.add(const Duration(minutes: 1)),
            updatedAt: base.add(const Duration(minutes: 1)),
          ),
        ]);
      final pageRepo = _FakePageRepository();

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            collectionRepositoryProvider.overrideWithValue(colRepo),
            pageRepositoryProvider.overrideWithValue(pageRepo),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: Consumer(
                builder: (context, ref, _) => Column(
                  children: [
                    ElevatedButton(
                      onPressed: () =>
                          showCreateListAndNoteDialog(context, ref),
                      child: const Text('Open New Note'),
                    ),
                    ElevatedButton(
                      onPressed: () => showCreateListDialog(context, ref),
                      child: const Text('Open New List'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );

      // 1) Selecting an existing list chip places a differently named note inside it.
      await tester.tap(find.text('Open New Note'));
      await tester.pumpAndSettle();

      expect(find.widgetWithText(ChoiceChip, 'Work'), findsOneWidget);
      expect(find.widgetWithText(ChoiceChip, 'Personal'), findsOneWidget);

      await tester.tap(find.widgetWithText(ChoiceChip, 'Work'));
      await tester.enterText(find.byType(TextField), 'Q1 Plan');
      await tester.tap(find.widgetWithText(FilledButton, 'Create'));
      await tester.pumpAndSettle();

      expect(colRepo.collections.length, 2);
      expect(pageRepo.createdPages.single.title, 'Q1 Plan');
      expect(
        colRepo.pageIdsByCollection['c-w'],
        equals({pageRepo.createdPages.single.id}),
      );

      // 2) Typing same name in Auto mode reuses existing list instead of duplicating.
      await tester.tap(find.text('Open New Note'));
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField), 'personal');
      await tester.pump();
      expect(
        find.textContaining('already exists — will add note inside it'),
        findsOneWidget,
      );
      await tester.tap(find.widgetWithText(FilledButton, 'Create'));
      await tester.pumpAndSettle();

      expect(colRepo.collections.length, 2);
      expect(pageRepo.createdPages.length, 2);
      expect(
        colRepo.pageIdsByCollection['c-p'],
        equals({pageRepo.createdPages.last.id}),
      );

      // 3) Pages + dialog with duplicate name does not create a duplicate list.
      await tester.tap(find.text('Open New List'));
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField), '  WORK ');
      await tester.pump();
      expect(
        find.textContaining('already exists — it will be opened instead'),
        findsOneWidget,
      );
      await tester.tap(find.widgetWithText(FilledButton, 'Create'));
      await tester.pumpAndSettle();

      expect(colRepo.collections.length, 2);
    },
  );

  testWidgets(
    'blocks duplicate note name inside the same collection while allowing it in another',
    (tester) async {
      final colRepo = _FakeCollectionRepository()
        ..collections.addAll([
          Collection(id: 'c-w', name: 'Work', createdAt: base, updatedAt: base),
          Collection(
            id: 'c-p',
            name: 'Personal',
            createdAt: base.add(const Duration(minutes: 1)),
            updatedAt: base.add(const Duration(minutes: 1)),
          ),
        ]);
      final existingNote = entity.Page(
        id: 'n-existing',
        title: 'Test',
        createdAt: base,
        updatedAt: base,
      );
      colRepo.pageIdsByCollection['c-w'] = {'n-existing'};
      final pageRepo = _FakePageRepository();

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            collectionRepositoryProvider.overrideWithValue(colRepo),
            pageRepositoryProvider.overrideWithValue(pageRepo),
            allPagesProvider.overrideWith((ref) async => [existingNote]),
            listPagesMapProvider.overrideWith((ref) async {
              return {
                'c-w': colRepo.pageIdsByCollection['c-w']!
                    .map((_) => existingNote)
                    .toList(),
                'c-p': const <entity.Page>[],
              };
            }),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: Consumer(
                builder: (context, ref, _) => ElevatedButton(
                  onPressed: () => showCreateListAndNoteDialog(context, ref),
                  child: const Text('Open New Note'),
                ),
              ),
            ),
          ),
        ),
      );

      // Creating "test" in Work is rejected with an error.
      await tester.tap(find.text('Open New Note'));
      await tester.pumpAndSettle();

      await tester.tap(find.widgetWithText(ChoiceChip, 'Work'));
      await tester.enterText(find.byType(TextField), 'test');
      await tester.pump();
      expect(
        find.text('A note named "Test" already exists in "Work"'),
        findsOneWidget,
      );
      await tester.tap(find.widgetWithText(FilledButton, 'Create'));
      await tester.pumpAndSettle();
      expect(find.text('New Note'), findsOneWidget);
      expect(pageRepo.createdPages, isEmpty);

      // Switching to Personal allows creating "test".
      await tester.tap(find.widgetWithText(ChoiceChip, 'Personal'));
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Create'));
      await tester.pumpAndSettle();

      expect(pageRepo.createdPages.length, 1);
      expect(
        colRepo.pageIdsByCollection['c-p'],
        equals({pageRepo.createdPages.single.id}),
      );
    },
  );

  testWidgets(
    'note three-dot menu renames with duplicate validation and deletes note after confirmation',
    (tester) async {
      final colRepo = _FakeCollectionRepository()
        ..collections.add(
          Collection(id: 'c-1', name: 'Work', createdAt: base, updatedAt: base),
        );
      final noteA = entity.Page(
        id: 'n-a',
        title: 'Alpha',
        createdAt: base,
        updatedAt: base,
      );
      final noteB = entity.Page(
        id: 'n-b',
        title: 'Beta',
        createdAt: base.add(const Duration(minutes: 1)),
        updatedAt: base.add(const Duration(minutes: 1)),
      );
      colRepo.pageIdsByCollection['c-1'] = {'n-a', 'n-b'};
      final pageRepo = _FakePageRepository()..seed([noteA, noteB]);

      await tester.pumpWidget(
        buildTreeHarness(
          repo: colRepo,
          pages: [noteA, noteB],
          pageRepo: pageRepo,
        ),
      );
      await tester.pumpAndSettle();

      // Expand Work list -> both notes show three-dot menus.
      await tester.tap(find.text('Work'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Note options'), findsNWidgets(2));

      // Open Alpha's menu -> Rename note.
      await tester.tap(find.byTooltip('Note options').first);
      await tester.pumpAndSettle();
      expect(find.text('Rename note'), findsOneWidget);
      expect(find.text('Delete note'), findsOneWidget);
      await tester.tap(find.text('Rename note'));
      await tester.pumpAndSettle();

      // Duplicate name in same list is rejected.
      await tester.enterText(find.byType(TextField), 'beta');
      await tester.tap(find.widgetWithText(FilledButton, 'Save'));
      await tester.pumpAndSettle();
      expect(
        find.text('A note named "Beta" already exists in "Work"'),
        findsOneWidget,
      );

      // Unique name succeeds and updates the tree.
      await tester.enterText(find.byType(TextField), 'Alpha Updated');
      await tester.tap(find.widgetWithText(FilledButton, 'Save'));
      await tester.pumpAndSettle();
      expect(find.text('Alpha Updated'), findsOneWidget);
      expect(pageRepo.pagesById['n-a']?.title, equals('Alpha Updated'));

      // Delete note: cancel keeps it, confirm moves it to Trash.
      await tester.tap(find.byTooltip('Note options').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete note'));
      await tester.pumpAndSettle();
      expect(find.text('Delete note?'), findsOneWidget);
      await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
      await tester.pumpAndSettle();
      expect(find.text('Alpha Updated'), findsOneWidget);

      await tester.tap(find.byTooltip('Note options').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete note'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
      await tester.pumpAndSettle();

      expect(pageRepo.deletedPageIds, contains('n-a'));
      expect(find.text('Alpha Updated'), findsNothing);
      expect(find.text('Beta'), findsOneWidget);
    },
  );

  testWidgets(
    'note three-dot menu unpublishes a published note before deleting it',
    (tester) async {
      final colRepo = _FakeCollectionRepository()
        ..collections.add(
          Collection(id: 'c-1', name: 'Work', createdAt: base, updatedAt: base),
        );
      final pubNote = entity.Page(
        id: 'n-pub',
        title: 'Public Doc',
        createdAt: base,
        updatedAt: base,
        publishedSlug: 'p' * 43,
        publishedUrl: 'https://example.com/p/${'p' * 43}',
        publishedAt: base,
      );
      colRepo.pageIdsByCollection['c-1'] = {'n-pub'};
      final pageRepo = _FakePageRepository()..seed([pubNote]);
      late _RecordingPublishController publishController;

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            collectionRepositoryProvider.overrideWithValue(colRepo),
            pageRepositoryProvider.overrideWithValue(pageRepo),
            publishControllerProvider.overrideWith((ref) {
              publishController = _RecordingPublishController(ref);
              return publishController;
            }),
            allPagesProvider.overrideWith(
              (ref) async => pageRepo.pagesById.values.toList(),
            ),
            listPagesMapProvider.overrideWith((ref) async {
              return {
                'c-1': (colRepo.pageIdsByCollection['c-1'] ?? const <String>{})
                    .map((id) => pageRepo.pagesById[id])
                    .whereType<entity.Page>()
                    .toList(),
              };
            }),
          ],
          child: const MaterialApp(
            home: Scaffold(
              body: PageTreeSection(headerLabel: 'Pages'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Work'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Note options'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete note'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
      await tester.pumpAndSettle();

      expect(publishController.unpublishedPageIds, equals(['n-pub']));
      expect(pageRepo.deletedPageIds, contains('n-pub'));
    },
  );
}

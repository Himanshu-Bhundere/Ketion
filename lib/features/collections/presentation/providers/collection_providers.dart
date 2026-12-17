import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/database/app_database.dart' hide Collection, Page;
import '../../../../core/utils/logger.dart';
import '../../../pages/domain/entities/page.dart' as entity;
import '../../../pages/presentation/providers/page_providers.dart';
import '../../../sync/presentation/providers/sync_providers.dart';
import '../../data/repositories/collection_repository_impl.dart';
import '../../domain/repositories/collection_repository.dart';
import '../../domain/entities/collection.dart';
import '../../domain/usecases/create_collection_usecase.dart';
import '../../domain/usecases/delete_collection_usecase.dart';
import '../../domain/usecases/get_collection_usecase.dart';
import '../../domain/usecases/update_collection_usecase.dart';
import '../../domain/usecases/get_page_collections_usecase.dart';
import '../../domain/usecases/assign_collection_to_page_usecase.dart';
import '../../domain/usecases/remove_collection_from_page_usecase.dart';
import '../../domain/usecases/set_page_collections_usecase.dart';

final collectionRepositoryProvider = Provider<CollectionRepository>((ref) {
  final db = ref.watch(appDatabaseProvider);
  final syncQueue = ref.watch(syncQueueRepositoryProvider);
  return CollectionRepositoryImpl(db, syncQueue, appLogger);
});

final createCollectionUseCaseProvider =
    Provider<CreateCollectionUseCase>((ref) {
  final repository = ref.watch(collectionRepositoryProvider);
  return CreateCollectionUseCase(repository);
});

final getCollectionUseCaseProvider = Provider<GetCollectionUseCase>((ref) {
  final repository = ref.watch(collectionRepositoryProvider);
  return GetCollectionUseCase(repository);
});

final updateCollectionUseCaseProvider =
    Provider<UpdateCollectionUseCase>((ref) {
  final repository = ref.watch(collectionRepositoryProvider);
  return UpdateCollectionUseCase(repository);
});

final deleteCollectionUseCaseProvider =
    Provider<DeleteCollectionUseCase>((ref) {
  final repository = ref.watch(collectionRepositoryProvider);
  return DeleteCollectionUseCase(repository);
});

final getPageCollectionsUseCaseProvider =
    Provider<GetPageCollectionsUseCase>((ref) {
  final repository = ref.watch(collectionRepositoryProvider);
  return GetPageCollectionsUseCase(repository);
});

final assignCollectionToPageUseCaseProvider =
    Provider<AssignCollectionToPageUseCase>((ref) {
  final repository = ref.watch(collectionRepositoryProvider);
  return AssignCollectionToPageUseCase(repository);
});

final removeCollectionFromPageUseCaseProvider =
    Provider<RemoveCollectionFromPageUseCase>((ref) {
  final repository = ref.watch(collectionRepositoryProvider);
  return RemoveCollectionFromPageUseCase(repository);
});

final setPageCollectionsUseCaseProvider =
    Provider<SetPageCollectionsUseCase>((ref) {
  final repository = ref.watch(collectionRepositoryProvider);
  return SetPageCollectionsUseCase(repository);
});

final collectionsFutureProvider = FutureProvider<List<Collection>>((ref) async {
  final repository = ref.watch(collectionRepositoryProvider);
  final result = await repository.getAllCollections();
  return result.fold<List<Collection>>(
    (collections) => collections,
    (failure) => throw Exception(failure.message),
  );
});

final pageCollectionsFutureProvider =
    FutureProvider.family<List<Collection>, String>((ref, pageId) async {
  final getPageCollections = ref.watch(getPageCollectionsUseCaseProvider);
  final result = await getPageCollections(pageId);
  return result.fold<List<Collection>>(
    (collections) => collections,
    (failure) => throw Exception(failure.message),
  );
});

/// Maps each active list/collection ID to the active (non-deleted, non-archived,
/// non-template) notes inside it, ordered by creation time ascending.
final listPagesMapProvider =
    FutureProvider<Map<String, List<entity.Page>>>((ref) async {
  final collections = await ref.watch(collectionsFutureProvider.future);
  final pages = await ref.watch(allPagesProvider.future);
  final db = ref.watch(appDatabaseProvider);

  final links = await db.select(db.pageCollections).get();
  final pageById = <String, entity.Page>{for (final p in pages) p.id: p};
  final map = <String, List<entity.Page>>{
    for (final collection in collections) collection.id: <entity.Page>[],
  };

  for (final link in links) {
    final list = map[link.collectionId];
    final page = pageById[link.pageId];
    if (list != null && page != null) {
      list.add(page);
    }
  }

  for (final list in map.values) {
    list.sort((a, b) {
      final cmp = a.createdAt.compareTo(b.createdAt);
      if (cmp != 0) return cmp;
      return a.id.compareTo(b.id);
    });
  }

  return map;
});

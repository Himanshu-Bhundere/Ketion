import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../core/database/app_database.dart';
import '../../../auth/presentation/providers/auth_providers.dart';
import '../../../blocks/presentation/providers/block_providers.dart';
import '../../../media/data/repositories/attachment_repository_impl.dart';
import '../../../media/presentation/providers/attachment_provider.dart';
import '../../../pages/presentation/providers/page_providers.dart';
import '../../../settings/presentation/providers/settings_providers.dart';
import '../../data/services/publish_api_client.dart';
import '../../data/services/publish_config_service.dart';
import '../../data/services/publish_drive_helper.dart';
import '../../data/services/publish_service.dart';
import '../../domain/models/publish_models.dart';

final publishConfigServiceProvider = Provider<PublishConfigService>((ref) {
  return const PublishConfigService();
});

final publishConfigProvider = FutureProvider<PublishConfig>((ref) {
  return ref.watch(publishConfigServiceProvider).loadConfig();
});

final publishApiClientProvider = Provider<PublishApiClient>((ref) {
  final client = PublishApiClient();
  ref.onDispose(client.dispose);
  return client;
});

final publishDriveHelperProvider = Provider<PublishDriveHelper>((ref) {
  return PublishDriveHelper(ref.watch(authServiceProvider));
});

final publishServiceProvider = Provider<PublishService>((ref) {
  return PublishService(
    db: ref.watch(appDatabaseProvider),
    pageRepository: ref.watch(pageRepositoryProvider),
    blockRepository: ref.watch(blockRepositoryProvider),
    attachmentRepository: ref.watch(attachmentRepositoryProvider),
    settingsRepository: ref.watch(settingsRepositoryProvider),
    configService: ref.watch(publishConfigServiceProvider),
    apiClient: ref.watch(publishApiClientProvider),
    driveHelper: ref.watch(publishDriveHelperProvider),
  );
});

final isPagePublishingProvider =
    StateProvider.family<bool, String>((ref, pageId) => false);

final publishControllerProvider = Provider<PublishController>((ref) {
  final controller = PublishController(ref);
  ref.onDispose(controller.dispose);
  return controller;
});

class PublishController {
  final Ref _ref;
  final Map<String, Timer> _debounceTimers = {};
  final Set<String> _inFlightPages = {};
  final Set<String> _queuedAutoUpdatePages = {};

  PublishController(this._ref);

  void _invalidatePageProviders(String pageId) {
    _ref.invalidate(pageProvider(pageId));
    _ref.invalidate(allPagesProvider);
    _ref.invalidate(recentPagesProvider);
    _ref.invalidate(favoritePagesProvider);
  }

  void _updateTransferBanner(String id, String label, double? progress) {
    final notifier = _ref.read(activeAttachmentUploadsProvider.notifier);
    final current = Map<String, ActiveAttachmentUpload>.from(
      _ref.read(activeAttachmentUploadsProvider),
    );
    if (progress == null) {
      current.remove('publish:$id');
    } else {
      current['publish:$id'] = ActiveAttachmentUpload(
        id: 'publish:$id',
        label: label,
        progress: progress,
      );
    }
    notifier.state = current;
  }

  Future<PublishedPageResult> publishOrUpdate(String pageId) async {
    _debounceTimers.remove(pageId)?.cancel();
    _ref.read(isPagePublishingProvider(pageId).notifier).state = true;
    _inFlightPages.add(pageId);
    try {
      final result = await _ref.read(publishServiceProvider).publishPage(
            pageId,
            onTransferProgress: _updateTransferBanner,
          );
      _invalidatePageProviders(pageId);
      return result;
    } finally {
      _inFlightPages.remove(pageId);
      _ref.read(isPagePublishingProvider(pageId).notifier).state = false;
      if (_queuedAutoUpdatePages.remove(pageId)) {
        scheduleAutoUpdate(pageId);
      }
    }
  }

  Future<void> unpublish(String pageId) async {
    _debounceTimers.remove(pageId)?.cancel();
    _queuedAutoUpdatePages.remove(pageId);
    _ref.read(isPagePublishingProvider(pageId).notifier).state = true;
    try {
      await _ref.read(publishServiceProvider).unpublishPage(pageId);
      _invalidatePageProviders(pageId);
    } finally {
      _ref.read(isPagePublishingProvider(pageId).notifier).state = false;
    }
  }

  /// Schedules a silent debounced republish when an already-published note is edited.
  void scheduleAutoUpdate(String pageId) {
    _debounceTimers.remove(pageId)?.cancel();
    _debounceTimers[pageId] = Timer(const Duration(seconds: 3), () {
      _debounceTimers.remove(pageId);
      unawaited(_runSilentAutoUpdate(pageId));
    });
  }

  /// Immediately runs any pending auto-update (e.g., on editor exit).
  void flushAutoUpdate(String pageId) {
    final pending = _debounceTimers.remove(pageId);
    if (pending != null) {
      pending.cancel();
      unawaited(_runSilentAutoUpdate(pageId));
    }
  }

  Future<void> _runSilentAutoUpdate(String pageId) async {
    try {
      final config = await _ref.read(publishConfigServiceProvider).loadConfig();
      if (!config.isConfigured || !config.autoUpdate) return;

      final page = await _ref.read(pageProvider(pageId).future);
      if (page == null ||
          page.deleted ||
          page.publishedSlug == null ||
          page.publishedSlug!.isEmpty) {
        return;
      }

      if (_inFlightPages.contains(pageId)) {
        _queuedAutoUpdatePages.add(pageId);
        return;
      }

      _inFlightPages.add(pageId);
      try {
        await _ref.read(publishServiceProvider).publishPage(pageId);
        _invalidatePageProviders(pageId);
      } finally {
        _inFlightPages.remove(pageId);
        if (_queuedAutoUpdatePages.remove(pageId)) {
          scheduleAutoUpdate(pageId);
        }
      }
    } catch (e) {
      debugPrint('Ketion auto-update publish skipped for $pageId: $e');
    }
  }

  void dispose() {
    for (final timer in _debounceTimers.values) {
      timer.cancel();
    }
    _debounceTimers.clear();
  }
}

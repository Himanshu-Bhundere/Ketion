import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:ketion/core/services/background_sync_scheduler_factory.dart';
import '../../../media/data/repositories/attachment_repository_impl.dart';
import '../../domain/models/app_settings_model.dart';
import 'settings_providers.dart';
import 'package:path_provider/path_provider.dart';

class SettingsNotifier extends AsyncNotifier<AppSettingsModel> {
  @override
  Future<AppSettingsModel> build() async {
    return ref.watch(settingsRepositoryProvider).getSettings();
  }

  Future<void> updateThemeMode(String mode) async {
    final current = state.value;
    if (current == null) return;

    final updated = current.copyWith(themeMode: mode);
    state = AsyncData(updated);
    await ref.read(settingsRepositoryProvider).updateSettings(updated);
  }

  Future<void> updateAccentColor(AccentColor color) async {
    final current = state.value;
    if (current == null) return;

    final updated = current.copyWith(accentColor: color);
    state = AsyncData(updated);
    await ref.read(settingsRepositoryProvider).updateSettings(updated);
  }

  Future<void> updateFontSize(FontSizePreference size) async {
    final current = state.value;
    if (current == null) return;

    final updated = current.copyWith(fontSize: size);
    state = AsyncData(updated);
    await ref.read(settingsRepositoryProvider).updateSettings(updated);
  }

  Future<void> updateEditorAppearance(EditorAppearance appearance) async {
    final current = state.value;
    if (current == null) return;

    final updated = current.copyWith(editorAppearance: appearance);
    state = AsyncData(updated);
    await ref.read(settingsRepositoryProvider).updateSettings(updated);
  }

  Future<void> toggleAssistiveBall(bool enabled) async {
    final current = state.value ?? await future;

    final updated = current.copyWith(assistiveBallEnabled: enabled);
    state = AsyncData(updated);
    await ref.read(settingsRepositoryProvider).updateSettings(updated);
  }

  Future<void> updateAssistiveBallPosition(double x, double y) async {
    final current = state.value ?? await future;

    final updated = current.copyWith(
      assistiveBallNormalizedX: x,
      assistiveBallNormalizedY: y,
    );
    state = AsyncData(updated);
    await ref.read(settingsRepositoryProvider).updateSettings(updated);
  }

  Future<void> updateToolbarSymbolOrder(List<String> order) async {
    final current = state.value ?? await future;
    final updated = current.copyWith(toolbarSymbolOrder: order);
    state = AsyncData(updated);
    await ref.read(settingsRepositoryProvider).updateSettings(updated);
  }

  Future<void> applySyncSchedule(
    String frequency, {
    required bool autoSync,
  }) async {
    final scheduler = getBackgroundSyncScheduler();
    if (!autoSync || frequency == 'Manual') {
      await scheduler.cancelSync();
      return;
    }

    Duration syncDuration = const Duration(minutes: 15);
    switch (frequency) {
      case '30 minutes':
        syncDuration = const Duration(minutes: 30);
        break;
      case '1 hour':
        syncDuration = const Duration(hours: 1);
        break;
      case 'Daily':
        syncDuration = const Duration(hours: 24);
        break;
      default:
        syncDuration = const Duration(minutes: 15);
    }

    await scheduler.schedulePeriodicSync(frequency: syncDuration);
  }

  Future<void> updateAutoSync(bool enabled) async {
    final current = state.value ?? await future;

    final updated = current.copyWith(autoSync: enabled);
    state = AsyncData(updated);
    await ref.read(settingsRepositoryProvider).updateSettings(updated);
    await applySyncSchedule(updated.syncFrequency, autoSync: enabled);
  }

  Future<void> updateSyncFrequency(String frequency) async {
    final current = state.value ?? await future;

    final updated = current.copyWith(syncFrequency: frequency);
    state = AsyncData(updated);
    await ref.read(settingsRepositoryProvider).updateSettings(updated);

    await applySyncSchedule(frequency, autoSync: updated.autoSync);
  }

  Future<void> clearCache() async {
    final current = state.value;
    if (current == null) return;

    try {
      final tempDir = await getTemporaryDirectory();
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
        tempDir.createSync();
      }
    } catch (e) {
      // Ignore cache clearing errors
    }

    try {
      await ref.read(attachmentRepositoryProvider).garbageCollectOrphanedFiles();
    } catch (_) {}

    final updated = current.copyWith(lastCleanup: DateTime.now());
    state = AsyncData(updated);
    await ref.read(settingsRepositoryProvider).updateSettings(updated);
  }
}

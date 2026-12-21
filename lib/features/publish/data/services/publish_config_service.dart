import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import '../../../../core/config/env_config.dart';
import '../../domain/models/publish_models.dart';

class PublishConfigService {
  final FlutterSecureStorage _storage;

  static const _keyServerUrl = 'ketion_publish_server_url';
  static const _keyApiKey = 'ketion_publish_api_key';
  static const _keyFallbackPercent = 'ketion_publish_drive_fallback_percent';
  static const _keyFallbackFileMb = 'ketion_publish_drive_fallback_file_mb';
  static const _keyAutoUpdate = 'ketion_publish_auto_update';

  const PublishConfigService([
    this._storage = const FlutterSecureStorage(),
  ]);

  Future<PublishConfig> loadConfig() async {
    final serverUrl = await _storage.read(key: _keyServerUrl);
    final apiKey = await _storage.read(key: _keyApiKey);
    final fallbackPercentRaw = await _storage.read(key: _keyFallbackPercent);
    final fallbackFileMbRaw = await _storage.read(key: _keyFallbackFileMb);
    final autoUpdateRaw = await _storage.read(key: _keyAutoUpdate);

    final resolvedUrl = (serverUrl != null && serverUrl.trim().isNotEmpty)
        ? serverUrl.trim()
        : (EnvConfig.publishServerUrl.trim().isNotEmpty
            ? EnvConfig.publishServerUrl.trim()
            : PublishConfig.defaultServerUrl);
    final resolvedApiKey = (apiKey != null && apiKey.trim().isNotEmpty)
        ? apiKey.trim()
        : EnvConfig.publishApiKey.trim();

    return PublishConfig(
      serverUrl: resolvedUrl,
      apiKey: resolvedApiKey,
      driveFallbackPercent: (int.tryParse(fallbackPercentRaw ?? '') ??
              PublishConfig.defaultDriveFallbackPercent)
          .clamp(50, 95),
      driveFallbackFileMb: (int.tryParse(fallbackFileMbRaw ?? '') ??
              PublishConfig.defaultDriveFallbackFileMb)
          .clamp(10, 102400),
      autoUpdate: autoUpdateRaw == null ? true : autoUpdateRaw == 'true',
    );
  }

  Future<void> saveConfig(PublishConfig config) async {
    await _storage.write(
      key: _keyServerUrl,
      value: config.normalizedServerUrl,
    );
    await _storage.write(
      key: _keyApiKey,
      value: config.apiKey.trim(),
    );
    await _storage.write(
      key: _keyFallbackPercent,
      value: config.driveFallbackPercent.clamp(50, 95).toString(),
    );
    await _storage.write(
      key: _keyFallbackFileMb,
      value: config.driveFallbackFileMb.clamp(10, 102400).toString(),
    );
    await _storage.write(
      key: _keyAutoUpdate,
      value: config.autoUpdate.toString(),
    );
  }
}

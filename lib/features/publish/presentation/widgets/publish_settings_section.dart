import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../core/config/env_config.dart';
import '../../domain/models/publish_models.dart';
import '../providers/publish_providers.dart';

class PublishSettingsSection extends ConsumerStatefulWidget {
  const PublishSettingsSection({super.key});

  @override
  ConsumerState<PublishSettingsSection> createState() =>
      _PublishSettingsSectionState();
}

class _PublishSettingsSectionState
    extends ConsumerState<PublishSettingsSection> {
  final TextEditingController _urlController = TextEditingController();
  final TextEditingController _keyController = TextEditingController();
  final TextEditingController _fileMbController = TextEditingController();

  bool _obscureKey = true;
  bool _loaded = false;
  bool _autoUpdate = true;
  int _fallbackPercent = PublishConfig.defaultDriveFallbackPercent;
  bool _testing = false;
  PublishQuota? _quota;
  String? _statusMessage;
  bool _isError = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final config = await ref.read(publishConfigServiceProvider).loadConfig();
    if (!mounted) return;
    setState(() {
      _urlController.text = config.serverUrl;
      _keyController.text = config.apiKey;
      _fileMbController.text = config.driveFallbackFileMb.toString();
      _fallbackPercent = config.driveFallbackPercent;
      _autoUpdate = config.autoUpdate;
      _loaded = true;
    });
  }

  @override
  void dispose() {
    _urlController.dispose();
    _keyController.dispose();
    _fileMbController.dispose();
    super.dispose();
  }

  PublishConfig _currentDraft() {
    final parsedMb = int.tryParse(_fileMbController.text.trim()) ??
        PublishConfig.defaultDriveFallbackFileMb;
    return PublishConfig(
      serverUrl: _urlController.text.trim(),
      apiKey: _keyController.text.trim(),
      driveFallbackPercent: _fallbackPercent,
      driveFallbackFileMb: parsedMb.clamp(10, 102400),
      autoUpdate: _autoUpdate,
    );
  }

  Future<void> _save({bool showMessage = true}) async {
    final config = _currentDraft();
    await ref.read(publishConfigServiceProvider).saveConfig(config);
    ref.invalidate(publishConfigProvider);
    if (showMessage && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Web publishing settings saved.')),
      );
    }
  }

  Future<void> _testConnection() async {
    setState(() {
      _testing = true;
      _statusMessage = null;
      _isError = false;
    });
    try {
      await _save(showMessage: false);
      final config = _currentDraft();
      if (!config.isConfigured) {
        throw StateError('Enter both Server URL and API Key.');
      }
      final quota = await ref.read(publishApiClientProvider).getQuota(config);
      if (!mounted) return;
      setState(() {
        _quota = quota;
        _statusMessage =
            'Connected • ${quota.pageCount} published, ${quota.formatUsed()} / ${quota.formatLimit()} (${quota.percentUsed.toStringAsFixed(1)}%)';
        _isError = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _quota = null;
        _statusMessage = '$e';
        _isError = true;
      });
    } finally {
      if (mounted) {
        setState(() => _testing = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Padding(
          padding: EdgeInsets.all(16.0),
          child: Text(
            'Web Publishing (Oracle Server)',
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.bold,
              color: Colors.grey,
            ),
          ),
        ),
        if (!_loaded)
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: LinearProgressIndicator(),
          )
        else ...[
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
            child: TextField(
              controller: _urlController,
              decoration: const InputDecoration(
                labelText: 'Server URL',
                hintText: 'https://ketion-pages.duckdns.org',
                border: OutlineInputBorder(),
                isDense: true,
              ),
              keyboardType: TextInputType.url,
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
            child: TextField(
              controller: _keyController,
              obscureText: _obscureKey,
              decoration: InputDecoration(
                labelText: 'Publish API Key',
                hintText: 'Stored securely on this device',
                helperText: EnvConfig.publishApiKey.isNotEmpty
                    ? 'Pre-configured from build (override here if needed)'
                    : null,
                border: const OutlineInputBorder(),
                isDense: true,
                suffixIcon: IconButton(
                  icon: Icon(
                    _obscureKey ? Icons.visibility : Icons.visibility_off,
                  ),
                  onPressed: () {
                    setState(() => _obscureKey = !_obscureKey);
                  },
                ),
              ),
            ),
          ),
          SwitchListTile(
            secondary: const Icon(Icons.sync_alt),
            title: const Text('Auto-update published pages'),
            subtitle: const Text(
              'Automatically update online link shortly after edits',
            ),
            value: _autoUpdate,
            onChanged: (val) {
              setState(() => _autoUpdate = val);
              _save(showMessage: false);
            },
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Google Drive fallback at $_fallbackPercent% Oracle storage used',
                  style: theme.textTheme.bodyMedium,
                ),
                Slider(
                  value: _fallbackPercent.toDouble(),
                  min: 50,
                  max: 95,
                  divisions: 9,
                  label: '$_fallbackPercent%',
                  onChanged: (v) {
                    setState(() => _fallbackPercent = v.round());
                  },
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
            child: TextField(
              controller: _fileMbController,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(
                labelText: 'Fallback to Google Drive for files larger than (MB)',
                helperText: 'Default: 1024 MB (1 GB)',
                border: OutlineInputBorder(),
                isDense: true,
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton(
                  onPressed: () => _save(),
                  child: const Text('Save'),
                ),
                OutlinedButton.icon(
                  onPressed: _testing ? null : _testConnection,
                  icon: _testing
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.network_check, size: 18),
                  label: const Text('Test & Check Storage'),
                ),
              ],
            ),
          ),
          if (_quota != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              child: LinearProgressIndicator(
                value: (_quota!.percentUsed / 100).clamp(0.0, 1.0),
                minHeight: 6,
                borderRadius: BorderRadius.circular(3),
              ),
            ),
          if (_statusMessage != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              child: Text(
                _statusMessage!,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: _isError
                      ? theme.colorScheme.error
                      : theme.colorScheme.primary,
                ),
              ),
            ),
        ],
      ],
    );
  }
}

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../providers/settings_providers.dart';
import '../../domain/models/app_settings_model.dart';
import '../../../sync/presentation/providers/sync_providers.dart';
import 'package:go_router/go_router.dart';
import '../../../assistive_ball/presentation/providers/assistive_ball_provider.dart';

class SettingsPage extends ConsumerWidget {
  final bool scrollToSync;

  const SettingsPage({super.key, this.scrollToSync = false});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ballState = ref.watch(assistiveBallProvider);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Settings'),
        leading: IconButton(
          icon: const Icon(Icons.arrow_back),
          onPressed: () => context.pop(),
        ),
      ),
      body: ref.watch(appSettingsProvider).when(
            data: (settings) {
              return ListView(
                children: [
                  const Padding(
                    padding: EdgeInsets.all(16.0),
                    child: Text(
                      'Appearance',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.bold,
                        color: Colors.grey,
                      ),
                    ),
                  ),
                  ListTile(
                    leading: const Icon(Icons.brightness_medium),
                    title: const Text('Theme'),
                    trailing: DropdownButton<String>(
                      value: settings.themeMode,
                      onChanged: (String? newValue) {
                        if (newValue != null) {
                          ref
                              .read(appSettingsProvider.notifier)
                              .updateThemeMode(newValue);
                        }
                      },
                      items: <String>['System', 'Light', 'Dark']
                          .map<DropdownMenuItem<String>>((String value) {
                        return DropdownMenuItem<String>(
                          value: value,
                          child: Text(value),
                        );
                      }).toList(),
                    ),
                  ),
                  ListTile(
                    leading: const Icon(Icons.color_lens),
                    title: const Text('Accent Color'),
                    trailing: DropdownButton<AccentColor>(
                      value: settings.accentColor,
                      onChanged: (AccentColor? newValue) {
                        if (newValue != null) {
                          ref
                              .read(appSettingsProvider.notifier)
                              .updateAccentColor(newValue);
                        }
                      },
                      items: AccentColor.values
                          .map<DropdownMenuItem<AccentColor>>(
                              (AccentColor value) {
                        return DropdownMenuItem<AccentColor>(
                          value: value,
                          child: Text(
                            value.name[0].toUpperCase() +
                                value.name.substring(1),
                          ),
                        );
                      }).toList(),
                    ),
                  ),
                  ListTile(
                    leading: const Icon(Icons.text_fields),
                    title: const Text('Typography'),
                    trailing: DropdownButton<FontSizePreference>(
                      value: settings.fontSize,
                      onChanged: (FontSizePreference? newValue) {
                        if (newValue != null) {
                          ref
                              .read(appSettingsProvider.notifier)
                              .updateFontSize(newValue);
                        }
                      },
                      items: FontSizePreference.values
                          .map<DropdownMenuItem<FontSizePreference>>(
                              (FontSizePreference value) {
                        return DropdownMenuItem<FontSizePreference>(
                          value: value,
                          child: Text(
                            value.name[0].toUpperCase() +
                                value.name.substring(1),
                          ),
                        );
                      }).toList(),
                    ),
                  ),
                  ListTile(
                    leading: const Icon(Icons.view_agenda),
                    title: const Text('Editor Appearance'),
                    trailing: DropdownButton<EditorAppearance>(
                      value: settings.editorAppearance,
                      onChanged: (EditorAppearance? newValue) {
                        if (newValue != null) {
                          ref
                              .read(appSettingsProvider.notifier)
                              .updateEditorAppearance(newValue);
                        }
                      },
                      items: EditorAppearance.values
                          .map<DropdownMenuItem<EditorAppearance>>(
                              (EditorAppearance value) {
                        return DropdownMenuItem<EditorAppearance>(
                          value: value,
                          child: Text(
                            value.name[0].toUpperCase() +
                                value.name.substring(1),
                          ),
                        );
                      }).toList(),
                    ),
                  ),
                  const Divider(),
                  const Padding(
                    padding: EdgeInsets.all(16.0),
                    child: Text(
                      'Accessibility',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.bold,
                        color: Colors.grey,
                      ),
                    ),
                  ),
                  SwitchListTile(
                    secondary: const Icon(Icons.contrast),
                    title: const Text('High Contrast'),
                    value: settings.highContrast,
                    onChanged: (bool value) {
                      ref
                          .read(appSettingsProvider.notifier)
                          .updateHighContrast(value);
                    },
                  ),
                  SwitchListTile(
                    secondary: const Icon(Icons.animation),
                    title: const Text('Reduced Motion'),
                    value: settings.reducedMotion,
                    onChanged: (bool value) {
                      ref
                          .read(appSettingsProvider.notifier)
                          .updateReducedMotion(value);
                    },
                  ),
                  const Divider(),
                  const Padding(
                    padding: EdgeInsets.all(16.0),
                    child: Text(
                      'Assistive Ball',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.bold,
                        color: Colors.grey,
                      ),
                    ),
                  ),
                  SwitchListTile(
                    secondary: const Icon(Icons.touch_app),
                    title: const Text('Assistive Ball'),
                    subtitle: Text(
                      Theme.of(context).platform == TargetPlatform.iOS
                          ? 'In-app floating shortcut for quick note capture and review (system-wide overlays outside app are not permitted by iOS)'
                          : 'Floating shortcut for quick note capture and review',
                    ),
                    value: settings.assistiveBallEnabled && ballState.isEnabled,
                    onChanged: (bool value) {
                      ref
                          .read(assistiveBallProvider.notifier)
                          .setEnabled(value);
                    },
                  ),
                  const Divider(),
                  const Padding(
                    padding: EdgeInsets.all(16.0),
                    child: Text(
                      'Storage & Cache',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.bold,
                        color: Colors.grey,
                      ),
                    ),
                  ),
                  ListTile(
                    leading: const Icon(Icons.cleaning_services),
                    title: const Text('Clear Cache'),
                    subtitle: Text(
                      settings.lastCleanup != null
                          ? 'Last cleaned: ${settings.lastCleanup.toString().split('.')[0]}'
                          : 'Clear temporary files and image cache',
                    ),
                    onTap: () async {
                      await ref.read(appSettingsProvider.notifier).clearCache();
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text('Cache cleared successfully'),
                          ),
                        );
                      }
                    },
                  ),
                  const Divider(),
                  const Padding(
                    padding: EdgeInsets.all(16.0),
                    child: Text(
                      'Data & Backup',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.bold,
                        color: Colors.grey,
                      ),
                    ),
                  ),
                  ListTile(
                    leading: const Icon(Icons.backup),
                    title: const Text('Export Backup (ZIP)'),
                    subtitle:
                        const Text('Export database and attachments locally'),
                    onTap: () async {
                      try {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text('Preparing backup...')),
                        );
                        final exported = await ref
                            .read(backupServiceProvider)
                            .exportBackup();
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).hideCurrentSnackBar();
                          if (exported) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text('Backup exported successfully.'),
                              ),
                            );
                          }
                        }
                      } catch (e) {
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(content: Text('Backup failed: $e')),
                          );
                        }
                      }
                    },
                  ),
                  ListTile(
                    leading: const Icon(Icons.restore),
                    title: const Text('Restore Backup (ZIP)'),
                    subtitle: const Text(
                      'Restore database and attachments from a local file',
                    ),
                    onTap: () async {
                      try {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text('Select backup file...'),
                          ),
                        );
                        final restored = await ref
                            .read(backupServiceProvider)
                            .restoreBackup();
                        if (!restored) {
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).hideCurrentSnackBar();
                          }
                          return;
                        }
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).hideCurrentSnackBar();
                          await showDialog<void>(
                            context: context,
                            barrierDismissible: false,
                            builder: (context) => AlertDialog(
                              title: const Text('Restore Successful'),
                              content: const Text(
                                'The backup has been restored. Please restart the app completely to load the restored database.',
                              ),
                              actions: [
                                TextButton(
                                  onPressed: () => context.pop(),
                                  child: const Text('OK'),
                                ),
                              ],
                            ),
                          );
                        }
                      } catch (e) {
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(content: Text('Restore failed: $e')),
                          );
                        }
                      }
                    },
                  ),
                  const Divider(),
                  const Padding(
                    padding: EdgeInsets.all(16.0),
                    child: Text(
                      'Google Drive Sync',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.bold,
                        color: Colors.grey,
                      ),
                    ),
                  ),
                  ListTile(
                    leading: const Icon(Icons.timer),
                    title: const Text('Sync Frequency'),
                    trailing: DropdownButton<String>(
                      value: settings.syncFrequency,
                      onChanged: (String? newValue) {
                        if (newValue != null) {
                          ref
                              .read(appSettingsProvider.notifier)
                              .updateSyncFrequency(newValue);
                        }
                      },
                      items: <String>[
                        'Manual',
                        '15 minutes',
                        '30 minutes',
                        '1 hour',
                        'Daily',
                      ].map<DropdownMenuItem<String>>((String value) {
                        return DropdownMenuItem<String>(
                          value: value,
                          child: Text(value),
                        );
                      }).toList(),
                    ),
                  ),
                  ListTile(
                    leading: const Icon(Icons.sync),
                    title: const Text('Sync Now'),
                    subtitle: const Text('Manually trigger Google Drive sync'),
                    onTap: () async {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text('Syncing...')),
                      );
                      try {
                        await ref.read(syncNowUseCaseProvider)();
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: Text('Sync completed successfully'),
                            ),
                          );
                        }
                      } catch (e) {
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(content: Text('Sync failed: $e')),
                          );
                        }
                      }
                    },
                  ),
                ],
              );
            },
            loading: () => const Center(child: CircularProgressIndicator()),
            error: (e, st) => Center(child: Text('Error loading settings: $e')),
          ),
    );
  }
}

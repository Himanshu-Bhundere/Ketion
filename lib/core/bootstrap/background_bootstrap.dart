import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:workmanager/workmanager.dart';
import 'package:ketion/core/config/env_config.dart';
import 'package:ketion/core/utils/logger.dart';
import 'package:ketion/core/utils/result.dart';
import 'package:ketion/features/auth/presentation/providers/auth_providers.dart';
import 'package:ketion/features/sync/presentation/providers/sync_providers.dart';

@pragma('vm:entry-point')
void callbackDispatcher() {
  Workmanager().executeTask((task, inputData) async {
    WidgetsFlutterBinding.ensureInitialized();
    EnvConfig.init(environment: 'prod', isProduction: true);
    final container = ProviderContainer();

    try {
      final isSignedIn = await container.read(authServiceProvider).isSignedIn();
      if (!isSignedIn) {
        // Nothing to retry until the user signs in.
        return true;
      }

      final res = await container.read(syncNowUseCaseProvider)();
      return res is Success;
    } catch (e) {
      appLogger.e('Background sync failed: $e');
      return false;
    } finally {
      container.dispose();
    }
  });
}

class BackgroundBootstrap {
  static Future<void> initialize() async {
    if (kIsWeb ||
        (defaultTargetPlatform != TargetPlatform.android &&
            defaultTargetPlatform != TargetPlatform.iOS)) {
      return;
    }

    await Workmanager().initialize(
      callbackDispatcher,
    );
  }
}

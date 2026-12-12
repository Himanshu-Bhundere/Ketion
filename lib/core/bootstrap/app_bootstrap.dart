import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:video_player_win/video_player_win.dart';
import 'package:ketion/core/config/env_config.dart';
import 'package:ketion/core/security/secure_token_storage.dart';
import 'package:ketion/core/utils/logger.dart';
import 'package:ketion/core/bootstrap/background_bootstrap.dart';
import 'package:ketion/core/bootstrap/notification_bootstrap.dart';

class AppBootstrap {
  static Future<void> initialize() async {
    WidgetsFlutterBinding.ensureInitialized();

    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.windows) {
      WindowsVideoPlayer.registerWith();
    }

    EnvConfig.init(environment: 'dev', isProduction: false);
    appLogger.i(
      'Starting Ketion App in ${EnvConfig.instance.environment} environment.',
    );

    try {
      await SecureTokenStorage().clearStaleAuthOnFreshIosInstall();
    } catch (error, stackTrace) {
      appLogger.e('Failed to verify fresh iOS install state: $error');
      debugPrintStack(stackTrace: stackTrace);
    }

    await BackgroundBootstrap.initialize();
    try {
      await NotificationBootstrap.initialize();
    } catch (error, stackTrace) {
      appLogger.e('NotificationBootstrap initialization failed: $error');
      debugPrintStack(stackTrace: stackTrace);
    }
  }
}

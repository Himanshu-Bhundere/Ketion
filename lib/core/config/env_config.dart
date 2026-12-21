/// Environment configuration wrapper to manage Dev/Prod variables.
class EnvConfig {
  static late final EnvConfig _instance;

  final String environment;
  final bool isProduction;

  /// Optional Google OAuth credentials supplied at build/run time via `--dart-define`.
  /// All platform OAuth clients MUST belong to the same Google Cloud Project
  /// so `drive.file` grants access to the same Ketion folder across devices.
  static const String googleDesktopClientId = String.fromEnvironment(
    'GOOGLE_DESKTOP_CLIENT_ID',
  );
  static const String googleDesktopClientSecret = String.fromEnvironment(
    'GOOGLE_DESKTOP_CLIENT_SECRET',
  );
  static const String googleIosClientId = String.fromEnvironment(
    'GOOGLE_IOS_CLIENT_ID',
  );
  static const String googleServerClientId = String.fromEnvironment(
    'GOOGLE_SERVER_CLIENT_ID',
  );

  /// Optional self-hosted Ketion publish server credentials supplied at build
  /// time via `--dart-define` (e.g. GitHub Actions Secrets).
  static const String publishServerUrl = String.fromEnvironment(
    'PUBLISH_SERVER_URL',
  );
  static const String publishApiKey = String.fromEnvironment(
    'PUBLISH_API_KEY',
  );

  const EnvConfig._({
    required this.environment,
    required this.isProduction,
  });

  /// Initializes the environment configuration.
  /// Typically called before `runApp`.
  static void init({
    String environment = 'dev',
    bool isProduction = false,
  }) {
    _instance = EnvConfig._(
      environment: environment,
      isProduction: isProduction,
    );
  }

  /// Accesses the global [EnvConfig] instance.
  static EnvConfig get instance => _instance;
}

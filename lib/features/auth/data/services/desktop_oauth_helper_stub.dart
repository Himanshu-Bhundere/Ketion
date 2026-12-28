import 'package:ketion/core/errors/failures.dart';
import 'package:ketion/core/utils/result.dart';

class DesktopOAuthTokens {
  final String accessToken;
  final String? refreshToken;
  final DateTime expiryUtc;
  final String? accountEmail;

  const DesktopOAuthTokens({
    required this.accessToken,
    this.refreshToken,
    required this.expiryUtc,
    this.accountEmail,
  });
}

class DesktopOAuthHelper {
  static Future<Result<DesktopOAuthTokens>> signInWithLoopback({
    required List<String> scopes,
  }) async {
    return const Error(
      SyncFailure('Desktop Google OAuth is not supported on this platform.'),
    );
  }

  static Future<Result<DesktopOAuthTokens>> refreshAccessToken({
    required String refreshToken,
    required List<String> scopes,
    String? existingEmail,
  }) async {
    return const Error(
      SyncFailure('Desktop Google OAuth is not supported on this platform.'),
    );
  }
}

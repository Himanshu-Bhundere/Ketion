import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:ketion/core/config/env_config.dart';
import 'package:ketion/core/utils/result.dart';
import 'package:ketion/core/errors/failures.dart';
import 'ios_install_marker_stub.dart'
    if (dart.library.io) 'ios_install_marker_io.dart';

class SecureTokenStorage {
  static const _storage = FlutterSecureStorage();
  static const _installMarkerFileName = '.ketion_install_initialized';

  static const _keyAccessToken = 'google_access_token';
  static const _keyRefreshToken = 'google_refresh_token';
  static const _keyExpiry = 'google_token_expiry';
  static const _keyAccountEmail = 'google_account_email';

  /// On iOS, Keychain entries (used by both `flutter_secure_storage` and
  /// `google_sign_in`) survive uninstall + reinstall/sideload, while the app
  /// sandbox directories are wiped. Detect a fresh install and clear stale
  /// credentials without signing out existing in-place upgrades.
  Future<void> clearStaleAuthOnFreshIosInstall() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.iOS) return;

    final hasExistingInstallData = await hasInstallMarkerOrExistingDatabase(
      _installMarkerFileName,
    );

    if (!hasExistingInstallData) {
      await clearTokens();
      try {
        final googleSignIn = GoogleSignIn(
          clientId: EnvConfig.googleIosClientId.isNotEmpty
              ? EnvConfig.googleIosClientId
              : null,
          serverClientId: EnvConfig.googleServerClientId.isNotEmpty
              ? EnvConfig.googleServerClientId
              : null,
        );
        await googleSignIn.signOut();
      } catch (e) {
        debugPrint('Failed to clear stale GoogleSignIn session on iOS: $e');
      }
    }

    await writeInstallMarker(_installMarkerFileName);
  }

  Future<Result<void>> saveTokens({
    required String accessToken,
    String? refreshToken,
    DateTime? expiry,
    String? accountEmail,
  }) async {
    try {
      await _storage.write(key: _keyAccessToken, value: accessToken);

      if (refreshToken != null) {
        await _storage.write(key: _keyRefreshToken, value: refreshToken);
      }

      if (expiry != null) {
        await _storage.write(
          key: _keyExpiry,
          value: expiry.toUtc().toIso8601String(),
        );
      }

      if (accountEmail != null) {
        await _storage.write(key: _keyAccountEmail, value: accountEmail);
      }

      return const Success(null);
    } catch (e) {
      return Error(UnknownFailure('Failed to securely store tokens: $e'));
    }
  }

  Future<Result<String?>> getAccessToken() async {
    try {
      final token = await _storage.read(key: _keyAccessToken);
      return Success(token);
    } catch (e) {
      return Error(UnknownFailure('Failed to read access token: $e'));
    }
  }

  Future<Result<String?>> getRefreshToken() async {
    try {
      final token = await _storage.read(key: _keyRefreshToken);
      return Success(token);
    } catch (e) {
      return Error(UnknownFailure('Failed to read refresh token: $e'));
    }
  }

  Future<Result<DateTime?>> getTokenExpiry() async {
    try {
      final expiryString = await _storage.read(key: _keyExpiry);
      if (expiryString == null) return const Success(null);
      return Success(DateTime.tryParse(expiryString)?.toUtc());
    } catch (e) {
      return Error(UnknownFailure('Failed to read token expiry: $e'));
    }
  }

  Future<Result<String?>> getAccountEmail() async {
    try {
      final email = await _storage.read(key: _keyAccountEmail);
      return Success(email);
    } catch (e) {
      return Error(UnknownFailure('Failed to read account email: $e'));
    }
  }

  Future<Result<void>> clearTokens() async {
    try {
      await _storage.delete(key: _keyAccessToken);
      await _storage.delete(key: _keyRefreshToken);
      await _storage.delete(key: _keyExpiry);
      await _storage.delete(key: _keyAccountEmail);
      return const Success(null);
    } catch (e) {
      return Error(
        UnknownFailure('Failed to clear securely stored tokens: $e'),
      );
    }
  }
}

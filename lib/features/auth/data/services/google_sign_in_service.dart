import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:ketion/core/config/env_config.dart';
import 'package:ketion/core/errors/failures.dart';
import 'package:ketion/core/utils/result.dart';
import 'package:ketion/features/auth/data/services/desktop_oauth_helper.dart';
import 'package:ketion/features/auth/domain/repositories/auth_repository.dart';
import 'package:ketion/features/auth/domain/services/auth_service.dart';
import 'package:ketion/features/sync/data/utils/drive_constants.dart';

class GoogleSignInService implements AuthService {
  final AuthRepository _authRepository;
  GoogleSignIn? _googleSignIn;
  List<String>? _configuredScopes;

  GoogleSignInService(this._authRepository);

  bool get _useDesktopOAuth =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.windows ||
          defaultTargetPlatform == TargetPlatform.linux);

  List<String> _effectiveScopes(List<String> scopes) =>
      scopes.isEmpty ? DriveConstants.oauthScopes : scopes;

  GoogleSignIn _clientForScopes(List<String> scopes) {
    final effective = _effectiveScopes(scopes);
    if (_googleSignIn != null &&
        listEquals(_configuredScopes, effective)) {
      return _googleSignIn!;
    }

    _configuredScopes = List<String>.from(effective);
    _googleSignIn = GoogleSignIn(
      scopes: effective,
      clientId: !kIsWeb &&
              defaultTargetPlatform == TargetPlatform.iOS &&
              EnvConfig.googleIosClientId.isNotEmpty
          ? EnvConfig.googleIosClientId
          : null,
      serverClientId: EnvConfig.googleServerClientId.isNotEmpty
          ? EnvConfig.googleServerClientId
          : null,
    );
    return _googleSignIn!;
  }

  Failure _mapPlatformSignInError(PlatformException e) {
    final details = '${e.code} ${e.message ?? ''}';
    if (details.contains('10') || e.code == 'sign_in_failed') {
      if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
        return SyncFailure(
          'Google sign-in configuration error on Android (${e.code}). '
          'Verify your OAuth Android client ID, package name (com.example.ketion), '
          'and signing SHA-1 fingerprint in Google Cloud Console.',
          error: e,
          isAuthError: true,
        );
      }
      if (!kIsWeb && defaultTargetPlatform == TargetPlatform.iOS) {
        return SyncFailure(
          'Google sign-in configuration error on iOS (${e.code}). '
          'Verify GIDClientID and the reversed client ID URL scheme in ios/Runner/Info.plist.',
          error: e,
          isAuthError: true,
        );
      }
    }
    if (e.code == 'network_error') {
      return NetworkFailure(
        'Network error during Google sign-in: ${e.message ?? e.code}',
        error: e,
      );
    }
    return SyncFailure(
      'Google sign-in failed: ${e.message ?? e.code}',
      error: e,
      isAuthError: true,
    );
  }

  @override
  Future<Result<String>> signIn(List<String> scopes) async {
    final effectiveScopes = _effectiveScopes(scopes);

    if (_useDesktopOAuth) {
      final desktopResult = await DesktopOAuthHelper.signInWithLoopback(
        scopes: effectiveScopes,
      );
      if (desktopResult is Error<DesktopOAuthTokens>) {
        return Error(desktopResult.failure);
      }
      final tokens = (desktopResult as Success<DesktopOAuthTokens>).value;
      await _authRepository.saveTokens(
        accessToken: tokens.accessToken,
        refreshToken: tokens.refreshToken,
        expiryUtc: tokens.expiryUtc,
        accountEmail: tokens.accountEmail,
      );
      return Success(tokens.accessToken);
    }

    try {
      final googleSignIn = _clientForScopes(effectiveScopes);
      final account = await googleSignIn.signIn();
      if (account == null) {
        return const Error(UnknownFailure('User canceled sign in'));
      }

      // On iOS, google_sign_in already passes `scopes` during signIn(). Calling
      // requestScopes() immediately afterward triggers a duplicate OAuth sheet.
      if (kIsWeb || defaultTargetPlatform != TargetPlatform.iOS) {
        final hasScope = await googleSignIn.requestScopes(effectiveScopes);
        if (!hasScope) {
          return const Error(
            SyncFailure(
              'Google Drive permission was not granted.',
              isAuthError: true,
            ),
          );
        }
      }

      final auth = await account.authentication;
      final accessToken = auth.accessToken;
      if (accessToken == null || accessToken.isEmpty) {
        return const Error(
          SyncFailure(
            'Failed to obtain Google access token.',
            isAuthError: true,
          ),
        );
      }

      await _authRepository.saveTokens(
        accessToken: accessToken,
        expiryUtc: DateTime.now().toUtc().add(const Duration(minutes: 55)),
        accountEmail: account.email,
      );

      return Success(accessToken);
    } on PlatformException catch (e) {
      return Error(_mapPlatformSignInError(e));
    } catch (e) {
      return Error(SyncFailure('Sign in failed: $e', error: e));
    }
  }

  @override
  Future<Result<String>> getAccessToken(
    List<String> scopes, {
    bool forceRefresh = false,
  }) async {
    final effectiveScopes = _effectiveScopes(scopes);
    final storedRes = await _authRepository.getStoredTokens();
    final stored = storedRes.valueOrNull ?? const StoredAuthTokens();

    if (_useDesktopOAuth) {
      if (!forceRefresh &&
          stored.accessToken != null &&
          stored.accessToken!.isNotEmpty &&
          !stored.isExpiredOrExpiringSoon) {
        return Success(stored.accessToken!);
      }

      if (stored.refreshToken == null || stored.refreshToken!.isEmpty) {
        return const Error(
          SyncFailure(
            'Please sign in to Google Drive to sync.',
            isAuthError: true,
          ),
        );
      }

      final refreshedRes = await DesktopOAuthHelper.refreshAccessToken(
        refreshToken: stored.refreshToken!,
        scopes: effectiveScopes,
        existingEmail: stored.accountEmail,
      );
      if (refreshedRes is Error<DesktopOAuthTokens>) {
        if (refreshedRes.failure is SyncFailure &&
            (refreshedRes.failure as SyncFailure).isAuthError) {
          await _authRepository.clearTokens();
        }
        return Error(refreshedRes.failure);
      }

      final refreshed = (refreshedRes as Success<DesktopOAuthTokens>).value;
      await _authRepository.saveTokens(
        accessToken: refreshed.accessToken,
        refreshToken: refreshed.refreshToken ?? stored.refreshToken,
        expiryUtc: refreshed.expiryUtc,
        accountEmail: refreshed.accountEmail ?? stored.accountEmail,
      );
      return Success(refreshed.accessToken);
    }

    try {
      if (!forceRefresh &&
          stored.accessToken != null &&
          stored.accessToken!.isNotEmpty &&
          !stored.isExpiredOrExpiringSoon) {
        return Success(stored.accessToken!);
      }

      final googleSignIn = _clientForScopes(effectiveScopes);
      var account = googleSignIn.currentUser;
      account ??= await googleSignIn.signInSilently(
        reAuthenticate: forceRefresh,
      );

      if (account == null) {
        return const Error(
          SyncFailure(
            'Google sign-in required. Please sign in again.',
            isAuthError: true,
          ),
        );
      }

      if (forceRefresh) {
        await account.clearAuthCache();
      }

      final auth = await account.authentication;
      final accessToken = auth.accessToken;
      if (accessToken == null || accessToken.isEmpty) {
        return const Error(
          SyncFailure(
            'Failed to refresh Google access token.',
            isAuthError: true,
          ),
        );
      }

      await _authRepository.saveTokens(
        accessToken: accessToken,
        expiryUtc: DateTime.now().toUtc().add(const Duration(minutes: 55)),
        accountEmail: account.email,
      );

      return Success(accessToken);
    } on PlatformException catch (e) {
      return Error(_mapPlatformSignInError(e));
    } catch (e) {
      return Error(SyncFailure('Failed to get access token: $e', error: e));
    }
  }

  @override
  Future<Result<void>> signOut() async {
    try {
      if (!_useDesktopOAuth && _googleSignIn != null) {
        await _googleSignIn!.signOut();
      } else if (!_useDesktopOAuth) {
        await _clientForScopes(DriveConstants.oauthScopes).signOut();
      }
      await _authRepository.clearTokens();
      return const Success(null);
    } catch (e) {
      await _authRepository.clearTokens();
      return Error(UnknownFailure('Sign out failed: $e'));
    }
  }

  @override
  Future<bool> isSignedIn() async {
    final storedRes = await _authRepository.getStoredTokens();
    final stored = storedRes.valueOrNull;

    if (_useDesktopOAuth) {
      return stored != null &&
          ((stored.refreshToken != null && stored.refreshToken!.isNotEmpty) ||
              (stored.accessToken != null &&
                  stored.accessToken!.isNotEmpty &&
                  !stored.isExpiredOrExpiringSoon));
    }

    if (stored != null &&
        stored.accessToken != null &&
        stored.accessToken!.isNotEmpty &&
        !stored.isExpiredOrExpiringSoon) {
      return true;
    }

    try {
      final googleSignIn = _clientForScopes(DriveConstants.oauthScopes);
      if (googleSignIn.currentUser != null) return true;
      return await googleSignIn.signInSilently() != null;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<String?> getAccountEmail() async {
    if (!_useDesktopOAuth) {
      final current = _googleSignIn?.currentUser?.email;
      if (current != null && current.isNotEmpty) return current;
    }
    final storedRes = await _authRepository.getStoredTokens();
    return storedRes.valueOrNull?.accountEmail;
  }
}

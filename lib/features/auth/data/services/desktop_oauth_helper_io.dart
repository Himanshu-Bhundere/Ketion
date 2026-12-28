import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:googleapis/drive/v3.dart' as drive;
import 'package:googleapis_auth/auth_io.dart';
import 'package:http/http.dart' as http;
import 'package:ketion/core/config/env_config.dart';
import 'package:ketion/core/errors/failures.dart';
import 'package:ketion/core/utils/result.dart';
import 'package:url_launcher/url_launcher.dart';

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

class _BearerHttpClient extends http.BaseClient {
  final String _accessToken;
  final http.Client _inner = http.Client();

  _BearerHttpClient(this._accessToken);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    request.headers['Authorization'] = 'Bearer $_accessToken';
    return _inner.send(request);
  }

  @override
  void close() {
    _inner.close();
  }
}

/// RFC 8252 OAuth 2.0 Authorization Code + PKCE loopback flow for desktop
/// platforms (Windows/Linux/macOS) where `google_sign_in` is unavailable.
class DesktopOAuthHelper {
  static const _pkceChars =
      '0123456789-._~abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ';
  static const _authTimeout = Duration(minutes: 3);

  static ClientId? _resolveClientId() {
    final id = EnvConfig.googleDesktopClientId.trim();
    if (id.isEmpty) return null;
    final secret = EnvConfig.googleDesktopClientSecret.trim();
    return ClientId(id, secret.isEmpty ? null : secret);
  }

  static String _createCodeVerifier() {
    final rnd = Random.secure();
    return List.generate(
      96,
      (_) => _pkceChars[rnd.nextInt(_pkceChars.length)],
    ).join();
  }

  static String _codeChallengeS256(String verifier) {
    final digest = sha256.convert(ascii.encode(verifier)).bytes;
    return base64UrlEncode(digest).replaceAll('=', '');
  }

  static String _createState() {
    final rnd = Random.secure();
    final bytes = List<int>.generate(24, (_) => rnd.nextInt(256));
    return base64UrlEncode(bytes).replaceAll('=', '');
  }

  static Future<String?> _fetchAccountEmail(String accessToken) async {
    final client = _BearerHttpClient(accessToken);
    try {
      final api = drive.DriveApi(client);
      final about = await api.about.get($fields: 'user(emailAddress)');
      return about.user?.emailAddress;
    } catch (_) {
      return null;
    } finally {
      client.close();
    }
  }

  static Future<Result<DesktopOAuthTokens>> signInWithLoopback({
    required List<String> scopes,
  }) async {
    final clientId = _resolveClientId();
    if (clientId == null) {
      return const Error(
        SyncFailure(
          'Windows Google sign-in is not configured. Build or run with '
          '--dart-define=GOOGLE_DESKTOP_CLIENT_ID=<your-desktop-client-id> '
          '--dart-define=GOOGLE_DESKTOP_CLIENT_SECRET=<your-desktop-client-secret>',
          isAuthError: true,
        ),
      );
    }

    HttpServer? server;
    final httpClient = http.Client();
    try {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final redirectUri = 'http://127.0.0.1:${server.port}';
      final codeVerifier = _createCodeVerifier();
      final state = _createState();

      final authUri = Uri.https('accounts.google.com', '/o/oauth2/v2/auth', {
        'client_id': clientId.identifier,
        'response_type': 'code',
        'redirect_uri': redirectUri,
        'scope': scopes.join(' '),
        'code_challenge': _codeChallengeS256(codeVerifier),
        'code_challenge_method': 'S256',
        'access_type': 'offline',
        'prompt': 'consent',
        'state': state,
      });

      final launched = await launchUrl(
        authUri,
        mode: LaunchMode.externalApplication,
      );
      if (!launched) {
        return const Error(
          SyncFailure('Could not open the system browser for Google sign-in.'),
        );
      }

      final callbackCompleter = Completer<Uri>();
      final sub = server.listen(
        (HttpRequest request) async {
          final uri = request.uri;
          final hasOAuthParam = uri.queryParameters.containsKey('code') ||
              uri.queryParameters.containsKey('error') ||
              uri.queryParameters.containsKey('state');

          if (!hasOAuthParam) {
            request.response.statusCode = HttpStatus.noContent;
            await request.response.close();
            return;
          }

          final hasError = uri.queryParameters.containsKey('error') ||
              uri.queryParameters['state'] != state;
          request.response
            ..statusCode = hasError ? HttpStatus.badRequest : HttpStatus.ok
            ..headers.contentType = ContentType.html
            ..write(
              hasError
                  ? '<!DOCTYPE html><html><body style="font-family:sans-serif;text-align:center;padding:48px;"><h2>Ketion sign-in failed</h2><p>You can close this window and retry from Ketion.</p></body></html>'
                  : '<!DOCTYPE html><html><body style="font-family:sans-serif;text-align:center;padding:48px;"><h2>Ketion connected to Google Drive</h2><p>You can close this window and return to Ketion.</p></body></html>',
            );
          await request.response.close();

          if (!callbackCompleter.isCompleted) {
            callbackCompleter.complete(uri);
          }
        },
        onError: (Object error, StackTrace stackTrace) {
          if (!callbackCompleter.isCompleted) {
            callbackCompleter.completeError(error, stackTrace);
          }
        },
      );

      final Uri callbackUri;
      try {
        callbackUri = await callbackCompleter.future.timeout(_authTimeout);
      } finally {
        await sub.cancel();
      }

      if (callbackUri.queryParameters['state'] != state) {
        return const Error(
          SyncFailure('Google sign-in failed: OAuth state mismatch.'),
        );
      }

      final oauthError = callbackUri.queryParameters['error'];
      if (oauthError != null) {
        return Error(
          SyncFailure('Google sign-in canceled or denied: $oauthError'),
        );
      }

      final code = callbackUri.queryParameters['code'];
      if (code == null || code.isEmpty) {
        return const Error(
          SyncFailure('Google sign-in failed: missing authorization code.'),
        );
      }

      final credentials = await obtainAccessCredentialsViaCodeExchange(
        httpClient,
        clientId,
        code,
        redirectUrl: redirectUri,
        codeVerifier: codeVerifier,
      );

      final email = await _fetchAccountEmail(credentials.accessToken.data);
      return Success(
        DesktopOAuthTokens(
          accessToken: credentials.accessToken.data,
          refreshToken: credentials.refreshToken,
          expiryUtc: credentials.accessToken.expiry.toUtc(),
          accountEmail: email,
        ),
      );
    } on TimeoutException {
      return const Error(
        SyncFailure('Google sign-in timed out. Please try again.'),
      );
    } on SocketException catch (e) {
      return Error(
        NetworkFailure('Network error during Google sign-in: ${e.message}'),
      );
    } on http.ClientException catch (e) {
      return Error(
        NetworkFailure('Network error during Google sign-in: ${e.message}'),
      );
    } catch (e) {
      return Error(SyncFailure('Desktop Google sign-in failed: $e', error: e));
    } finally {
      await server?.close(force: true);
      httpClient.close();
    }
  }

  static Future<Result<DesktopOAuthTokens>> refreshAccessToken({
    required String refreshToken,
    required List<String> scopes,
    String? existingEmail,
  }) async {
    final clientId = _resolveClientId();
    if (clientId == null) {
      return const Error(
        SyncFailure(
          'Windows Google sign-in is not configured. Missing GOOGLE_DESKTOP_CLIENT_ID.',
          isAuthError: true,
        ),
      );
    }

    final httpClient = http.Client();
    try {
      final expiredToken = AccessToken(
        'Bearer',
        '',
        DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
      );
      final credentials = AccessCredentials(
        expiredToken,
        refreshToken,
        scopes,
      );
      final refreshed = await refreshCredentials(
        clientId,
        credentials,
        httpClient,
      );

      final email = existingEmail ??
          await _fetchAccountEmail(refreshed.accessToken.data);

      return Success(
        DesktopOAuthTokens(
          accessToken: refreshed.accessToken.data,
          refreshToken: refreshed.refreshToken ?? refreshToken,
          expiryUtc: refreshed.accessToken.expiry.toUtc(),
          accountEmail: email,
        ),
      );
    } on AccessDeniedException catch (e) {
      return Error(
        SyncFailure(
          'Google authorization expired or was revoked. Please sign in again.',
          error: e,
          isAuthError: true,
        ),
      );
    } on ServerRequestFailedException catch (e) {
      final msg = e.toString().toLowerCase();
      final isRevoked =
          msg.contains('invalid_grant') || msg.contains('invalid_client');
      return Error(
        SyncFailure(
          isRevoked
              ? 'Google authorization expired or was revoked. Please sign in again.'
              : 'Failed to refresh Google access token: $e',
          error: e,
          isAuthError: isRevoked,
        ),
      );
    } on SocketException catch (e) {
      return Error(
        NetworkFailure('Network error refreshing Google token: ${e.message}'),
      );
    } on TimeoutException {
      return const Error(
        NetworkFailure('Timed out refreshing Google access token.'),
      );
    } on http.ClientException catch (e) {
      return Error(
        NetworkFailure('Network error refreshing Google token: ${e.message}'),
      );
    } catch (e) {
      final msg = e.toString().toLowerCase();
      final isRevoked =
          msg.contains('invalid_grant') || msg.contains('invalid_client');
      return Error(
        SyncFailure(
          isRevoked
              ? 'Google authorization expired or was revoked. Please sign in again.'
              : 'Failed to refresh Google access token: $e',
          error: e,
          isAuthError: isRevoked,
        ),
      );
    } finally {
      httpClient.close();
    }
  }
}

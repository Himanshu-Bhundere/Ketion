import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:ketion/core/errors/failures.dart';
import 'package:ketion/core/security/secure_token_storage.dart';
import 'package:ketion/core/utils/result.dart';
import 'package:ketion/features/auth/domain/repositories/auth_repository.dart';

class AuthRepositoryImpl implements AuthRepository {
  final SecureTokenStorage _tokenStorage;

  AuthRepositoryImpl(this._tokenStorage);

  @override
  Future<Result<void>> saveAccessToken(String token) async {
    return saveTokens(accessToken: token);
  }

  @override
  Future<Result<void>> saveTokens({
    required String accessToken,
    String? refreshToken,
    DateTime? expiryUtc,
    String? accountEmail,
  }) async {
    try {
      final result = await _tokenStorage.saveTokens(
        accessToken: accessToken,
        refreshToken: refreshToken,
        expiry: expiryUtc,
        accountEmail: accountEmail,
      );
      return result;
    } catch (e) {
      return Error(UnknownFailure('Failed to save tokens: $e'));
    }
  }

  @override
  Future<Result<String?>> getAccessToken() async {
    try {
      final tokenResult = await _tokenStorage.getAccessToken();
      return Success(tokenResult.valueOrNull);
    } catch (e) {
      return Error(UnknownFailure('Failed to get access token: $e'));
    }
  }

  @override
  Future<Result<StoredAuthTokens>> getStoredTokens() async {
    try {
      final access = await _tokenStorage.getAccessToken();
      final refresh = await _tokenStorage.getRefreshToken();
      final expiry = await _tokenStorage.getTokenExpiry();
      final email = await _tokenStorage.getAccountEmail();
      return Success(
        StoredAuthTokens(
          accessToken: access.valueOrNull,
          refreshToken: refresh.valueOrNull,
          expiryUtc: expiry.valueOrNull,
          accountEmail: email.valueOrNull,
        ),
      );
    } catch (e) {
      return Error(UnknownFailure('Failed to read stored tokens: $e'));
    }
  }

  @override
  Future<Result<void>> clearTokens() async {
    try {
      await _tokenStorage.clearTokens();
      return const Success(null);
    } catch (e) {
      return Error(UnknownFailure('Failed to clear tokens: $e'));
    }
  }
}

final secureTokenStorageProvider = Provider<SecureTokenStorage>((ref) {
  return SecureTokenStorage();
});

final authRepositoryProvider = Provider<AuthRepository>((ref) {
  final secureTokenStorage = ref.watch(secureTokenStorageProvider);
  return AuthRepositoryImpl(secureTokenStorage);
});

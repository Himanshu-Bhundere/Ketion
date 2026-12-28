import 'package:ketion/core/utils/result.dart';

class StoredAuthTokens {
  final String? accessToken;
  final String? refreshToken;
  final DateTime? expiryUtc;
  final String? accountEmail;

  const StoredAuthTokens({
    this.accessToken,
    this.refreshToken,
    this.expiryUtc,
    this.accountEmail,
  });

  bool get isExpiredOrExpiringSoon {
    if (expiryUtc == null) return true;
    return DateTime.now()
        .toUtc()
        .isAfter(expiryUtc!.toUtc().subtract(const Duration(minutes: 5)));
  }
}

abstract class AuthRepository {
  Future<Result<void>> saveAccessToken(String token);
  Future<Result<void>> saveTokens({
    required String accessToken,
    String? refreshToken,
    DateTime? expiryUtc,
    String? accountEmail,
  });
  Future<Result<String?>> getAccessToken();
  Future<Result<StoredAuthTokens>> getStoredTokens();
  Future<Result<void>> clearTokens();
}

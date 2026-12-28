import 'package:ketion/core/utils/result.dart';

abstract class AuthService {
  /// Sign in and return an access token for the requested scopes
  Future<Result<String>> signIn(List<String> scopes);

  /// Get the current access token if already signed in, refreshing if expired or [forceRefresh] is true
  Future<Result<String>> getAccessToken(
    List<String> scopes, {
    bool forceRefresh = false,
  });

  /// Sign out the current user
  Future<Result<void>> signOut();

  /// Check if a user is currently signed in
  Future<bool> isSignedIn();

  /// Returns the signed-in Google account email if cached/available.
  Future<String?> getAccountEmail();
}

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Username/password pair for the SIGAA website login.
///
/// Same credentials as the auth server (confirmed with the account holder),
/// so the app can reuse what the user typed on the login screen.
class ClassicCredentials {
  const ClassicCredentials({required this.username, required this.password});

  final String username;
  final String password;
}

/// Persists [ClassicCredentials] encrypted at rest
/// (Android Keystore / iOS Keychain via `flutter_secure_storage`).
///
/// Save failures are non-fatal — the SIGAA link is a secondary feature and
/// must never break the primary login flow. Clear failures propagate so logout
/// can surface a retryable cleanup error instead of reporting success.
class ClassicCredentialsStore {
  ClassicCredentialsStore({FlutterSecureStorage? storage})
    : _storage =
          storage ??
          const FlutterSecureStorage(
            // New iOS items are device-bound and do not migrate through backups.
            iOptions: IOSOptions(
              accessibility: KeychainAccessibility.unlocked_this_device,
              synchronizable: false,
            ),
          );

  final FlutterSecureStorage _storage;

  static const _kUsername = 'classic_username';
  static const _kPassword = 'classic_password';

  Future<void> save(String username, String password) async {
    await _storage.write(key: _kUsername, value: username);
    await _storage.write(key: _kPassword, value: password);
  }

  /// Returns null when nothing was stored yet.
  Future<ClassicCredentials?> read() async {
    final username = await _storage.read(key: _kUsername);
    final password = await _storage.read(key: _kPassword);
    if (username == null || password == null) return null;
    return ClassicCredentials(username: username, password: password);
  }

  Future<void> clear() async {
    Object? firstError;
    StackTrace? firstStackTrace;
    try {
      await _storage.delete(key: _kUsername);
    } catch (error, stackTrace) {
      firstError = error;
      firstStackTrace = stackTrace;
    }
    try {
      await _storage.delete(key: _kPassword);
    } catch (error, stackTrace) {
      firstError ??= error;
      firstStackTrace ??= stackTrace;
    }
    if (firstError != null) {
      Error.throwWithStackTrace(firstError, firstStackTrace!);
    }
  }
}

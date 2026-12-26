import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Persisted classic-link flag (SharedPreferences bool). Shared with the
/// background classic-cache worker, which only schedules/runs while linked.
const String classicLinkedPreferenceKey = 'classic_linked';

/// Username of the account authorized to run unattended SIGAA Classic sync.
///
/// The link is authorized automatically after a validated primary sign-in when
/// the saved credentials and session-account binding match the active account,
/// or explicitly through the Link / relink screen. Unattended background work
/// still requires this owner to match the credentials of the active account; a
/// stored link flag or unchanged credentials alone are never authorization.
const String classicLinkOwnerPreferenceKey = 'classic_link_owner';

/// The username authorized to link SIGAA on this device, or null when no
/// account is currently authorized (or the authorization was invalidated).
String? classicLinkOwnerFor(SharedPreferences prefs) {
  final owner = prefs.getString(classicLinkOwnerPreferenceKey);
  return owner == null || owner.isEmpty ? null : owner;
}

/// Whether [username] is the account currently authorized to sync SIGAA.
bool isClassicLinkAuthorizedFor(SharedPreferences prefs, String username) {
  final owner = classicLinkOwnerFor(prefs);
  return owner != null && owner == username;
}

/// Username/password pair for the SIGAA website login.
///
/// Same credentials as the auth server (confirmed with the account holder),
/// so the app can reuse what the user typed on the login screen.
class ClassicCredentials {
  const ClassicCredentials({required this.username, required this.password});

  final String username;
  final String password;
}

/// Persists [ClassicCredentials].
///
/// On mobile, credentials are stored encrypted at rest
/// (Android Keystore / iOS Keychain via `flutter_secure_storage`).
/// On macOS desktop, credentials are stored in app preferences to avoid
/// Keychain entitlement/signing requirements that block unsigned debug builds.
///
/// Save failures are non-fatal — the SIGAA link is a secondary feature and
/// must never break the primary login flow. Clear failures propagate so logout
/// can surface a retryable cleanup error instead of reporting success.
class ClassicCredentialsStore {
  ClassicCredentialsStore({
    FlutterSecureStorage? storage,
    this._prefs,
  }) : _storage =
           storage ??
           const FlutterSecureStorage(
             // New iOS items are device-bound and do not migrate through backups.
             iOptions: IOSOptions(
               accessibility: KeychainAccessibility.unlocked_this_device,
               synchronizable: false,
             ),
           );

  final FlutterSecureStorage _storage;
  final SharedPreferences? _prefs;

  static const _kUsername = 'classic_username';
  static const _kPassword = 'classic_password';

  bool get _usePrefs =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.macOS;

  Future<SharedPreferences> _prefsInstance() async =>
      _prefs ?? await SharedPreferences.getInstance();

  Future<void> save(String username, String password) async {
    if (_usePrefs) {
      final prefs = await _prefsInstance();
      await prefs.setString(_kUsername, username);
      await prefs.setString(_kPassword, password);
      return;
    }
    await _storage.write(key: _kUsername, value: username);
    await _storage.write(key: _kPassword, value: password);
  }

  /// Returns null when nothing was stored yet.
  Future<ClassicCredentials?> read() async {
    if (_usePrefs) {
      final prefs = await _prefsInstance();
      final username = prefs.getString(_kUsername);
      final password = prefs.getString(_kPassword);
      if (username == null || password == null) return null;
      return ClassicCredentials(username: username, password: password);
    }
    final username = await _storage.read(key: _kUsername);
    final password = await _storage.read(key: _kPassword);
    if (username == null || password == null) return null;
    return ClassicCredentials(username: username, password: password);
  }

  Future<void> clear() async {
    // On macOS, clean up both prefs and legacy keychain entries.
    // On other platforms, just clear keychain/keystore.
    // Failures propagate so logout can report cleanup errors.
    if (_usePrefs) {
      final prefs = await _prefsInstance();
      await prefs.remove(_kUsername);
      await prefs.remove(_kPassword);
      // Clean up any legacy keychain entries from older builds.
      try {
        await _storage.delete(key: _kUsername);
        await _storage.delete(key: _kPassword);
      } catch (_) {}
      return;
    }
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
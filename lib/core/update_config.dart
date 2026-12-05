import 'package:flutter/foundation.dart';

class UpdateConfig {
  const UpdateConfig._();

  static const owner = 'SPIGAA';
  static const repo = 'SPIGAA';
  static const manifestAsset = 'update-android.json';

  // Production manifest URLs (compile-time constants, overridden per flavor via --dart-define)
  static const stableManifestUrl =
      'https://github.com/$owner/$repo/releases/latest/download/$manifestAsset';
  static const experimentalManifestUrl =
      'https://github.com/$owner/$repo/releases/download/experimental/$manifestAsset';

  /// Override for local testing ONLY.
  /// This is intentionally empty by default and MUST be set via --dart-define
  /// when running `flutter run` or `flutter build` for local testing.
  /// Release builds (CI) will set this to the correct production URL per flavor.
  static const manifestUrlOverride = String.fromEnvironment(
    'UPDATE_MANIFEST_URL',
    defaultValue: '',
  );

  /// Allow HTTP URLs for local testing ONLY.
  /// This MUST be explicitly enabled via --dart-define=ALLOW_HTTP_UPDATE_URLS=true
  /// and will be rejected by the manifest validator in production.
  static const allowHttpUrls = bool.fromEnvironment(
    'ALLOW_HTTP_UPDATE_URLS',
    defaultValue: false,
  );

  static const checkInterval = Duration(hours: 24);
  static const enabled = bool.fromEnvironment(
    'ENABLE_UPDATER',
    defaultValue: true,
  );
  static const maxDownloadBytes = 150 * 1024 * 1024;

  /// Returns the effective manifest URL.
  /// In production (no override), this will be the URL set by CI via --dart-define.
  /// The override is only for local development and testing.
  static String get effectiveManifestUrl {
    if (manifestUrlOverride.isNotEmpty) {
      if (allowHttpUrls) {
        // Local testing with HTTP - allowed
        return manifestUrlOverride;
      }
      // Override provided but HTTP not allowed - only allow HTTPS
      final uri = Uri.tryParse(manifestUrlOverride);
      if (uri != null && uri.isScheme('https')) {
        return manifestUrlOverride;
      }
      // Fall through to production URL if override is invalid
    }
    // Production: URL was set at compile time via --dart-define by CI
    // If somehow empty (should not happen in CI), fall back to stable
    return manifestUrlOverride.isEmpty ? stableManifestUrl : manifestUrlOverride;
  }

  static bool get supported =>
      enabled && !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  /// Validates that the effective manifest URL is a production URL.
  /// Should be called during update check to catch misconfiguration.
  static void assertProductionUrl() {
    final uri = Uri.tryParse(effectiveManifestUrl);
    if (uri == null || !uri.isScheme('https')) {
      throw StateError('Update manifest URL must use HTTPS: $effectiveManifestUrl');
    }
    final host = uri.host.toLowerCase();
    if (host != 'github.com') {
      throw StateError('Update manifest URL must use github.com host: $effectiveManifestUrl');
    }
    // Ensure it's one of the expected paths
    final path = uri.path;
    final isStable = path.contains('/releases/latest/download/');
    final isExperimental = path.contains('/releases/download/experimental/');
    if (!isStable && !isExperimental) {
      throw StateError('Update manifest URL path is not a recognized production path: $path');
    }
  }
}
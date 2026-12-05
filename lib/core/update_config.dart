import 'package:flutter/foundation.dart';

class UpdateConfig {
  const UpdateConfig._();

  static const owner = 'SPIGAA';
  static const repo = 'SPIGAA';
  static const manifestAsset = 'update-android.json';

  /// Flutter sets this compile-time constant from `--flavor`.
  /// Empty for builds without a flavor (desktop, tests).
  static const flavor = String.fromEnvironment('FLUTTER_APP_FLAVOR');

  // Production manifest URLs (fixed per channel, resolved at build time).
  static const stableManifestUrl =
      'https://github.com/$owner/$repo/releases/latest/download/$manifestAsset';
  static const experimentalManifestUrl =
      'https://github.com/$owner/$repo/releases/download/experimental/$manifestAsset';

  /// Override for local testing ONLY.
  ///
  /// It is empty by default and must be supplied explicitly with
  /// `--dart-define=UPDATE_MANIFEST_URL=...`. Release builds never depend on
  /// it: [productionManifestUrl] is selected from the compiled-in flavor.
  static const manifestUrlOverride = String.fromEnvironment(
    'UPDATE_MANIFEST_URL',
    defaultValue: '',
  );

  /// Allow plain HTTP URLs for local testing ONLY.
  ///
  /// HTTP is always accepted for loopback/emulator hosts; this flag is needed
  /// for any other HTTP host and is rejected by production builds.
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

  /// The manifest URL for the compiled-in channel.
  ///
  /// The Experimental flavor must never fall back to the Stable manifest (and
  /// vice versa), so this is derived from the flavor, not from an optional
  /// runtime/time-of-build define.
  static String get productionManifestUrl => manifestUrlForChannel(flavor);

  /// Pure channel-to-URL mapping used by [productionManifestUrl] and tests.
  static String manifestUrlForChannel(String channel) =>
      channel == 'experimental' ? experimentalManifestUrl : stableManifestUrl;

  /// Returns the effective manifest URL.
  ///
  /// Production builds always use [productionManifestUrl]. A build-time
  /// override is honored only in non-release builds; release builds reject an
  /// override that differs from the compiled-in channel URL instead of silently
  /// changing where updates are fetched from.
  static String get effectiveManifestUrl {
    final override = manifestUrlOverride.trim();
    if (override.isEmpty) return productionManifestUrl;

    if (kReleaseMode && override != productionManifestUrl) {
      throw StateError(
        'UPDATE_MANIFEST_URL override is not allowed in release builds.',
      );
    }

    final uri = Uri.tryParse(override);
    final validScheme =
        uri != null &&
        (uri.isScheme('https') ||
            (uri.isScheme('http') && allowHttpUrls));
    if (!validScheme) {
      throw StateError(
        'UPDATE_MANIFEST_URL must use HTTPS'
        '${allowHttpUrls ? '' : ' (HTTP requires ALLOW_HTTP_UPDATE_URLS=true)'}.',
      );
    }
    return override;
  }

  static bool get supported =>
      enabled && !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  static bool isLocalTestHost(String host) {
    final normalized = host.toLowerCase();
    return normalized == 'localhost' ||
        normalized == '127.0.0.1' ||
        normalized == '10.0.2.2';
  }

  /// Whether [uri] is an acceptable production manifest URL for [channel].
  static bool isAllowedProductionManifest(
    Uri uri, {
    String channel = flavor,
  }) {
    if (!uri.isScheme('https')) return false;
    if (uri.host.toLowerCase() != 'github.com') return false;
    final path = uri.path;
    final expectedStable = '/$owner/$repo/releases/latest/download/$manifestAsset';
    final expectedExperimental =
        '/$owner/$repo/releases/download/experimental/$manifestAsset';
    if (channel == 'experimental') return path == expectedExperimental;
    return path == expectedStable;
  }

  /// Validates a manifest URL before any network request is made.
  ///
  /// - Release builds only accept the compiled-in channel URL.
  /// - Debug/profile builds also accept loopback HTTP hosts for local testing.
  /// - Any other HTTP host requires [allowHttpUrls].
  ///
  /// [releaseMode] and [channel] are overridable so tests can exercise release
  /// behavior; production callers use the compiled-in defaults.
  static void validateManifestUri(
    Uri uri, {
    bool releaseMode = kReleaseMode,
    String channel = flavor,
  }) {
    final isLocal = isLocalTestHost(uri.host);
    final httpAllowed = uri.isScheme('http') && (isLocal || allowHttpUrls);

    if (!(uri.isScheme('https') || httpAllowed)) {
      throw StateError('Update manifest URL must use HTTPS: $uri');
    }

    if (releaseMode) {
      final expected = channel == 'experimental'
          ? experimentalManifestUrl
          : stableManifestUrl;
      if (uri.toString() != expected) {
        throw StateError(
          'Release builds must use the compiled-in manifest URL '
          '($expected), got $uri.',
        );
      }
      return;
    }

    if (isLocal) return;
    if (uri.isScheme('http')) {
      // Non-loopback HTTP is only for explicitly authorized local testing.
      if (allowHttpUrls) return;
      throw StateError('Update manifest URL must use HTTPS: $uri');
    }
    // Debug/profile builds may point at a staging HTTPS host for testing.
    // Release builds were already constrained to the compiled-in URL above.
  }

  /// Fails fast if the effective URL is unsafe for this build.
  static void assertProductionUrl() => validateManifestUri(
    Uri.parse(effectiveManifestUrl),
  );
}

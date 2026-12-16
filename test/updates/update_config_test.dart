import 'package:flutter_test/flutter_test.dart';
import 'package:spigaa/core/update_config.dart';

void main() {
  final stable = Uri.parse(UpdateConfig.stableManifestUrl);
  final experimental = Uri.parse(UpdateConfig.experimentalManifestUrl);

  test('production channels have distinct fixed URLs', () {
    expect(
      UpdateConfig.stableManifestUrl,
      isNot(UpdateConfig.experimentalManifestUrl),
    );
    expect(
      UpdateConfig.stableManifestUrl,
      'https://github.com/SPIGAA/SPIGAA/releases/latest/download/update-android.json',
    );
    expect(
      UpdateConfig.experimentalManifestUrl,
      'https://github.com/SPIGAA/SPIGAA/releases/download/experimental/update-android.json',
    );
  });

  test('flavor selects the channel URL without runtime switching', () {
    expect(
      UpdateConfig.manifestUrlForChannel('stable'),
      UpdateConfig.stableManifestUrl,
    );
    expect(
      UpdateConfig.manifestUrlForChannel('experimental'),
      UpdateConfig.experimentalManifestUrl,
    );
    // Unknown/empty flavors default to Stable on desktop/test builds.
    expect(
      UpdateConfig.manifestUrlForChannel(''),
      UpdateConfig.stableManifestUrl,
    );
  });

  test('release builds accept only the compiled-in channel URL', () {
    expect(
      () => UpdateConfig.validateManifestUri(
        stable,
        releaseMode: true,
        channel: 'stable',
      ),
      returnsNormally,
    );
    expect(
      () => UpdateConfig.validateManifestUri(
        experimental,
        releaseMode: true,
        channel: 'experimental',
      ),
      returnsNormally,
    );

    // Stable must not be pointed at the Experimental release and vice versa.
    expect(
      () => UpdateConfig.validateManifestUri(
        experimental,
        releaseMode: true,
        channel: 'stable',
      ),
      throwsStateError,
    );
    expect(
      () => UpdateConfig.validateManifestUri(
        stable,
        releaseMode: true,
        channel: 'experimental',
      ),
      throwsStateError,
    );
  });

  test('release builds reject localhost and arbitrary HTTP/HTTPS hosts', () {
    for (final uri in [
      Uri.parse('http://127.0.0.1:8000/update-android.json'),
      Uri.parse('http://10.0.2.2:8000/update-android.json'),
      Uri.parse('https://example.com/update-android.json'),
      Uri.parse(
        'https://github.com/attacker/repo/releases/latest/download/update-android.json',
      ),
    ]) {
      expect(
        () => UpdateConfig.validateManifestUri(
          uri,
          releaseMode: true,
          channel: 'stable',
        ),
        throwsStateError,
        reason: '$uri must be rejected in release builds',
      );
    }
  });

  test('debug builds allow loopback HTTP for local testing', () {
    expect(
      () => UpdateConfig.validateManifestUri(
        Uri.parse('http://127.0.0.1:8000/update-android.json'),
        releaseMode: false,
        channel: 'stable',
      ),
      returnsNormally,
    );
  });

  test('debug builds reject arbitrary HTTP unless explicitly allowed', () {
    expect(
      () => UpdateConfig.validateManifestUri(
        Uri.parse('http://example.com/update-android.json'),
        releaseMode: false,
        channel: 'stable',
      ),
      throwsStateError,
    );
    expect(
      () => UpdateConfig.validateManifestUri(
        Uri.parse('ftp://github.com/update-android.json'),
        releaseMode: false,
        channel: 'stable',
      ),
      throwsStateError,
    );
  });

  test('recognizes the expected channel paths', () {
    expect(
      UpdateConfig.isAllowedProductionManifest(stable, channel: 'stable'),
      isTrue,
    );
    expect(
      UpdateConfig.isAllowedProductionManifest(
        experimental,
        channel: 'experimental',
      ),
      isTrue,
    );
    expect(
      UpdateConfig.isAllowedProductionManifest(experimental, channel: 'stable'),
      isFalse,
    );
    expect(
      UpdateConfig.isAllowedProductionManifest(
        Uri.parse('https://example.com/update-android.json'),
        channel: 'stable',
      ),
      isFalse,
    );
  });
}

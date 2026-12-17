import 'package:flutter_test/flutter_test.dart';
import 'package:spigaa/data/updates/update_manifest.dart';

void main() {
  Map<String, Object?> validManifest() => {
    'schemaVersion': 1,
    'applicationId': 'com.SPIGAA.SPIGAA',
    'versionName': '1.0.1',
    'versionCode': 2,
    'minSdk': 24,
    'apks': <Map<String, Object?>>[
      {
        'abi': 'armeabi-v7a',
        'name': 'spigaa-android-armeabi-v7a.apk',
        'url': 'https://github.com/SPIGAA/SPIGAA/releases/download/v1.0.1/spigaa-android-armeabi-v7a.apk',
        'size': 123,
        'sha256': 'a' * 64,
        'versionCode': 1002, // base 2 + 1000*1 for armeabi-v7a
      },
      {
        'abi': 'arm64-v8a',
        'name': 'spigaa-android-arm64-v8a.apk',
        'url': 'https://github.com/SPIGAA/SPIGAA/releases/download/v1.0.1/spigaa-android-arm64-v8a.apk',
        'size': 456,
        'sha256': 'b' * 64,
        'versionCode': 2002, // base 2 + 1000*2 for arm64-v8a
      },
    ],
    'releaseUrl': 'https://github.com/SPIGAA/SPIGAA/releases/tag/v1.0.1',
    'notes': 'Bug fixes',
  };

  test('parses a valid manifest with multiple APKs', () {
    final manifest = UpdateManifest.fromJson(validManifest());
    expect(manifest.versionCode, 2);
    expect(manifest.applicationId, 'com.SPIGAA.SPIGAA');
    expect(manifest.apks.length, 2);
    expect(manifest.apks[0].abi, 'armeabi-v7a');
    expect(manifest.apks[1].abi, 'arm64-v8a');
    expect(manifest.apks[0].sha256, 'a' * 64);
  });

  test('apkForAbi selects matching ABI', () {
    final manifest = UpdateManifest.fromJson(validManifest());
    final apk = manifest.apkForAbi(['arm64-v8a']);
    expect(apk.abi, 'arm64-v8a');
  });

  test('apkForAbi falls back to preference order', () {
    final manifest = UpdateManifest.fromJson(validManifest());
    // Request x86_64 which doesn't exist, should fall back to arm64-v8a
    final apk = manifest.apkForAbi(['x86_64']);
    expect(apk.abi, 'arm64-v8a');
  });

  test('apkForAbiOrNull never substitutes a different architecture', () {
    final manifest = UpdateManifest.fromJson(validManifest());
    expect(manifest.apkForAbiOrNull(['x86_64']), isNull);
    expect(manifest.apkForAbiOrNull(['armeabi-v7a'])?.abi, 'armeabi-v7a');
  });

  test('rejects a per-ABI versionCode that mismatches the ABI offset', () {
    final json = validManifest();
    final apks = json['apks'] as List<Map<String, Object?>>;
    apks[1]['versionCode'] = 1002; // arm64 must be +2000
    expect(() => UpdateManifest.fromJson(json), throwsFormatException);
  });

  test('rejects duplicate ABI entries', () {
    final json = validManifest();
    final apks = json['apks'] as List<Map<String, Object?>>;
    apks.add(Map<String, Object?>.from(apks.first));
    expect(() => UpdateManifest.fromJson(json), throwsFormatException);
  });

  test('rejects an unsupported ABI entry', () {
    final json = validManifest();
    final apks = json['apks'] as List<Map<String, Object?>>;
    apks[0]['abi'] = 'mips';
    expect(() => UpdateManifest.fromJson(json), throwsFormatException);
  });

  test('rejects a non-GitHub release page host', () {
    final json = validManifest();
    json['releaseUrl'] = 'https://example.com/release';
    expect(() => UpdateManifest.fromJson(json), throwsFormatException);
  });

  test('rejects unsupported schema', () {
    final json = validManifest();
    json['schemaVersion'] = 2;
    expect(() => UpdateManifest.fromJson(json), throwsFormatException);
  });

  test('rejects empty apks array', () {
    final json = validManifest();
    json['apks'] = <Map<String, Object?>>[];
    expect(() => UpdateManifest.fromJson(json), throwsFormatException);
  });

  test('rejects non-GitHub APK host', () {
    final json = validManifest();
    final apks = json['apks'] as List<Map<String, Object?>>;
    apks[0]['url'] = 'https://example.com/app.apk';
    expect(() => UpdateManifest.fromJson(json), throwsFormatException);
  });

  test('rejects bad sha256', () {
    final json = validManifest();
    final apks = json['apks'] as List<Map<String, Object?>>;
    apks[0]['sha256'] = 'abc';
    expect(() => UpdateManifest.fromJson(json), throwsFormatException);
  });

  test('allows local http host for testing', () {
    final json = validManifest();
    final apks = json['apks'] as List<Map<String, Object?>>;
    apks[0]['url'] = 'http://127.0.0.1:8000/spigaa-android.apk';
    final manifest = UpdateManifest.fromJson(json);
    expect(manifest.apks[0].url.host, '127.0.0.1');
  });
}

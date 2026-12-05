import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:student_portal/data/updates/update_manifest_builder.dart';

void main() {
  late Directory temp;
  late Map<String, String> files;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('manifest_builder');
    files = {};
    for (final abi in ['armeabi-v7a', 'arm64-v8a', 'x86_64']) {
      final file = File('${temp.path}/spigaa-$abi.apk')
        ..writeAsBytesSync(utf8.encode('apk-$abi'));
      files[abi] = file.path;
    }
  });

  tearDown(() => temp.deleteSync(recursive: true));

  List<ManifestApkInput> inputs({int base = 7, Map<String, int>? overrides}) => [
    for (final abi in ['armeabi-v7a', 'arm64-v8a', 'x86_64'])
      ManifestApkInput(
        abi: abi,
        path: files[abi]!,
        versionCode:
            overrides?[abi] ??
            base +
                {
                  'armeabi-v7a': 1000,
                  'arm64-v8a': 2000,
                  'x86_64': 4000,
                }[abi]!,
      ),
  ];

  Map<String, Object?> build({
    String applicationId = 'com.SPIGAA.SPIGAA',
    int base = 7,
    String baseAssetUrl =
        'https://github.com/SPIGAA/SPIGAA/releases/download/v1.2.3/',
    String releaseUrl =
        'https://github.com/SPIGAA/SPIGAA/releases/tag/v1.2.3',
    String? sourceCommit,
    Map<String, int>? overrides,
    List<ManifestApkInput>? apkInputs,
  }) => buildUpdateManifest(
    applicationId: applicationId,
    versionName: '1.2.3',
    baseVersionCode: base,
    minSdk: 24,
    apks: apkInputs ?? inputs(base: base, overrides: overrides),
    baseAssetUrl: baseAssetUrl,
    releaseUrl: releaseUrl,
    notes: 'Test release',
    sourceCommit: sourceCommit,
  );

  test('derives size, sha256, URL, and per-ABI versionCode from APKs', () {
    final manifest = build(sourceCommit: 'a' * 40);
    final apks = (manifest['apks'] as List).cast<Map<String, Object?>>();

    expect(manifest['schemaVersion'], 1);
    expect(manifest['applicationId'], 'com.SPIGAA.SPIGAA');
    expect(manifest['versionCode'], 7);
    expect(manifest['sourceCommit'], 'a' * 40);
    expect(apks.map((a) => a['abi']), ['armeabi-v7a', 'arm64-v8a', 'x86_64']);
    expect(apks.map((a) => a['versionCode']), [1007, 2007, 4007]);

    for (final apk in apks) {
      final abi = apk['abi']! as String;
      final bytes = File(files[abi]!).readAsBytesSync();
      expect(apk['size'], bytes.length);
      expect(apk['sha256'], sha256.convert(bytes).toString());
      expect(apk['name'], 'spigaa-$abi.apk');
      expect(
        apk['url'],
        'https://github.com/SPIGAA/SPIGAA/releases/download/v1.2.3/spigaa-$abi.apk',
      );
    }
  });

  test('encodes a manifest that the app parser accepts', () {
    final encoded = encodeUpdateManifest(build());
    final decoded = jsonDecode(encoded) as Map<String, Object?>;
    expect(encoded, endsWith('\n'));
    expect((decoded['apks'] as List), hasLength(3));
  });

  test('experimental channel keeps its application id and fixed asset base', () {
    final manifest = build(
      applicationId: 'com.SPIGAA.SPIGAA.dev',
      baseAssetUrl:
          'https://github.com/SPIGAA/SPIGAA/releases/download/experimental/',
      releaseUrl:
          'https://github.com/SPIGAA/SPIGAA/releases/tag/experimental',
    );
    expect(manifest['applicationId'], 'com.SPIGAA.SPIGAA.dev');
    final apks = (manifest['apks'] as List).cast<Map<String, Object?>>();
    expect(
      apks.first['url'],
      startsWith(
        'https://github.com/SPIGAA/SPIGAA/releases/download/experimental/',
      ),
    );
  });

  test('rejects a per-ABI versionCode that does not match the ABI offset', () {
    expect(
      () => build(overrides: {'arm64-v8a': 9999}),
      throwsA(isA<ArgumentError>()),
    );
  });

  test('rejects duplicate or missing ABIs', () {
    final duplicates = [...inputs(), inputs().first];
    expect(() => build(apkInputs: duplicates), throwsArgumentError);

    expect(
      () => build(apkInputs: inputs().where((a) => a.abi != 'x86_64').toList()),
      throwsArgumentError,
    );
  });

  test('rejects an unknown ABI', () {
    final apk = ManifestApkInput(
      abi: 'mips',
      path: files['arm64-v8a']!,
      versionCode: 7,
    );
    expect(
      () => build(apkInputs: [...inputs(), apk]),
      throwsArgumentError,
    );
  });

  test('rejects non-HTTPS asset and release URLs', () {
    expect(
      () => build(baseAssetUrl: 'http://example.com/releases/'),
      throwsArgumentError,
    );
    expect(
      () => build(releaseUrl: 'http://example.com/releases/tag/v1.2.3'),
      throwsArgumentError,
    );
  });

  test('rejects an invalid source commit', () {
    expect(() => build(sourceCommit: 'not-a-sha'), throwsArgumentError);
  });
}

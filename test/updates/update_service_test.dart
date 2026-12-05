import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:student_portal/data/updates/installed_app_info.dart';
import 'package:student_portal/data/updates/update_manifest.dart';
import 'package:student_portal/data/updates/update_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  Map<String, Object?> manifestJson(
    String sha, {
    int code = 2,
    int abiVersionCode = 2002, // base 2 + 1000*2 for arm64-v8a
    String applicationId = 'com.SPIGAA.SPIGAA',
  }) => {
    'schemaVersion': 1,
    'applicationId': applicationId,
    'versionName': '1.0.1',
    'versionCode': code,
    'minSdk': 24,
    'apks': [
      {
        'abi': 'arm64-v8a',
        'name': 'spigaa-android-arm64-v8a.apk',
        'url': 'https://github.com/SPIGAA/SPIGAA/releases/download/v1.0.1/spigaa-android-arm64-v8a.apk',
        'size': 3,
        'sha256': sha,
        'versionCode': abiVersionCode,
      },
    ],
    'releaseUrl': 'https://github.com/SPIGAA/SPIGAA/releases/tag/v1.0.1',
  };

  UpdateService serviceFor(
    http.Client client,
    Directory temp, {
    String packageName = 'com.SPIGAA.SPIGAA',
    int installedVersionCode = 1,
    List<String> abis = const ['arm64-v8a'],
  }) {
    return UpdateService(
      manifestUrl: Uri.parse('https://example.test/update.json'),
      client: client,
      installedAppInfo: () async => InstalledAppInfo(
        packageName: packageName,
        versionName: '1.0.0',
        versionCode: installedVersionCode,
      ),
      supportedAbis: () async => abis,
      cacheDirectory: () async => temp,
      now: () => DateTime.utc(2026, 1, 1),
    );
  }

  Map<String, Object?> multiAbiManifestJson(String sha, {int code = 2}) => {
    'schemaVersion': 1,
    'applicationId': 'com.SPIGAA.SPIGAA',
    'versionName': '1.0.1',
    'versionCode': code,
    'minSdk': 24,
    'apks': [
      for (final entry in {
        'armeabi-v7a': code + 1000,
        'arm64-v8a': code + 2000,
        'x86_64': code + 4000,
      }.entries)
        {
          'abi': entry.key,
          'name': 'spigaa-android-${entry.key}.apk',
          'url':
              'https://github.com/SPIGAA/SPIGAA/releases/download/v1.0.1/spigaa-android-${entry.key}.apk',
          'size': 3,
          'sha256': sha,
          'versionCode': entry.value,
        },
    ],
    'releaseUrl': 'https://github.com/SPIGAA/SPIGAA/releases/tag/v1.0.1',
  };

  test('checkForUpdate reports available update', () async {
    final sha = sha256.convert([1, 2, 3]).toString();
    final client = MockClient(
      (_) async => http.Response(jsonEncode(manifestJson(sha)), 200),
    );
    final temp = await Directory.systemTemp.createTemp('upd');
    addTearDown(() => temp.delete(recursive: true));
    final service = serviceFor(client, temp);

    final outcome = await service.checkForUpdate(manual: true);
    expect(outcome.upToDate, isFalse);
    expect(outcome.manifest?.versionCode, 2);
  });

  test('downloadUpdate verifies checksum and writes file', () async {
    final bytes = [1, 2, 3];
    final sha = sha256.convert(bytes).toString();
    final manifest = UpdateManifest.fromJson(manifestJson(sha));
    final temp = await Directory.systemTemp.createTemp('upd');
    addTearDown(() => temp.delete(recursive: true));
    final service = UpdateService(
      manifestUrl: Uri.parse('http://127.0.0.1/update.json'),
      client: MockClient((req) async {
        if (req.url.path.endsWith('.apk')) {
          return http.Response.bytes(bytes, 200);
        }
        return http.Response(jsonEncode(manifestJson(sha)), 200);
      }),
      installedAppInfo: () async => const InstalledAppInfo(
        packageName: 'com.SPIGAA.SPIGAA',
        versionName: '1.0.0',
        versionCode: 1,
      ),
      cacheDirectory: () async => temp,
    );

    final file = await service.downloadUpdate(manifest);
    expect(file.existsSync(), isTrue);
    expect(await file.readAsBytes(), bytes);
  });

  test('downloadUpdate rejects checksum mismatch', () async {
    final manifest = UpdateManifest.fromJson(manifestJson('b' * 64));
    final temp = await Directory.systemTemp.createTemp('upd');
    addTearDown(() => temp.delete(recursive: true));
    final service = UpdateService(
      manifestUrl: Uri.parse('http://127.0.0.1/update.json'),
      client: MockClient((_) async => http.Response.bytes([1, 2, 3], 200)),
      installedAppInfo: () async => const InstalledAppInfo(
        packageName: 'com.SPIGAA.SPIGAA',
        versionName: '1.0.0',
        versionCode: 1,
      ),
      cacheDirectory: () async => temp,
    );

    await expectLater(
      service.downloadUpdate(manifest),
      throwsA(
        isA<UpdateServiceException>().having(
          (e) => e.error,
          'error',
          UpdateServiceError.checksum,
        ),
      ),
    );
  });

  test('experimental package accepts its own manifest', () async {
    final sha = sha256.convert([1, 2, 3]).toString();
    final client = MockClient(
      (_) async => http.Response(
        jsonEncode(manifestJson(sha, applicationId: 'com.SPIGAA.SPIGAA.dev')),
        200,
      ),
    );
    final temp = await Directory.systemTemp.createTemp('upd');
    addTearDown(() => temp.delete(recursive: true));
    final service = serviceFor(
      client,
      temp,
      packageName: 'com.SPIGAA.SPIGAA.dev',
    );

    final outcome = await service.checkForUpdate(manual: true);

    expect(outcome.manifest?.applicationId, 'com.SPIGAA.SPIGAA.dev');
  });

  test('stable package rejects the experimental manifest', () async {
    final sha = sha256.convert([1, 2, 3]).toString();
    final client = MockClient(
      (_) async => http.Response(
        jsonEncode(manifestJson(sha, applicationId: 'com.SPIGAA.SPIGAA.dev')),
        200,
      ),
    );
    final temp = await Directory.systemTemp.createTemp('upd');
    addTearDown(() => temp.delete(recursive: true));
    final service = serviceFor(client, temp);

    await expectLater(
      service.checkForUpdate(manual: true),
      throwsA(
        isA<UpdateServiceException>().having(
          (e) => e.error,
          'error',
          UpdateServiceError.invalidManifest,
        ),
      ),
    );
  });

  test(
    'selects the installed ABI entry and compares its versionCode',
    () async {
      final sha = sha256.convert([1, 2, 3]).toString();
      final client = MockClient(
        (_) async => http.Response(jsonEncode(multiAbiManifestJson(sha)), 200),
      );
      final temp = await Directory.systemTemp.createTemp('upd');
      addTearDown(() => temp.delete(recursive: true));

      // Installed code equals the arm64 entry, although the manifest top-level
      // base (2) is lower. The per-ABI code must drive the decision.
      final sameService = serviceFor(
        client,
        temp,
        installedVersionCode: 2002,
        abis: const ['arm64-v8a'],
      );
      final same = await sameService.checkForUpdate(manual: true);
      expect(same.upToDate, isTrue);

      final olderService = serviceFor(
        client,
        temp,
        installedVersionCode: 2001,
        abis: const ['arm64-v8a'],
      );
      final older = await olderService.checkForUpdate(manual: true);
      expect(older.upToDate, isFalse);
      expect(older.apk?.abi, 'arm64-v8a');
      expect(older.apk?.versionCode, 2002);
    },
  );

  test('selects x86_64 when it is the device ABI', () async {
    final sha = sha256.convert([1, 2, 3]).toString();
    final client = MockClient(
      (_) async => http.Response(jsonEncode(multiAbiManifestJson(sha)), 200),
    );
    final temp = await Directory.systemTemp.createTemp('upd');
    addTearDown(() => temp.delete(recursive: true));
    final service = serviceFor(client, temp, abis: const ['x86_64']);

    final outcome = await service.checkForUpdate(manual: true);

    expect(outcome.apk?.abi, 'x86_64');
    expect(outcome.apk?.versionCode, 4002);
  });

  test('rejects a manifest with no APK for the device ABI', () async {
    final sha = sha256.convert([1, 2, 3]).toString();
    final client = MockClient(
      (_) async => http.Response(jsonEncode(manifestJson(sha)), 200),
    );
    final temp = await Directory.systemTemp.createTemp('upd');
    addTearDown(() => temp.delete(recursive: true));
    final service = serviceFor(client, temp, abis: const ['x86_64']);

    await expectLater(
      service.checkForUpdate(manual: true),
      throwsA(
        isA<UpdateServiceException>().having(
          (e) => e.error,
          'error',
          UpdateServiceError.invalidManifest,
        ),
      ),
    );
  });

  test('skipVersion stores the selected per-ABI versionCode', () async {
    final sha = sha256.convert([1, 2, 3]).toString();
    final client = MockClient(
      (_) async => http.Response(jsonEncode(multiAbiManifestJson(sha)), 200),
    );
    final temp = await Directory.systemTemp.createTemp('upd');
    addTearDown(() => temp.delete(recursive: true));
    final service = serviceFor(client, temp, abis: const ['arm64-v8a']);

    final first = await service.checkForUpdate(manual: true);
    await service.skipVersion(first.apk!.versionCode);
    final second = await service.checkForUpdate(manual: false);

    expect(second.skipped, isTrue);
    expect(second.apk?.versionCode, 2002);
  });

  test(
    'downloadUpdate names the cache file with the per-ABI versionCode',
    () async {
      final bytes = [1, 2, 3];
      final sha = sha256.convert(bytes).toString();
      final manifest = UpdateManifest.fromJson(multiAbiManifestJson(sha));
      final temp = await Directory.systemTemp.createTemp('upd');
      addTearDown(() => temp.delete(recursive: true));
      final service = UpdateService(
        manifestUrl: Uri.parse('http://127.0.0.1/update.json'),
        client: MockClient((_) async => http.Response.bytes(bytes, 200)),
        installedAppInfo: () async => const InstalledAppInfo(
          packageName: 'com.SPIGAA.SPIGAA',
          versionName: '1.0.0',
          versionCode: 1,
        ),
        supportedAbis: () async => ['arm64-v8a'],
        cacheDirectory: () async => temp,
      );

      final file = await service.downloadUpdate(manifest);

      expect(file.path, endsWith('/spigaa-2002.apk'));
    },
  );

  test('downloadUpdate refreshes manifest and retries after a fixed-name APK changes', () async {
    final oldBytes = [1, 2, 3];
    final newBytes = [4, 5, 6];
    final oldSha = sha256.convert(oldBytes).toString();
    final newSha = sha256.convert(newBytes).toString();
    final oldManifest = UpdateManifest.fromJson(manifestJson(oldSha));
    var apkRequests = 0;
    var manifestRequests = 0;
    final client = MockClient((req) async {
      if (req.url.path.endsWith('.apk')) {
        apkRequests++;
        // The fixed-name asset already contains the new build while the client
        // still holds the previous manifest.
        return http.Response.bytes(newBytes, 200);
      }
      manifestRequests++;
      return http.Response(
        jsonEncode(manifestJson(newSha, code: 3, abiVersionCode: 2003)),
        200,
      );
    });
    final temp = await Directory.systemTemp.createTemp('upd');
    addTearDown(() => temp.delete(recursive: true));
    final service = serviceFor(client, temp);

    final file = await service.downloadUpdate(oldManifest);

    expect(await file.readAsBytes(), newBytes);
    expect(apkRequests, 2);
    expect(manifestRequests, 1);
  });

  test(
    'downloadUpdate retries a transient 404 after refreshing the manifest',
    () async {
      final newBytes = [7, 8, 9];
      final newSha = sha256.convert(newBytes).toString();
      final oldManifest = UpdateManifest.fromJson(manifestJson('a' * 64));
      var apkRequests = 0;
      final client = MockClient((req) async {
        if (req.url.path.endsWith('.apk')) {
          apkRequests++;
          if (apkRequests == 1) return http.Response('missing', 404);
          return http.Response.bytes(newBytes, 200);
        }
        return http.Response(
          jsonEncode(manifestJson(newSha, code: 3, abiVersionCode: 2003)),
          200,
        );
      });
      final temp = await Directory.systemTemp.createTemp('upd');
      addTearDown(() => temp.delete(recursive: true));
      final service = serviceFor(client, temp);

      final file = await service.downloadUpdate(oldManifest);

      expect(await file.readAsBytes(), newBytes);
      expect(apkRequests, 2);
    },
  );

  test(
    'downloadUpdate does not retry when the refreshed manifest is unchanged',
    () async {
      final bytes = [1, 2, 3];
      final manifest = UpdateManifest.fromJson(manifestJson('b' * 64));
      var apkRequests = 0;
      final client = MockClient((req) async {
        if (req.url.path.endsWith('.apk')) {
          apkRequests++;
          return http.Response.bytes(bytes, 200);
        }
        return http.Response(jsonEncode(manifestJson('b' * 64)), 200);
      });
      final temp = await Directory.systemTemp.createTemp('upd');
      addTearDown(() => temp.delete(recursive: true));
      final service = serviceFor(client, temp);

      await expectLater(
        service.downloadUpdate(manifest),
        throwsA(
          isA<UpdateServiceException>().having(
            (e) => e.error,
            'error',
            UpdateServiceError.checksum,
          ),
        ),
      );
      expect(apkRequests, 1);
    },
  );

  test('cleanupOldApks deletes files at or below installed version', () async {
    final temp = await Directory.systemTemp.createTemp('upd');
    addTearDown(() => temp.delete(recursive: true));
    final service = serviceFor(
      MockClient((_) async => http.Response('', 200)),
      temp,
    );

    final dir = Directory('${temp.path}/updates');
    await dir.create(recursive: true);
    final f1 = File('${dir.path}/spigaa-1.apk')..writeAsBytesSync([1]);
    final f2 = File('${dir.path}/spigaa-2.apk')..writeAsBytesSync([2]);
    final f3 = File('${dir.path}/spigaa-3.apk')..writeAsBytesSync([3]);
    final other = File('${dir.path}/other.txt')..writeAsBytesSync([4]);

    expect(f1.existsSync(), isTrue);
    expect(f2.existsSync(), isTrue);
    expect(f3.existsSync(), isTrue);
    expect(other.existsSync(), isTrue);

    await service.cleanupOldApks(2);

    expect(
      f1.existsSync(),
      isFalse,
      reason: 'version 1 <= installed 2 should be deleted',
    );
    expect(
      f2.existsSync(),
      isFalse,
      reason: 'version 2 <= installed 2 should be deleted',
    );
    expect(
      f3.existsSync(),
      isTrue,
      reason: 'version 3 > installed 2 should be kept',
    );
    expect(
      other.existsSync(),
      isTrue,
      reason: 'non-matching files should be kept',
    );
  });

  test('cleanupOldApks handles missing cache directory gracefully', () async {
    final temp = await Directory.systemTemp.createTemp('upd');
    addTearDown(() => temp.delete(recursive: true));
    final service = serviceFor(
      MockClient((_) async => http.Response('', 200)),
      temp,
    );

    // No updates directory created
    await expectLater(service.cleanupOldApks(5), completes);
  });
}

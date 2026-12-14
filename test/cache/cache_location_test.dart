// Tests for the platform cache location policy and backup exclusions.
//
// These tests verify docs/offline-cache-plan.md §3.2, §11 (case 15) and
// §12 step 3. All platform probes are injected so every branch runs on any
// host; the real path_provider is never called.

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:student_portal/data/cache/cache_backup_exclusion.dart';
import 'package:student_portal/data/cache/cache_location.dart';

/// Creates a temp directory and registers cleanup for the current test.
Future<Directory> createTempDir(String prefix) async {
  final dir = await Directory.systemTemp.createTemp(prefix);
  addTearDown(() async {
    if (await dir.exists()) {
      await dir.delete(recursive: true);
    }
  });
  return dir;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('CacheLocation', () {
    test('Windows uses LOCALAPPDATA and never the support directory', () async {
      final temp = await createTempDir('spigaa-location-test');
      var supportCalls = 0;

      final location = CacheLocation(
        applicationSupportDirectory: () async {
          supportCalls++;
          throw StateError('support directory must not be consulted');
        },
        environment: {'LOCALAPPDATA': temp.path},
        isWindows: () => true,
        isLinux: () => false,
        isIOS: () => false,
        excludeFromBackup: (_) async {},
        restrictPermissions: (_) async {},
      );

      final root = await location.resolveRoot();

      expect(root.path, '${temp.path}/SPIGAA/cache');
      expect(await root.exists(), isTrue);
      expect(supportCalls, 0);
    });

    test('Windows strips trailing separators from LOCALAPPDATA', () async {
      final temp = await createTempDir('spigaa-location-test');

      for (final separator in <String>['/', r'\']) {
        final location = CacheLocation(
          applicationSupportDirectory: () async =>
              throw StateError('support directory must not be consulted'),
          environment: {'LOCALAPPDATA': '${temp.path}$separator'},
          isWindows: () => true,
          isLinux: () => false,
          isIOS: () => false,
          excludeFromBackup: (_) async {},
          restrictPermissions: (_) async {},
        );

        final root = await location.resolveRoot();

        expect(
          root.path,
          '${temp.path}/SPIGAA/cache',
          reason: 'trailing "$separator" must not double the separator',
        );
        expect(root.path, isNot(contains('//')));
      }
    });

    test('Windows without LOCALAPPDATA falls back to support/cache', () async {
      final temp = await createTempDir('spigaa-location-test');
      final support = Directory('${temp.path}/support');

      final location = CacheLocation(
        applicationSupportDirectory: () async => support,
        environment: const {},
        isWindows: () => true,
        isLinux: () => false,
        isIOS: () => false,
        excludeFromBackup: (_) async {},
        restrictPermissions: (_) async {},
      );

      final root = await location.resolveRoot();

      expect(root.path, '${support.path}/cache');
      expect(await root.exists(), isTrue);
    });

    test(
      'Windows with empty LOCALAPPDATA falls back to support/cache',
      () async {
        final temp = await createTempDir('spigaa-location-test');
        final support = Directory('${temp.path}/support');

        final location = CacheLocation(
          applicationSupportDirectory: () async => support,
          environment: const {'LOCALAPPDATA': ''},
          isWindows: () => true,
          isLinux: () => false,
          isIOS: () => false,
          excludeFromBackup: (_) async {},
          restrictPermissions: (_) async {},
        );

        final root = await location.resolveRoot();

        expect(root.path, '${support.path}/cache');
        expect(await root.exists(), isTrue);
      },
    );

    test('non-Windows resolves support/cache', () async {
      final temp = await createTempDir('spigaa-location-test');
      final support = Directory('${temp.path}/support');

      final location = CacheLocation(
        applicationSupportDirectory: () async => support,
        environment: const {'LOCALAPPDATA': '/ignored'},
        isWindows: () => false,
        isLinux: () => false,
        isIOS: () => false,
        excludeFromBackup: (_) async {},
        restrictPermissions: (_) async {},
      );

      final root = await location.resolveRoot();

      expect(root.path, '${support.path}/cache');
      expect(await root.exists(), isTrue);
    });

    test('null support directory throws StateError', () async {
      final location = CacheLocation(
        applicationSupportDirectory: () async => null,
        environment: const {},
        isWindows: () => false,
        isLinux: () => false,
        isIOS: () => false,
        excludeFromBackup: (_) async {},
        restrictPermissions: (_) async {},
      );

      await expectLater(location.resolveRoot(), throwsA(isA<StateError>()));
    });

    test('creates nested missing parent directories', () async {
      final temp = await createTempDir('spigaa-location-test');
      final support = Directory('${temp.path}/deep/a');

      final location = CacheLocation(
        applicationSupportDirectory: () async => support,
        environment: const {},
        isWindows: () => false,
        isLinux: () => false,
        isIOS: () => false,
        excludeFromBackup: (_) async {},
        restrictPermissions: (_) async {},
      );

      final root = await location.resolveRoot();

      expect(root.path, '${temp.path}/deep/a/cache');
      expect(await root.exists(), isTrue);
      expect(await Directory('${temp.path}/deep').exists(), isTrue);
    });

    test('runs only the hook for the selected platform', () async {
      final temp = await createTempDir('spigaa-location-test');
      final support = Directory('${temp.path}/support');

      final iosRoots = <Directory>[];
      final ios = CacheLocation(
        applicationSupportDirectory: () async => support,
        environment: const {},
        isWindows: () => false,
        isLinux: () => false,
        isIOS: () => true,
        excludeFromBackup: (root) async => iosRoots.add(root),
        restrictPermissions: (_) async {
          fail('restrictPermissions must not run on iOS');
        },
      );
      final iosRoot = await ios.resolveRoot();
      expect(iosRoots, hasLength(1));
      expect(iosRoots.single.path, iosRoot.path);

      final linuxRoots = <Directory>[];
      final linux = CacheLocation(
        applicationSupportDirectory: () async => support,
        environment: const {},
        isWindows: () => false,
        isLinux: () => true,
        isIOS: () => false,
        excludeFromBackup: (_) async {
          fail('excludeFromBackup must not run on Linux');
        },
        restrictPermissions: (root) async => linuxRoots.add(root),
      );
      final linuxRoot = await linux.resolveRoot();
      expect(linuxRoots, hasLength(1));
      expect(linuxRoots.single.path, linuxRoot.path);

      var windowsHooks = 0;
      final windows = CacheLocation(
        applicationSupportDirectory: () async =>
            throw StateError('support directory must not be consulted'),
        environment: {'LOCALAPPDATA': '${temp.path}/local'},
        isWindows: () => true,
        isLinux: () => false,
        isIOS: () => false,
        excludeFromBackup: (_) async => windowsHooks++,
        restrictPermissions: (_) async => windowsHooks++,
      );
      final windowsRoot = await windows.resolveRoot();
      expect(windowsRoot.path, '${temp.path}/local/SPIGAA/cache');
      expect(windowsHooks, 0);
    });

    test('hook failures keep the root but leave the exclusion unset',
        () async {
      final temp = await createTempDir('spigaa-location-test');
      final support = Directory('${temp.path}/support');

      final ios = CacheLocation(
        applicationSupportDirectory: () async => support,
        environment: const {},
        isWindows: () => false,
        isLinux: () => false,
        isIOS: () => true,
        excludeFromBackup: (_) async =>
            throw StateError('host compaction failure'),
        restrictPermissions: (_) async {},
      );
      final iosRoot = await ios.resolveRoot();
      expect(iosRoot.path, '${support.path}/cache');
      expect(await iosRoot.exists(), isTrue);
      // The root is still usable for reading and deleting, but the guarantee
      // is not established: the caller must refuse to write.
      expect(await ios.isBackupExcluded(iosRoot), isFalse);

      final linux = CacheLocation(
        applicationSupportDirectory: () async => support,
        environment: const {},
        isWindows: () => false,
        isLinux: () => true,
        isIOS: () => false,
        excludeFromBackup: (_) async {},
        restrictPermissions: (_) async => throw StateError('chmod failure'),
      );
      final linuxRoot = await linux.resolveRoot();
      expect(linuxRoot.path, '${support.path}/cache');
      expect(await linuxRoot.exists(), isTrue);
      // Linux has no platform backup switch, so the guarantee holds there
      // even though the hardening failed.
      expect(await linux.isBackupExcluded(linuxRoot), isTrue);
    });

    test('default Linux hardening leaves the root at mode 700', () async {
      if (!Platform.isLinux) {
        return;
      }

      final temp = await createTempDir('spigaa-location-test');
      final support = Directory('${temp.path}/support');

      final location = CacheLocation(
        applicationSupportDirectory: () async => support,
        environment: const {},
        isWindows: () => false,
        isLinux: () => true,
        isIOS: () => false,
        excludeFromBackup: (_) async {},
      );

      final root = await location.resolveRoot();

      final stat = await Process.run('stat', ['-c', '%a', root.path]);
      expect(stat.exitCode, 0);
      expect((stat.stdout as String).trim(), '700');
    });

    test('two resolveRoot calls return the same path idempotently', () async {
      final temp = await createTempDir('spigaa-location-test');
      final support = Directory('${temp.path}/support');

      final location = CacheLocation(
        applicationSupportDirectory: () async => support,
        environment: const {},
        isWindows: () => false,
        isLinux: () => false,
        isIOS: () => false,
        excludeFromBackup: (_) async {},
        restrictPermissions: (_) async {},
      );

      final first = await location.resolveRoot();
      final second = await location.resolveRoot();

      expect(second.path, first.path);
      expect(await second.exists(), isTrue);
    });
  });

  group('CacheBackupExclusion', () {
    test('invokes excludeFromBackup with the root path', () async {
      final temp = await createTempDir('spigaa-location-test');
      final root = Directory('${temp.path}/cache');
      const channel = MethodChannel('student_portal/cache_backup');
      final calls = <MethodCall>[];

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call);
            return true;
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      });

      const exclusion = CacheBackupExclusion();
      await exclusion.exclude(root);

      expect(calls, hasLength(1));
      expect(calls.single.method, 'excludeFromBackup');
      expect(calls.single.arguments, equals({'path': root.path}));
    });

    test('fails when the host does not implement the channel', () async {
      final temp = await createTempDir('spigaa-location-test');
      final root = Directory('${temp.path}/cache');
      final channel = const MethodChannel('student_portal/cache_backup_test');
      final exclusion = CacheBackupExclusion(channel: channel);

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            throw MissingPluginException('no host implementation');
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      });

      await expectLater(
        exclusion.exclude(root),
        throwsA(isA<CacheBackupExclusionException>()),
      );
    });

    test('fails when the host reports an error', () async {
      final temp = await createTempDir('spigaa-location-test');
      final root = Directory('${temp.path}/cache');
      final channel = const MethodChannel('student_portal/cache_backup_test');
      final exclusion = CacheBackupExclusion(channel: channel);

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            throw PlatformException(code: 'unavailable');
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      });

      await expectLater(
        exclusion.exclude(root),
        throwsA(isA<CacheBackupExclusionException>()),
      );
    });

    test('fails when the host does not confirm the exclusion', () async {
      final temp = await createTempDir('spigaa-location-test');
      final root = Directory('${temp.path}/cache');
      final channel = const MethodChannel('student_portal/cache_backup_test');
      final exclusion = CacheBackupExclusion(channel: channel);

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async => false);
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      });

      await expectLater(
        exclusion.exclude(root),
        throwsA(isA<CacheBackupExclusionException>()),
      );
    });
  });
}

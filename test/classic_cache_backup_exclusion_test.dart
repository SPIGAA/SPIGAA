// iOS backup exclusion for the classic academic cache: path coverage across
// cache operations and the native MethodChannel bridge contract.

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:spigaa/data/cache/academic_cache.dart';
import 'package:spigaa/data/cache/classic_cache_backup_exclusion.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('cache excludes root, account, lock, temp, snapshot, and backup paths', () async {
    final temp = await Directory.systemTemp.createTemp('spigaa-backup-excl-');
    addTearDown(() => temp.delete(recursive: true));
    final excluded = <String>[];
    final cache = ClassicAcademicCache(
      rootDirectory: temp,
      excludePathsFromBackup: (paths) async => excluded.addAll(paths),
    );
    final scope = classicCacheAccountScope('alice');

    await cache.mutate(scope, (_) => const ClassicCacheUpdate(entries: {}));
    await cache.mutate(scope, (_) => const ClassicCacheUpdate(entries: {}));

    final paths = excluded.toSet();
    expect(paths, contains(temp.path));
    expect(paths, contains('${temp.path}/${ClassicAcademicCache.accountsDirName}'));
    expect(paths, contains(cache.accountDirectory(scope).path));
    expect(paths, contains(cache.accountLockFile(scope).path));
    expect(paths, contains('${cache.accountLockFile(scope).path}.guard'));
    expect(paths, contains(cache.snapshotFile(scope).path));
    expect(paths, contains(cache.backupFile(scope).path));
    expect(paths.any((path) => path.contains('.tmp.')), isTrue);
  });

  test('existing cache files are excluded when the cache is read', () async {
    final temp = await Directory.systemTemp.createTemp('spigaa-backup-existing-');
    addTearDown(() => temp.delete(recursive: true));
    final scope = classicCacheAccountScope('alice');
    final bootstrap = ClassicAcademicCache(rootDirectory: temp);
    await bootstrap.mutate(scope, (_) => const ClassicCacheUpdate(entries: {}));
    await bootstrap.withOperationLock(() async {});

    final excluded = <String>[];
    final cache = ClassicAcademicCache(
      rootDirectory: temp,
      excludePathsFromBackup: (paths) async => excluded.addAll(paths),
    );
    await cache.read(scope);
    await cache.withOperationLock(() async {});
    final lock = await cache.tryAcquireOperationLock();
    await lock?.release();

    expect(excluded, contains(cache.snapshotFile(scope).path));
    expect(excluded, contains(cache.accountLockFile(scope).path));
    expect(excluded, contains(cache.operationLockFile().path));
  });

  test('backup exclusion failures propagate and clean up temp files', () async {
    final temp = await Directory.systemTemp.createTemp('spigaa-backup-fail-');
    addTearDown(() => temp.delete(recursive: true));
    final cache = ClassicAcademicCache(
      rootDirectory: temp,
      excludePathsFromBackup: (paths) async {
        if (paths.any((path) => path.contains('.tmp.'))) {
          throw StateError('injected backup exclusion failure');
        }
      },
    );
    final scope = classicCacheAccountScope('alice');

    await expectLater(
      cache.mutate(scope, (_) => const ClassicCacheUpdate(entries: {})),
      throwsStateError,
    );
    expect(await cache.snapshotFile(scope).exists(), isFalse);
    final leftovers = await cache
        .accountDirectory(scope)
        .list()
        .where((entity) => entity.path.contains('.tmp.'))
        .toList();
    expect(leftovers, isEmpty);
  });

  test('iOS bridge sends every path to native code', () async {
    final calls = <MethodCall>[];
    const channel = MethodChannel(classicCacheBackupExclusionChannelName);
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    final excluder = IosClassicCacheBackupExcluder(
      channel: channel,
      platform: TargetPlatform.iOS,
    );
    await excluder.excludePaths(['/cache/root', '/cache/accounts/a/snapshot.json']);

    expect(calls, hasLength(1));
    expect(calls.single.method, 'excludeFromBackup');
    expect(calls.single.arguments, {
      'paths': ['/cache/root', '/cache/accounts/a/snapshot.json'],
    });
  });

  test('non-iOS platforms never invoke the native bridge', () async {
    var calls = 0;
    const channel = MethodChannel(classicCacheBackupExclusionChannelName);
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls++;
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    final excluder = IosClassicCacheBackupExcluder(
      channel: channel,
      platform: TargetPlatform.android,
    );
    await excluder.excludePaths(['/cache']);
    expect(calls, 0);
    expect(classicCacheBackupExcluder(platform: TargetPlatform.android), isNull);
    expect(classicCacheBackupExcluder(platform: TargetPlatform.iOS), isNotNull);
  });

  test('native failure or false result is not swallowed', () async {
    const channel = MethodChannel(classicCacheBackupExclusionChannelName);
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final excluder = IosClassicCacheBackupExcluder(
      channel: channel,
      platform: TargetPlatform.iOS,
    );

    messenger.setMockMethodCallHandler(channel, (call) async => false);
    await expectLater(excluder.excludePaths(['/cache']), throwsStateError);

    messenger.setMockMethodCallHandler(channel, (call) async {
      throw PlatformException(code: 'backup_exclusion_failed');
    });
    await expectLater(
      excluder.excludePaths(['/cache']),
      throwsA(isA<PlatformException>()),
    );
  });
}

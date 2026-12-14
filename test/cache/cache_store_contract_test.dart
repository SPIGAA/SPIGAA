// Contract tests for the CacheStore abstraction.
//
// These tests verify the exact behavior specified in the offline-cache
// plan §3, §11, §12. They are written against the fixed contract and
// must not be weakened if production code deviates — report the exact
// deviation instead.

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:student_portal/data/cache/cache_backup_exclusion.dart';
import 'package:student_portal/data/cache/cache_key.dart';
import 'package:student_portal/data/cache/cache_record.dart';
import 'package:student_portal/data/cache/cache_store.dart';

void main() {
  group('CacheKey', () {
    test('relativePath for unscoped key is grades.json', () {
      final key = CacheKey(accountKey: 'abc123', resource: 'grades');
      expect(key.relativePath, 'grades.json');
    });

    test('relativePath for scoped key is course/<id>.json', () {
      final key = CacheKey(
        accountKey: 'abc123',
        resource: 'course',
        scopeId: 'section-42',
      );
      expect(key.relativePath, 'course/section-42.json');
    });

    test('equality and hashCode treat identical triples as equal', () {
      final a = CacheKey(accountKey: 'abc123', resource: 'grades');
      final b = CacheKey(accountKey: 'abc123', resource: 'grades');
      expect(a, equals(b));
      expect(a.hashCode, equals(b.hashCode));
    });

    test('equality treats differing fields as unequal', () {
      final base = CacheKey(accountKey: 'abc123', resource: 'grades');
      final diffAccount = CacheKey(accountKey: 'def456', resource: 'grades');
      final diffResource = CacheKey(accountKey: 'abc123', resource: 'courses');
      final diffScope = CacheKey(
        accountKey: 'abc123',
        resource: 'course',
        scopeId: 'x',
      );
      final diffScope2 = CacheKey(
        accountKey: 'abc123',
        resource: 'course',
        scopeId: 'y',
      );

      expect(base, isNot(equals(diffAccount)));
      expect(base, isNot(equals(diffResource)));
      expect(base, isNot(equals(diffScope)));
      expect(diffScope, isNot(equals(diffScope2)));
    });

    test('toString never contains the account key', () {
      final key = CacheKey(
        accountKey: 'secret-account-key',
        resource: 'grades',
      );
      final str = key.toString();
      expect(str, isNot(contains('secret-account-key')));
      expect(str, contains('grades'));
    });

    test('toString never contains a scope identifier', () {
      final key = CacheKey(
        accountKey: 'abc123',
        resource: 'grades',
        scopeId: 'private-course-section-42',
      );
      expect(key.toString(), isNot(contains('private-course-section-42')));
      expect(key.toString(), contains('scoped'));
    });

    test('rejects empty segments with ArgumentError', () {
      expect(
        () => CacheKey(accountKey: '', resource: 'grades'),
        throwsArgumentError,
      );
      expect(
        () => CacheKey(accountKey: 'a', resource: ''),
        throwsArgumentError,
      );
      expect(
        () => CacheKey(accountKey: 'a', resource: 'course', scopeId: ''),
        throwsArgumentError,
      );
    });

    test('rejects path traversal ".." with ArgumentError', () {
      expect(
        () => CacheKey(accountKey: 'a', resource: '..', scopeId: 'x'),
        throwsArgumentError,
      );
      expect(
        () => CacheKey(accountKey: 'a', resource: 'course', scopeId: '..'),
        throwsArgumentError,
      );
    });

    test('rejects forward slash path separator with ArgumentError', () {
      expect(
        () => CacheKey(accountKey: 'a', resource: 'a/b', scopeId: 'x'),
        throwsArgumentError,
      );
      expect(
        () => CacheKey(accountKey: 'a', resource: 'course', scopeId: 'a/b'),
        throwsArgumentError,
      );
    });

    test('rejects backslash path separator with ArgumentError', () {
      expect(
        () => CacheKey(accountKey: 'a', resource: 'a\\b', scopeId: 'x'),
        throwsArgumentError,
      );
      expect(
        () => CacheKey(accountKey: 'a', resource: 'course', scopeId: 'a\\b'),
        throwsArgumentError,
      );
    });

    test('rejects leading dot with ArgumentError', () {
      expect(
        () => CacheKey(accountKey: 'a', resource: '.hidden', scopeId: 'x'),
        throwsArgumentError,
      );
      expect(
        () => CacheKey(accountKey: 'a', resource: 'course', scopeId: '.hidden'),
        throwsArgumentError,
      );
    });

    test('rejects control characters with ArgumentError', () {
      expect(
        () => CacheKey(accountKey: 'a', resource: 'grades\x00', scopeId: 'x'),
        throwsArgumentError,
      );
      expect(
        () => CacheKey(accountKey: 'a', resource: 'course', scopeId: 'x\x1f'),
        throwsArgumentError,
      );
    });
  });

  group('CacheEnvelope', () {
    final fixedTime = DateTime.utc(2026, 1, 1, 12, 0, 0);

    CacheEnvelope envelope({
      int schema = 1,
      String account = 'test-account',
      String resource = 'grades',
      String? scope,
      DateTime? storedAt,
      DateTime? validatedAt,
      String digest = 'sha256:abcdef',
      bool complete = true,
      Map<String, Object?> data = const {},
    }) {
      return CacheEnvelope(
        schema: schema,
        account: account,
        resource: resource,
        scope: scope,
        storedAt: storedAt ?? fixedTime,
        validatedAt: validatedAt ?? fixedTime,
        digest: digest,
        complete: complete,
        data: data,
      );
    }

    test('toJson/fromJson round-trip preserves all fields', () {
      final original = envelope(
        scope: 'section-1',
        data: {
          'string': 'value',
          'int': 42,
          'double': 3.14,
          'bool': true,
          'null': null,
          'list': [1, 2, 'three'],
          'nested': {'a': 1, 'b': 'two'},
        },
      );

      final json = original.toJson();
      final restored = CacheEnvelope.fromJson(json);

      expect(restored.schema, original.schema);
      expect(restored.account, original.account);
      expect(restored.resource, original.resource);
      expect(restored.scope, original.scope);
      expect(restored.digest, original.digest);
      expect(restored.complete, original.complete);
      expect(restored.data, original.data);
      // Timestamps compared by instant (millisecondsSinceEpoch)
      expect(
        restored.storedAt.millisecondsSinceEpoch,
        original.storedAt.millisecondsSinceEpoch,
      );
      expect(
        restored.validatedAt.millisecondsSinceEpoch,
        original.validatedAt.millisecondsSinceEpoch,
      );
    });

    test('round-trip preserves null scope', () {
      final original = envelope(scope: null);
      final json = original.toJson();
      final restored = CacheEnvelope.fromJson(json);
      expect(restored.scope, isNull);
    });

    test('timestamps survive as UTC epoch milliseconds', () {
      final utc = DateTime.utc(2026, 6, 15, 8, 30, 0);
      final local = utc.toLocal(); // Different representation, same instant
      final original = envelope(storedAt: utc, validatedAt: local);
      final json = original.toJson();
      final restored = CacheEnvelope.fromJson(json);

      expect(
        restored.storedAt.millisecondsSinceEpoch,
        utc.millisecondsSinceEpoch,
      );
      expect(
        restored.validatedAt.millisecondsSinceEpoch,
        local.millisecondsSinceEpoch,
      );
    });

    test('fromJson throws CacheDecodeException for missing schema', () {
      final json = {
        'account': 'a',
        'resource': 'grades',
        'storedAt': 1,
        'validatedAt': 1,
        'digest': 'x',
        'data': <String, Object?>{},
      };
      expect(
        () => CacheEnvelope.fromJson(json),
        throwsA(isA<CacheDecodeException>()),
      );
    });

    test('fromJson throws CacheDecodeException for schema 0', () {
      final json = {
        'schema': 0,
        'account': 'a',
        'resource': 'grades',
        'storedAt': 1,
        'validatedAt': 1,
        'digest': 'x',
        'data': <String, Object?>{},
      };
      expect(
        () => CacheEnvelope.fromJson(json),
        throwsA(isA<CacheDecodeException>()),
      );
    });

    test('fromJson throws CacheDecodeException for non-int schema', () {
      final json = {
        'schema': '1',
        'account': 'a',
        'resource': 'grades',
        'storedAt': 1,
        'validatedAt': 1,
        'digest': 'x',
        'data': <String, Object?>{},
      };
      expect(
        () => CacheEnvelope.fromJson(json),
        throwsA(isA<CacheDecodeException>()),
      );
    });

    test('fromJson throws CacheDecodeException for missing account', () {
      final json = {
        'schema': 1,
        'resource': 'grades',
        'storedAt': 1,
        'validatedAt': 1,
        'digest': 'x',
        'data': <String, Object?>{},
      };
      expect(
        () => CacheEnvelope.fromJson(json),
        throwsA(isA<CacheDecodeException>()),
      );
    });

    test('fromJson throws CacheDecodeException for non-string resource', () {
      final json = {
        'schema': 1,
        'account': 'a',
        'resource': 123,
        'storedAt': 1,
        'validatedAt': 1,
        'digest': 'x',
        'data': <String, Object?>{},
      };
      expect(
        () => CacheEnvelope.fromJson(json),
        throwsA(isA<CacheDecodeException>()),
      );
    });

    test('fromJson throws CacheDecodeException for data not a map', () {
      final json = {
        'schema': 1,
        'account': 'a',
        'resource': 'grades',
        'storedAt': 1,
        'validatedAt': 1,
        'digest': 'x',
        'data': 'not a map',
      };
      expect(
        () => CacheEnvelope.fromJson(json),
        throwsA(isA<CacheDecodeException>()),
      );
    });

    test('fromJson throws CacheDecodeException for non-int storedAt', () {
      final json = {
        'schema': 1,
        'account': 'a',
        'resource': 'grades',
        'storedAt': 'not int',
        'validatedAt': 1,
        'digest': 'x',
        'data': <String, Object?>{},
      };
      expect(
        () => CacheEnvelope.fromJson(json),
        throwsA(isA<CacheDecodeException>()),
      );
    });

    test('fromJson throws CacheDecodeException for non-bool complete', () {
      final json = {
        'schema': 1,
        'account': 'a',
        'resource': 'grades',
        'storedAt': 1,
        'validatedAt': 1,
        'digest': 'x',
        'complete': 'true',
        'data': <String, Object?>{},
      };
      expect(
        () => CacheEnvelope.fromJson(json),
        throwsA(isA<CacheDecodeException>()),
      );
    });

    test('fromJson throws CacheDecodeException for non-map argument', () {
      expect(
        () => CacheEnvelope.fromJson('not a map' as Object),
        throwsA(isA<CacheDecodeException>()),
      );
    });

    test('fromJson throws CacheDecodeException for unsupported schema (2)', () {
      final json = {
        'schema': 2,
        'account': 'a',
        'resource': 'grades',
        'storedAt': 1,
        'validatedAt': 1,
        'digest': 'x',
        'data': <String, Object?>{},
      };
      expect(
        () => CacheEnvelope.fromJson(json),
        throwsA(isA<CacheDecodeException>()),
      );
    });

    test('complete defaults to true when key is absent', () {
      final json = {
        'schema': 1,
        'account': 'a',
        'resource': 'grades',
        'storedAt': 1,
        'validatedAt': 1,
        'digest': 'x',
        'data': <String, Object?>{},
        // 'complete' key omitted
      };
      final restored = CacheEnvelope.fromJson(json);
      expect(restored.complete, isTrue);
    });

    test('CacheRecord.ageFrom computes exact duration from validatedAt', () {
      final validatedAt = DateTime.utc(2026, 1, 1, 12, 0, 0);
      final envelope = CacheEnvelope(
        schema: 1,
        account: 'a',
        resource: 'grades',
        storedAt: validatedAt,
        validatedAt: validatedAt,
        digest: 'x',
        data: {},
      );
      final record = CacheRecord<String>(value: 'test', envelope: envelope);
      final now = DateTime.utc(2026, 1, 1, 12, 5, 30); // 5m30s later
      final age = record.ageFrom(now);
      expect(age, equals(const Duration(minutes: 5, seconds: 30)));
    });

    test('CacheRecord.ageFrom uses validatedAt even when storedAt differs', () {
      final storedAt = DateTime.utc(2026, 1, 1, 10, 0, 0); // 2 hours earlier
      final validatedAt = DateTime.utc(2026, 1, 1, 12, 0, 0);
      final envelope = CacheEnvelope(
        schema: 1,
        account: 'a',
        resource: 'grades',
        storedAt: storedAt,
        validatedAt: validatedAt,
        digest: 'x',
        data: {},
      );
      final record = CacheRecord<String>(value: 'test', envelope: envelope);
      final now = DateTime.utc(
        2026,
        1,
        1,
        12,
        5,
        30,
      ); // 5m30s after validatedAt
      final age = record.ageFrom(now);
      expect(age, equals(const Duration(minutes: 5, seconds: 30)));
      // Verify it does NOT use storedAt (which would give 2h5m30s)
      expect(age, isNot(equals(now.difference(storedAt))));
    });
  });

  group('FileCacheStore (real temp directory)', () {
    late Directory tempRoot;
    late String accountKey;
    late Future<Directory> Function() resolveRoot;

    setUp(() async {
      tempRoot = await Directory.systemTemp.createTemp('spigaa-cache-test');
      accountKey = 'test-account-key';
      resolveRoot = () async => tempRoot;
    });

    tearDown(() async {
      if (await tempRoot.exists()) {
        await tempRoot.delete(recursive: true);
      }
    });

    CacheEnvelope testEnvelope({
      String resource = 'grades',
      String? scope,
      String digest = 'sha256:test',
      Map<String, Object?> data = const {},
      String? account,
    }) {
      final fixed = DateTime.utc(2026, 1, 1);
      return CacheEnvelope(
        schema: 1,
        account: account ?? accountKey,
        resource: resource,
        scope: scope,
        storedAt: fixed,
        validatedAt: fixed,
        digest: digest,
        complete: true,
        data: data,
      );
    }

    /// Writes raw content to a file, creating parent directories if needed.
    Future<File> writeRaw(String path, String content) async {
      final file = File(path);
      await file.parent.create(recursive: true);
      await file.writeAsString(content);
      return file;
    }

    CacheKey makeKey(String resource, {String? scopeId}) {
      return CacheKey(
        accountKey: accountKey,
        resource: resource,
        scopeId: scopeId,
      );
    }

    String diskPath(CacheKey key) {
      return '${tempRoot.path}/$accountKey/${key.relativePath}';
    }

    test('write then read returns an equal envelope', () async {
      final store = FileCacheStore(resolveRoot: resolveRoot);
      final key = makeKey('grades');
      final env = testEnvelope();

      await store.write(key, env);
      final read = await store.read(key);

      expect(read, isNotNull);
      expect(read!.account, env.account);
      expect(read.resource, env.resource);
      expect(read.scope, env.scope);
      expect(read.digest, env.digest);
      expect(read.complete, env.complete);
      expect(read.data, env.data);
      expect(
        read.storedAt.millisecondsSinceEpoch,
        env.storedAt.millisecondsSinceEpoch,
      );
      expect(
        read.validatedAt.millisecondsSinceEpoch,
        env.validatedAt.millisecondsSinceEpoch,
      );
    });

    test('second write replaces value and leaves no .bak behind', () async {
      final store = FileCacheStore(resolveRoot: resolveRoot);
      final key = makeKey('grades');
      final env1 = testEnvelope(digest: 'digest1');
      final env2 = testEnvelope(digest: 'digest2');

      await store.write(key, env1);
      await store.write(key, env2);

      final read = await store.read(key);
      expect(read!.digest, 'digest2');

      final targetFile = File(diskPath(key));
      final bakFile = File('${diskPath(key)}.bak');
      expect(await targetFile.exists(), isTrue);
      expect(await bakFile.exists(), isFalse);
    });

    test(
      'an invalidation after the backup rename preserves the committed value',
      () async {
        final store = FileCacheStore(
          resolveRoot: resolveRoot,
          backupExclusionProbe: (_) async => true,
        );
        final key = makeKey('grades');
        final original = testEnvelope(digest: 'original');
        final replacement = testEnvelope(digest: 'replacement');
        await store.write(key, original);

        final bak = File('${diskPath(key)}.bak');
        // The .bak file exists only after the committed document was moved
        // aside. Returning false then simulates an invalidation during the
        // final commit window: the replacement must not replace the value.
        await store.write(
          key,
          replacement,
          mayWrite: () => !bak.existsSync(),
        );

        final read = await store.read(key);
        expect(read, isNotNull);
        expect(read!.digest, 'original');
        expect(await File('${diskPath(key)}.tmp').exists(), isFalse);
      },
    );

    test(
      'an invalidation during the final rename restores the committed value',
      () async {
        final store = FileCacheStore(
          resolveRoot: resolveRoot,
          backupExclusionProbe: (_) async => true,
        );
        final key = makeKey('grades');
        final original = testEnvelope(digest: 'original');
        final replacement = testEnvelope(digest: 'replacement');
        await store.write(key, original);

        final target = File(diskPath(key));
        final bak = File('${diskPath(key)}.bak');
        // The only moment when both files exist is after the replacement was
        // renamed into place and before .bak is deleted. Returning false then
        // simulates invalidation while that final rename was still pending.
        await store.write(
          key,
          replacement,
          mayWrite: () => !(target.existsSync() && bak.existsSync()),
        );

        final read = await store.read(key);
        expect(read, isNotNull);
        expect(read!.digest, 'original');
        expect(await target.exists(), isTrue);
        expect(await bak.exists(), isFalse);
        expect(await File('${diskPath(key)}.tmp').exists(), isFalse);
      },
    );

    test('read of missing key returns null', () async {
      final store = FileCacheStore(resolveRoot: resolveRoot);
      final key = makeKey('grades');

      final read = await store.read(key);
      expect(read, isNull);
    });

    test(
      'corrupt target file makes read return null and deletes corrupt file',
      () async {
        final store = FileCacheStore(resolveRoot: resolveRoot);
        final key = makeKey('grades');
        final targetPath = diskPath(key);

        // Write garbage directly to the target file.
        await writeRaw(targetPath, 'not json');

        final read = await store.read(key);
        expect(read, isNull);

        // Corrupt file should be deleted.
        expect(await File(targetPath).exists(), isFalse);
      },
    );

    test(
      'schema mismatch on disk makes read return null and deletes file',
      () async {
        final store = FileCacheStore(resolveRoot: resolveRoot);
        final key = makeKey('grades');
        final targetPath = diskPath(key);

        // Write a valid envelope but with schema 2 (unsupported).
        await writeRaw(
          targetPath,
          '{"schema":2,"account":"$accountKey","resource":"grades",'
          '"storedAt":1767225600000,"validatedAt":1767225600000,'
          '"digest":"test","complete":true,"data":{}}',
        );

        final read = await store.read(key);
        expect(read, isNull);

        // File should be deleted (schema mismatch = cache miss).
        expect(await File(targetPath).exists(), isFalse);
      },
    );

    test('non-object top-level JSON on disk makes read return null and deletes file', () async {
      final store = FileCacheStore(resolveRoot: resolveRoot);
      final key = makeKey('grades');
      final targetPath = diskPath(key);

      // Test array, string, and number as top-level JSON values.
      for (final content in <String>['[1, 2]', '"text"', '42']) {
        await writeRaw(targetPath, content);

        final read = await store.read(key);
        expect(read, isNull, reason: 'read should return null for $content');

        // File should be deleted.
        expect(
          await File(targetPath).exists(),
          isFalse,
          reason: 'file should be deleted for $content',
        );
      }
    });

    test(
      'corrupt target with valid .bak promotes .bak and removes it',
      () async {
        final store = FileCacheStore(resolveRoot: resolveRoot);
        final key = makeKey('grades');
        final targetPath = diskPath(key);
        final bakPath = '$targetPath.bak';

        // Write a valid envelope as .bak
        await writeRaw(
          bakPath,
          '{"schema":1,"account":"$accountKey","resource":"grades",'
          '"storedAt":1767225600000,"validatedAt":1767225600000,'
          '"digest":"bak-digest","complete":true,"data":{}}',
        );

        // Write garbage as target
        await writeRaw(targetPath, 'not json');

        final read = await store.read(key);
        expect(read, isNotNull);
        expect(read!.digest, 'bak-digest');

        // Target should now exist with promoted content, .bak gone.
        expect(await File(targetPath).exists(), isTrue);
        expect(await File(bakPath).exists(), isFalse);
      },
    );

    test('missing target with valid .bak promotes and returns it', () async {
      final store = FileCacheStore(resolveRoot: resolveRoot);
      final key = makeKey('grades');
      final targetPath = diskPath(key);
      final bakPath = '$targetPath.bak';

      // Write a valid envelope as .bak only
      await writeRaw(
        bakPath,
        '{"schema":1,"account":"$accountKey","resource":"grades",'
        '"storedAt":1767225600000,"validatedAt":1767225600000,'
        '"digest":"promoted-digest","complete":true,"data":{}}',
      );

      final read = await store.read(key);
      expect(read, isNotNull);
      expect(read!.digest, 'promoted-digest');

      // Target should now exist, .bak gone.
      expect(await File(targetPath).exists(), isTrue);
      expect(await File(bakPath).exists(), isFalse);
    });

    test('delete removes both target and .bak, idempotent', () async {
      final store = FileCacheStore(resolveRoot: resolveRoot);
      final key = makeKey('grades');
      final targetPath = diskPath(key);
      final bakPath = '$targetPath.bak';

      await store.write(key, testEnvelope());
      // Create a .bak manually
      await writeRaw(bakPath, 'bak content');

      await store.delete(key);
      expect(await File(targetPath).exists(), isFalse);
      expect(await File(bakPath).exists(), isFalse);

      // Idempotent: second delete succeeds silently.
      await store.delete(key);
      expect(await File(targetPath).exists(), isFalse);
    });

    test(
      'list returns only requested account keys, excludes .tmp/.bak, sorted',
      () async {
        final store = FileCacheStore(resolveRoot: resolveRoot);
        final otherAccount = 'other-account';
        final otherRoot = Directory('${tempRoot.path}/$otherAccount');
        await otherRoot.create(recursive: true);

        // Write keys for our account
        await store.write(makeKey('grades'), testEnvelope(resource: 'grades'));
        await store.write(
          makeKey('course', scopeId: 'sec1'),
          testEnvelope(resource: 'course', scope: 'sec1'),
        );
        await store.write(
          makeKey('course', scopeId: 'sec2'),
          testEnvelope(resource: 'course', scope: 'sec2'),
        );

        // Create stray files for our account
        final ourDir = Directory('${tempRoot.path}/$accountKey');
        await writeRaw('${ourDir.path}/stray.tmp', 'tmp');
        await writeRaw('${ourDir.path}/grades.json.bak', 'bak');
        await writeRaw('${ourDir.path}/random.txt', 'ignore');

        // Write a key for the other account
        final otherStore = FileCacheStore(resolveRoot: () async => otherRoot);
        await otherStore.write(
          CacheKey(accountKey: otherAccount, resource: 'grades'),
          testEnvelope(account: otherAccount, resource: 'grades'),
        );

        final listed = await store.list(accountKey);
        expect(listed.length, 3);
        expect(listed[0].resource, 'course');
        expect(listed[0].scopeId, 'sec1');
        expect(listed[1].resource, 'course');
        expect(listed[1].scopeId, 'sec2');
        expect(listed[2].resource, 'grades');
        expect(listed[2].scopeId, isNull);
      },
    );

    test(
      'purgeAccount deletes only that account directory, idempotent',
      () async {
        final store = FileCacheStore(resolveRoot: resolveRoot);
        final otherAccount = 'other-account';
        final otherRoot = Directory('${tempRoot.path}/$otherAccount');
        await otherRoot.create(recursive: true);

        await store.write(makeKey('grades'), testEnvelope(resource: 'grades'));
        await store.write(
          makeKey('course', scopeId: 'sec1'),
          testEnvelope(resource: 'course', scope: 'sec1'),
        );

        final otherStore = FileCacheStore(resolveRoot: () async => otherRoot);
        await otherStore.write(
          CacheKey(accountKey: otherAccount, resource: 'grades'),
          testEnvelope(account: otherAccount, resource: 'grades'),
        );

        // Both accounts have data
        expect(
          await Directory('${tempRoot.path}/$accountKey').exists(),
          isTrue,
        );
        expect(
          await Directory('${tempRoot.path}/$otherAccount').exists(),
          isTrue,
        );

        await store.purgeAccount(accountKey);

        expect(
          await Directory('${tempRoot.path}/$accountKey').exists(),
          isFalse,
        );
        expect(
          await Directory('${tempRoot.path}/$otherAccount').exists(),
          isTrue,
        );

        // Idempotent
        await store.purgeAccount(accountKey);
        expect(
          await Directory('${tempRoot.path}/$accountKey').exists(),
          isFalse,
        );
      },
    );

    test('sweep deletes stray .tmp files and promotes orphan .bak', () async {
      final store = FileCacheStore(resolveRoot: resolveRoot);
      final key = makeKey('grades');
      final targetPath = diskPath(key);
      final bakPath = '$targetPath.bak';
      final tmpPath = '$targetPath.tmp';

      // Create stray .tmp
      await writeRaw(tmpPath, 'temp content');
      // Create orphan .bak (no target)
      await writeRaw(
        bakPath,
        '{"schema":1,"account":"$accountKey","resource":"grades",'
        '"storedAt":1767225600000,"validatedAt":1767225600000,'
        '"digest":"swept-digest","complete":true,"data":{}}',
      );

      await store.sweep();

      // .tmp gone, .bak promoted to target
      expect(await File(tmpPath).exists(), isFalse);
      expect(await File(bakPath).exists(), isFalse);
      expect(await File(targetPath).exists(), isTrue);

      final read = await store.read(key);
      expect(read!.digest, 'swept-digest');
    });

    test('sweep deletes .bak when valid target exists beside it', () async {
      final store = FileCacheStore(resolveRoot: resolveRoot);
      final key = makeKey('grades');
      final targetPath = diskPath(key);
      final bakPath = '$targetPath.bak';

      // Write valid target
      await store.write(key, testEnvelope(digest: 'target-digest'));
      // Create old .bak
      await writeRaw(
        bakPath,
        '{"schema":1,"account":"$accountKey","resource":"grades",'
        '"storedAt":1767225600000,"validatedAt":1767225600000,'
        '"digest":"old-bak","complete":true,"data":{}}',
      );

      await store.sweep();

      expect(await File(targetPath).exists(), isTrue);
      expect(await File(bakPath).exists(), isFalse);

      final read = await store.read(key);
      expect(read!.digest, 'target-digest');
    });

    test('write rejects envelope with mismatched account', () async {
      final store = FileCacheStore(resolveRoot: resolveRoot);
      final key = makeKey('grades');
      final env = testEnvelope(); // account = accountKey

      // Tamper with envelope account
      final badEnv = CacheEnvelope(
        schema: env.schema,
        account: 'different-account',
        resource: env.resource,
        scope: env.scope,
        storedAt: env.storedAt,
        validatedAt: env.validatedAt,
        digest: env.digest,
        complete: env.complete,
        data: env.data,
      );

      await expectLater(
        store.write(key, badEnv),
        throwsA(isA<ArgumentError>()),
      );

      // No file should have been created
      expect(await File(diskPath(key)).exists(), isFalse);
    });

    test('20 concurrent writes to same key leave a valid file with one written value', () async {
      final store = FileCacheStore(resolveRoot: resolveRoot);
      final key = makeKey('grades');

      final futures = <Future<void>>[];
      for (int i = 0; i < 20; i++) {
        final env = testEnvelope(digest: 'digest-$i', data: {'index': i});
        futures.add(store.write(key, env));
      }
      await Future.wait(futures);

      final read = await store.read(key);
      expect(read, isNotNull);
      // The digest should be one of the written values
      final writtenDigests = List.generate(20, (i) => 'digest-$i');
      expect(writtenDigests, contains(read!.digest));

      // File should parse without error (already validated by read)
      expect(read.data['index'], isA<int>());
    });

    test('resolveRoot is not called more than once when it returns the same directory', () async {
      int resolveCount = 0;
      final root = tempRoot;
      Future<Directory> countingResolve() async {
        resolveCount++;
        return root;
      }

      final store = FileCacheStore(resolveRoot: countingResolve);
      final key = makeKey('grades');

      // Multiple operations should only call resolveRoot once
      await store.write(key, testEnvelope());
      await store.read(key);
      await store.list(accountKey);
      await store.delete(key);

      expect(resolveCount, 1);
    });
  });

  group('FileCacheStore backup exclusion', () {
    late Directory tempRoot;
    late Future<Directory> Function() resolveRoot;

    setUp(() async {
      tempRoot = await Directory.systemTemp.createTemp('spigaa-cache-test');
      resolveRoot = () async => tempRoot;
    });

    tearDown(() async {
      if (await tempRoot.exists()) {
        await tempRoot.delete(recursive: true);
      }
    });

    CacheKey makeKey() =>
        CacheKey(accountKey: 'test-account-key', resource: 'grades');

    CacheEnvelope envelope() => CacheEnvelope(
      schema: 1,
      account: 'test-account-key',
      resource: 'grades',
      scope: null,
      storedAt: DateTime.utc(2026, 1, 1),
      validatedAt: DateTime.utc(2026, 1, 1),
      digest: 'sha256:test',
      complete: true,
      data: const {},
    );

    test('a write is refused while the exclusion is not established', () async {
      final store = FileCacheStore(
        resolveRoot: resolveRoot,
        backupExclusionProbe: (_) async => false,
      );

      await expectLater(
        store.write(makeKey(), envelope()),
        throwsA(isA<CacheBackupExclusionException>()),
      );

      // Nothing reached the disk: no academic data may be stored while the
      // platform may still copy the directory into a backup.
      expect(
        await File('${tempRoot.path}/test-account-key/grades.json').exists(),
        isFalse,
      );
    });

    test('a write is allowed once the exclusion is established', () async {
      final store = FileCacheStore(
        resolveRoot: resolveRoot,
        backupExclusionProbe: (_) async => true,
      );

      await store.write(makeKey(), envelope());

      expect(await store.read(makeKey()), isNotNull);
    });

    test('reads and deletions stay available while writes are refused',
        () async {
      // The data that is already on the disk was written while the guarantee
      // held; it must stay readable and removable.
      final permissive = FileCacheStore(resolveRoot: resolveRoot);
      await permissive.write(makeKey(), envelope());

      final store = FileCacheStore(
        resolveRoot: resolveRoot,
        backupExclusionProbe: (_) async => false,
      );

      expect(await store.read(makeKey()), isNotNull);
      await store.delete(makeKey());
      expect(await store.read(makeKey()), isNull);
    });

    test('the probe is consulted before the first byte is written', () async {
      var probes = 0;
      final store = FileCacheStore(
        resolveRoot: resolveRoot,
        backupExclusionProbe: (_) async {
          probes++;
          return true;
        },
      );

      await store.write(makeKey(), envelope());

      expect(probes, greaterThanOrEqualTo(1));
    });

    test(
      'invalidated write after backup preflight creates no account dir',
      () async {
        final preflight = Completer<void>();
        final release = Completer<void>();
        final store = FileCacheStore(
          resolveRoot: resolveRoot,
          backupExclusionProbe: (_) async {
            preflight.complete();
            await release.future;
            return true;
          },
        );
        var current = true;
        final pending = store.write(
          makeKey(),
          envelope(),
          mayWrite: () => current,
        );

        await preflight.future;
        current = false;
        release.complete();
        await pending;

        expect(
          await Directory('${tempRoot.path}/test-account-key').exists(),
          isFalse,
        );
      },
    );
  });
}

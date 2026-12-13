// Tests for the account-scoped typed cache repository (plan §1.3, §4, §6.1).

import 'package:flutter_test/flutter_test.dart';

import 'package:student_portal/data/cache/cache_codec.dart';
import 'package:student_portal/data/cache/cache_key.dart';
import 'package:student_portal/data/cache/cache_record.dart';
import 'package:student_portal/data/cache/cache_repository.dart';

import 'fake_cache_store.dart';

class _TextCodec implements CacheCodec<String> {
  const _TextCodec();

  @override
  String get resource => 'text';

  @override
  Map<String, Object?> encode(String value) => <String, Object?>{'text': value};

  @override
  String decode(Map<String, Object?> json) => json['text']! as String;

  @override
  String digest(String value) => digestOf(encode(value));
}

const _codec = _TextCodec();

void main() {
  late FakeCacheStore store;
  late String? account;
  late DateTime now;
  late CacheRepository repository;

  setUp(() {
    store = FakeCacheStore();
    account = 'account-a';
    now = DateTime.utc(2026, 1, 1);
    repository = CacheRepository(
      store: store,
      accountKey: () => account,
      clock: () => now,
    );
  });

  test('no cache access happens before the account is bound', () async {
    account = null;
    final write = await repository.write(
      resource: 'text',
      codec: _codec,
      value: 'secret',
    );
    expect(write, isNull);
    expect(await repository.read(resource: 'text', codec: _codec), isNull);
    expect(store.log, isEmpty);
  });

  test('account changes never expose the previous account data', () async {
    await repository.write(resource: 'text', codec: _codec, value: 'a');
    expect(await repository.read(resource: 'text', codec: _codec), isNotNull);

    account = 'account-b';
    expect(await repository.read(resource: 'text', codec: _codec), isNull);
  });

  test(
    'a write in another account does not read the first account value',
    () async {
      await repository.write(resource: 'text', codec: _codec, value: 'a');
      account = 'account-b';
      final write = await repository.write(
        resource: 'text',
        codec: _codec,
        value: 'b',
      );
      expect(write?.previousDigest, isNull);
      expect(write?.isFirstWrite, isTrue);
    },
  );

  test(
    'an incomplete envelope is treated as a miss and never deleted',
    () async {
      final key = CacheKey(accountKey: account!, resource: 'text');
      store.seed(
        key,
        CacheEnvelope(
          account: account!,
          resource: 'text',
          storedAt: now,
          validatedAt: now,
          digest: 'digest',
          complete: false,
          data: const <String, Object?>{'text': 'a'},
        ),
      );

      expect(await repository.read(resource: 'text', codec: _codec), isNull);
      expect(store.entries, contains(key));
    },
  );

  test('a corrupt payload is a miss and does not remove the file', () async {
    final key = CacheKey(accountKey: account!, resource: 'text');
    store.seed(
      key,
      CacheEnvelope(
        account: account!,
        resource: 'text',
        storedAt: now,
        validatedAt: now,
        digest: 'digest',
        complete: true,
        data: const <String, Object?>{'unexpected': 'shape'},
      ),
    );

    expect(await repository.read(resource: 'text', codec: _codec), isNull);
    expect(store.entries, contains(key));
  });

  test('age past the max trusted age never deletes the stored value', () async {
    await repository.write(resource: 'text', codec: _codec, value: 'a');
    now = now.add(const Duration(days: 45));

    final first = await repository.read(resource: 'text', codec: _codec);
    final second = await repository.read(resource: 'text', codec: _codec);

    expect(first, isNotNull);
    expect(second, isNotNull);
    expect(store.entries, hasLength(1));
  });

  test('an invalid scope cannot form a key and writes nothing', () async {
    final write = await repository.write(
      resource: 'text',
      codec: _codec,
      value: 'a',
      scope: '../escape',
    );
    expect(write, isNull);
    expect(store.entries, isEmpty);
  });
}

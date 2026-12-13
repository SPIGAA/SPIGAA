// Tests for the single-resource sync engine (plan §6.1–§6.4).

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';

import 'package:student_portal/data/cache/cache_codec.dart';
import 'package:student_portal/data/cache/cache_repository.dart';
import 'package:student_portal/data/sync/resource_spec.dart';
import 'package:student_portal/data/sync/sync_engine.dart';
import 'package:student_portal/data/sync/sync_state.dart';

import '../cache/fake_cache_store.dart';

class _MapCodec implements CacheCodec<Map<String, Object?>> {
  const _MapCodec();

  @override
  String get resource => 'test';

  @override
  Map<String, Object?> encode(Map<String, Object?> value) => <String, Object?>{
    'value': value['value'],
  };

  @override
  Map<String, Object?> decode(Map<String, Object?> json) => <String, Object?>{
    'value': json['value'],
  };

  @override
  String digest(Map<String, Object?> value) => digestOf(encode(value));
}

class _LeakyCodec extends _MapCodec {
  const _LeakyCodec();

  @override
  Map<String, Object?> encode(Map<String, Object?> value) => <String, Object?>{
    'value': value['value'],
    'javax.faces.ViewState': 'x',
  };
}

const _codec = _MapCodec();
const _spec = ResourceSpec<Map<String, Object?>>(
  id: 'test',
  codec: _codec,
  softTtl: Duration(hours: 1),
  maxTrustedAge: Duration(hours: 2),
);

void main() {
  late FakeCacheStore store;
  late String? account;
  late DateTime now;
  late CacheRepository repository;
  late SyncEngine engine;

  setUp(() {
    store = FakeCacheStore();
    account = 'account-a';
    now = DateTime.utc(2026, 1, 1);
    repository = CacheRepository(
      store: store,
      accountKey: () => account,
      clock: () => now,
    );
    engine = SyncEngine(repository: repository);
  });

  test('a successful fetch is persisted and published', () async {
    final result = await engine.run(
      spec: _spec,
      fetch: () async => <String, Object?>{'value': 'a'},
    );

    expect(result.outcome, SyncOutcome.success);
    expect(result.value, <String, Object?>{'value': 'a'});
    expect(result.firstWrite, isTrue);
    expect(result.changed, isFalse);
    expect(store.writeCount, 1);

    final record = await repository.read(resource: _spec.id, codec: _codec);
    expect(record?.value, <String, Object?>{'value': 'a'});
    expect(record?.validatedAt, now);
  });

  test(
    'an identical value is reported as unchanged; a new value as changed',
    () async {
      await engine.run(
        spec: _spec,
        fetch: () async => <String, Object?>{'value': 'a'},
      );
      now = now.add(const Duration(minutes: 1));

      final unchanged = await engine.run(
        spec: _spec,
        fetch: () async => <String, Object?>{'value': 'a'},
      );
      expect(unchanged.outcome, SyncOutcome.unchanged);
      expect(unchanged.changed, isFalse);

      final changed = await engine.run(
        spec: _spec,
        fetch: () async => <String, Object?>{'value': 'b'},
      );
      expect(changed.outcome, SyncOutcome.success);
      expect(changed.changed, isTrue);
      expect(changed.firstWrite, isFalse);
    },
  );

  test(
    'a failed fetch keeps the previous value and never marks it fresh',
    () async {
      await engine.run(
        spec: _spec,
        fetch: () async => <String, Object?>{'value': 'a'},
      );
      final previous = await repository.read(resource: _spec.id, codec: _codec);

      final result = await engine.run(
        spec: _spec,
        fetch: () async => throw TimeoutException('offline'),
      );

      expect(result.outcome, SyncOutcome.offline);
      expect(result.value, isNull);
      expect(result.succeeded, isFalse);
      final kept = await repository.read(resource: _spec.id, codec: _codec);
      expect(kept?.value, previous?.value);
      expect(kept?.digest, previous?.digest);
    },
  );

  test(
    'cancellation before the fetch issues no request and writes nothing',
    () async {
      var fetched = false;
      final result = await engine.run(
        spec: _spec,
        isStale: () => true,
        fetch: () async {
          fetched = true;
          return <String, Object?>{'value': 'a'};
        },
      );

      expect(fetched, isFalse);
      expect(result.outcome, SyncOutcome.cancelled);
      expect(store.writeCount, 0);
    },
  );

  test('an account change during the fetch discards the result', () async {
    final result = await engine.run(
      spec: _spec,
      fetch: () async {
        account = null;
        return <String, Object?>{'value': 'a'};
      },
    );

    expect(result.outcome, SyncOutcome.cancelled);
    expect(store.writeCount, 0);
  });

  test('an incomplete value never replaces the previous cache', () async {
    final spec = ResourceSpec<Map<String, Object?>>(
      id: 'test',
      codec: _codec,
      softTtl: const Duration(hours: 1),
      maxTrustedAge: const Duration(hours: 2),
      isComplete: (value) => value['value'] == 'complete',
    );
    await engine.run(
      spec: spec,
      fetch: () async => <String, Object?>{'value': 'complete'},
    );
    final previous = await repository.read(resource: spec.id, codec: _codec);

    final result = await engine.run(
      spec: spec,
      fetch: () async => <String, Object?>{'value': 'incomplete'},
    );

    expect(result.outcome, SyncOutcome.incomplete);
    expect(result.value, isNull);
    final kept = await repository.read(resource: spec.id, codec: _codec);
    expect(kept?.value, previous?.value);
    expect(store.writeCount, 1);
  });

  test('a persistence failure does not publish the fetched value', () async {
    store.failNextWrite = true;

    final result = await engine.run(
      spec: _spec,
      fetch: () async => <String, Object?>{'value': 'a'},
    );

    expect(result.outcome, SyncOutcome.persistenceError);
    expect(result.value, isNull);
    expect(store.entries, isEmpty);
  });

  test(
    'a payload containing JSF form state is rejected before writing',
    () async {
      const spec = ResourceSpec<Map<String, Object?>>(
        id: 'test',
        codec: _LeakyCodec(),
        softTtl: Duration(hours: 1),
        maxTrustedAge: Duration(hours: 2),
      );

      final result = await engine.run(
        spec: spec,
        fetch: () async => <String, Object?>{'value': 'a'},
      );

      expect(result.outcome, SyncOutcome.formatError);
      expect(result.value, isNull);
      expect(store.entries, isEmpty);
    },
  );

  test('authoritative empty writes and clears the previous list', () async {
    const listCodec = _ListCodec();
    const spec = ResourceSpec<List<String>>(
      id: 'list',
      codec: listCodec,
      softTtl: Duration(hours: 1),
      maxTrustedAge: Duration(hours: 2),
    );
    await engine.run(spec: spec, fetch: () async => <String>['a']);

    final result = await engine.run(spec: spec, fetch: () async => <String>[]);

    expect(result.outcome, SyncOutcome.authoritativeEmpty);
    expect(result.value, isEmpty);
    final record = await repository.read(resource: spec.id, codec: listCodec);
    expect(record?.value, isEmpty);
  });

  test('readAll returns every scoped record sorted by scope', () async {
    await repository.write(
      resource: 'graded',
      codec: const _GradeCodec(),
      value: 'b',
      scope: 'section-b',
    );
    await repository.write(
      resource: 'graded',
      codec: const _GradeCodec(),
      value: 'a',
      scope: 'section-a',
    );

    final records = await repository.readAll(
      resource: 'graded',
      codec: const _GradeCodec(),
    );
    expect(records.map((record) => record.scope), <String>[
      'section-a',
      'section-b',
    ]);
  });
}

class _ListCodec implements CacheCodec<List<String>> {
  const _ListCodec();

  @override
  String get resource => 'list';

  @override
  Map<String, Object?> encode(List<String> value) => <String, Object?>{
    'items': value,
  };

  @override
  List<String> decode(Map<String, Object?> json) =>
      (json['items']! as List<Object?>).cast<String>();

  @override
  String digest(List<String> value) => digestOf(encode(value));
}

class _GradeCodec implements CacheCodec<String> {
  const _GradeCodec();

  @override
  String get resource => 'graded';

  @override
  Map<String, Object?> encode(String value) => <String, Object?>{
    'value': value,
  };

  @override
  String decode(Map<String, Object?> json) => json['value']! as String;

  @override
  String digest(String value) => digestOf(encode(value));
}

// Tests for the sync coordinator (plan §6).

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';

import 'package:student_portal/data/cache/cache_codec.dart';
import 'package:student_portal/data/cache/cache_key.dart';
import 'package:student_portal/data/cache/cache_record.dart';
import 'package:student_portal/data/cache/cache_repository.dart';
import 'package:student_portal/data/sync/resource_spec.dart';
import 'package:student_portal/data/sync/sync_coordinator.dart';
import 'package:student_portal/data/sync/sync_engine.dart';
import 'package:student_portal/data/sync/sync_notice.dart';
import 'package:student_portal/data/sync/sync_state.dart';

import '../cache/fake_cache_store.dart';

class _TestCodec implements CacheCodec<Map<String, Object?>> {
  const _TestCodec();

  @override
  String get resource => 'test_resource';

  @override
  Map<String, Object?> encode(Map<String, Object?> value) => value;

  @override
  Map<String, Object?> decode(Map<String, Object?> json) => json;

  @override
  String digest(Map<String, Object?> value) => digestOf(value);
}

const _codec = _TestCodec();

class _ReadGateStore extends FakeCacheStore {
  final entered = Completer<void>();
  final release = Completer<void>();
  bool gateNextRead = true;

  @override
  Future<CacheEnvelope?> read(CacheKey key) async {
    if (gateNextRead) {
      gateNextRead = false;
      entered.complete();
      await release.future;
    }
    return super.read(key);
  }
}

ResourceSpec<Map<String, Object?>> _makeSpec({
  Duration? softTtl,
  Duration? maxTrustedAge,
  bool notifyOnChange = true,
  bool Function(Map<String, Object?>)? isComplete,
}) {
  return ResourceSpec<Map<String, Object?>>(
    id: 'test_resource',
    codec: _codec,
    softTtl: softTtl ?? const Duration(minutes: 30),
    maxTrustedAge: maxTrustedAge ?? const Duration(hours: 24),
    notifyOnChange: notifyOnChange,
    isComplete: isComplete,
  );
}

void main() {
  group('SyncCoordinator', () {
    late FakeCacheStore store;
    late CacheRepository repository;
    late SyncEngine engine;
    late SyncCoordinator coordinator;
    late DateTime Function() clock;
    var now = DateTime.utc(2026, 1, 1, 12, 0, 0);

    setUp(() {
      now = DateTime.utc(2026, 1, 1, 12, 0, 0);
      clock = () => now;
      store = FakeCacheStore();
      repository = CacheRepository(
        store: store,
        accountKey: () => 'test_account',
        clock: clock,
      );
      engine = SyncEngine(repository: repository);
      coordinator = SyncCoordinator(
        engine: engine,
        repository: repository,
        clock: clock,
        noticeCoalescing: const Duration(seconds: 60),
      );
    });

    group('single-flight deduplication', () {
      test('reset fences old work and protects a newer in-flight run', () async {
        final spec = _makeSpec();
        final oldFetch = Completer<Map<String, Object?>>();
        final oldEntered = Completer<void>();
        final newFetch = Completer<Map<String, Object?>>();
        final newEntered = Completer<void>();

        final oldRun = coordinator.sync(
          spec: spec,
          fetch: () {
            oldEntered.complete();
            return oldFetch.future;
          },
        );
        await oldEntered.future;

        final resetting = coordinator.reset();
        await resetting;
        final newRun = coordinator.sync(
          spec: spec,
          force: true,
          fetch: () {
            newEntered.complete();
            return newFetch.future;
          },
        );
        await newEntered.future;
        expect(oldRun, isNotNull);

        newFetch.complete({'value': 'new'});
        await newRun;
        oldFetch.complete({'value': 'old'});

        final oldResult = await oldRun;
        expect(oldResult.outcome, SyncOutcome.cancelled);
        expect(oldResult.value, isNull);
        expect(coordinator.stateFor('test_resource').freshness, Freshness.fresh);
        expect(store.entries.values.single.data, {'value': 'new'});
      });

      test('reset prevents a write resuming from its repository read', () async {
        final gatedStore = _ReadGateStore();
        final gatedRepository = CacheRepository(
          store: gatedStore,
          accountKey: () => 'test_account',
          clock: clock,
        );
        final gatedEngine = SyncEngine(repository: gatedRepository);
        final gatedCoordinator = SyncCoordinator(
          engine: gatedEngine,
          repository: gatedRepository,
          clock: clock,
        );
        addTearDown(gatedCoordinator.dispose);
        final spec = _makeSpec();

        final oldRun = gatedCoordinator.sync(
          spec: spec,
          fetch: () async => {'value': 'old'},
        );
        await gatedStore.entered.future;

        await gatedCoordinator.reset();
        final newRun = await gatedCoordinator.sync(
          spec: spec,
          fetch: () async => {'value': 'new'},
        );
        expect(newRun.value, {'value': 'new'});

        gatedStore.release.complete();
        expect((await oldRun).outcome, SyncOutcome.cancelled);
        expect(gatedStore.entries.values.single.data, {'value': 'new'});
      });

      test(
        'three concurrent non-forced sync calls start exactly ONE fetch',
        () async {
          final spec = _makeSpec();
          final fetchCompleter = Completer<Map<String, Object?>>();
          int fetchCount = 0;

          Future<Map<String, Object?>> fetch() async {
            fetchCount++;
            return fetchCompleter.future;
          }

          // Start three concurrent sync calls
          final futures = [
            coordinator.sync(spec: spec, scope: null, fetch: fetch),
            coordinator.sync(spec: spec, scope: null, fetch: fetch),
            coordinator.sync(spec: spec, scope: null, fetch: fetch),
          ];

          // Let the in-flight entry register, then complete the fetch.
          await Future<void>.delayed(Duration.zero);
          fetchCompleter.complete({'value': 42});
          final results = await Future.wait(futures);

          // All three should get the same value
          expect(fetchCount, equals(1));
          for (final r in results) {
            expect(r.value, equals({'value': 42}));
            expect(r.outcome, equals(SyncOutcome.success));
            expect(r.firstWrite, isTrue);
          }

          // State should be fresh
          final state = coordinator.stateFor('test_resource', scope: null);
          expect(state.freshness, equals(Freshness.fresh));
          expect(state.activity, equals(SyncActivity.idle));
        },
      );

      test('force: true starts a new run even if one is in flight', () async {
        final spec = _makeSpec();
        final fetchCompleter1 = Completer<Map<String, Object?>>();
        final fetchCompleter2 = Completer<Map<String, Object?>>();
        int fetchCount = 0;

        Future<Map<String, Object?>> fetch1() async {
          fetchCount++;
          return fetchCompleter1.future;
        }

        Future<Map<String, Object?>> fetch2() async {
          fetchCount++;
          return fetchCompleter2.future;
        }

        // Start first sync (non-forced)
        final firstFuture = coordinator.sync(
          spec: spec,
          scope: null,
          fetch: fetch1,
        );

        // Start second sync with force: true while first is in flight
        final secondFuture = coordinator.sync(
          spec: spec,
          scope: null,
          fetch: fetch2,
          force: true,
        );

        // Complete first fetch
        fetchCompleter1.complete({'value': 1});
        // Complete second fetch
        fetchCompleter2.complete({'value': 2});
        await Future.delayed(Duration.zero);

        final firstResult = await firstFuture;
        final secondResult = await secondFuture;

        // Both fetches should have been called
        expect(fetchCount, equals(2));
        expect(firstResult.value, equals({'value': 1}));
        expect(secondResult.value, equals({'value': 2}));
      });
    });

    group('first sync and notices', () {
      test('successful first sync writes envelope, state fresh, lastSuccessAt set, no changed notice', () async {
        final spec = _makeSpec();

        final result = await coordinator.sync(
          spec: spec,
          scope: null,
          fetch: () async => {'value': 42},
        );

        expect(result.outcome, equals(SyncOutcome.success));
        expect(result.value, equals({'value': 42}));
        expect(result.firstWrite, isTrue);
        expect(result.changed, isFalse); // No previous digest

        // State
        final state = coordinator.stateFor('test_resource', scope: null);
        expect(state.freshness, equals(Freshness.fresh));
        expect(state.lastSuccessAt, equals(now));
        expect(state.lastOutcome, equals(SyncOutcome.success));

        // Notices: started only (no changed on first write)
        expect(coordinator.notices.length, equals(1));
        expect(coordinator.notices[0].kind, equals(SyncNoticeKind.started));
      });

      test('second sync with changed value emits changed notice', () async {
        final spec = _makeSpec();

        // First sync
        await coordinator.sync(
          spec: spec,
          scope: null,
          fetch: () async => {'value': 1},
        );
        coordinator.clearNotices();

        // Second sync with different value
        final result = await coordinator.sync(
          spec: spec,
          scope: null,
          fetch: () async => {'value': 2},
        );

        expect(result.outcome, equals(SyncOutcome.success));
        expect(result.changed, isTrue);
        expect(result.firstWrite, isFalse);

        // Should have started + changed notices
        final kinds = coordinator.notices.map((n) => n.kind).toList();
        expect(kinds, equals([SyncNoticeKind.started, SyncNoticeKind.changed]));
      });

      test(
        'second sync with identical value emits no changed notice',
        () async {
          final spec = _makeSpec();

          // First sync
          await coordinator.sync(
            spec: spec,
            scope: null,
            fetch: () async => {'value': 1},
          );
          coordinator.clearNotices();

          // Second sync with same value
          final result = await coordinator.sync(
            spec: spec,
            scope: null,
            fetch: () async => {'value': 1},
          );

          expect(result.outcome, equals(SyncOutcome.unchanged));
          expect(result.changed, isFalse);
          expect(result.firstWrite, isFalse);

          // Should have started + succeeded notices
          final kinds = coordinator.notices.map((n) => n.kind).toList();
          expect(
            kinds,
            equals([SyncNoticeKind.started, SyncNoticeKind.succeeded]),
          );
        },
      );
    });

    group('fetch failure handling', () {
      test('fetch failure keeps previous cache, outcome offline, freshness not fresh, lastSuccessAt survives, emits staleOffline', () async {
        final spec = _makeSpec();

        // First sync succeeds
        await coordinator.sync(
          spec: spec,
          scope: null,
          fetch: () async => {'value': 1},
        );
        final stateAfterSuccess = coordinator.stateFor(
          'test_resource',
          scope: null,
        );
        expect(stateAfterSuccess.lastSuccessAt, equals(now));
        expect(stateAfterSuccess.freshness, equals(Freshness.fresh));
        coordinator.clearNotices();

        // Advance clock past softTtl so it becomes stale
        now = now.add(const Duration(minutes: 31));

        // Second sync fails
        final result = await coordinator.sync(
          spec: spec,
          scope: null,
          fetch: () async => throw StateError('network error'),
        );

        expect(result.outcome, equals(SyncOutcome.offline));
        expect(result.value, isNull);
        expect(result.failed, isTrue);

        // State: freshness should be stale (not fresh), lastSuccessAt unchanged
        final state = coordinator.stateFor('test_resource', scope: null);
        expect(
          state.freshness,
          equals(Freshness.stale),
        ); // Was fresh, now stale due to age
        expect(state.lastSuccessAt, equals(DateTime.utc(2026, 1, 1, 12, 0, 0)));
        expect(state.lastOutcome, equals(SyncOutcome.offline));

        // Notices: started + staleOffline (has cached value)
        final kinds = coordinator.notices.map((n) => n.kind).toList();
        expect(
          kinds,
          equals([SyncNoticeKind.started, SyncNoticeKind.staleOffline]),
        );
      });

      test('fetch failure without cached value emits failed notice', () async {
        final spec = _makeSpec();

        // No prior sync, fetch fails
        final result = await coordinator.sync(
          spec: spec,
          scope: null,
          fetch: () async => throw StateError('network error'),
        );

        expect(result.outcome, equals(SyncOutcome.offline));
        expect(result.value, isNull);

        // State: freshness unknown, lastSuccessAt null
        final state = coordinator.stateFor('test_resource', scope: null);
        expect(state.freshness, equals(Freshness.unknown));
        expect(state.lastSuccessAt, isNull);

        // Notices: started + failed (no cached value)
        final kinds = coordinator.notices.map((n) => n.kind).toList();
        expect(kinds, equals([SyncNoticeKind.started, SyncNoticeKind.failed]));
      });
    });

    group('needsRefresh', () {
      test('false while fresh', () async {
        final spec = _makeSpec();

        await coordinator.sync(
          spec: spec,
          scope: null,
          fetch: () async => {'value': 1},
        );

        final record = await coordinator.readCached(spec, scope: null);
        expect(record, isNotNull);
        expect(coordinator.needsRefresh(spec, record), isFalse);
      });

      test('true after advancing past softTtl', () async {
        final spec = _makeSpec(softTtl: const Duration(minutes: 30));

        await coordinator.sync(
          spec: spec,
          scope: null,
          fetch: () async => {'value': 1},
        );

        final record = await coordinator.readCached(spec, scope: null);
        expect(record, isNotNull);
        expect(coordinator.needsRefresh(spec, record), isFalse);

        // Advance past softTtl
        now = now.add(const Duration(minutes: 31));
        expect(coordinator.needsRefresh(spec, record), isTrue);
      });

      test('true for null record', () {
        final spec = _makeSpec();
        expect(coordinator.needsRefresh(spec, null), isTrue);
      });
    });

    group('readCached freshness computation', () {
      test('computes unverified after maxTrustedAge and never deletes the file', () async {
        final spec = _makeSpec(
          softTtl: const Duration(minutes: 30),
          maxTrustedAge: const Duration(hours: 1),
        );

        // First sync
        await coordinator.sync(
          spec: spec,
          scope: null,
          fetch: () async => {'value': 1},
        );

        // Read while fresh
        var record = await coordinator.readCached(spec, scope: null);
        expect(record, isNotNull);
        var state = coordinator.stateFor('test_resource', scope: null);
        expect(state.freshness, equals(Freshness.fresh));

        // Advance past maxTrustedAge (1 hour)
        now = now.add(const Duration(hours: 1, minutes: 1));

        // Read again - should be unverified
        record = await coordinator.readCached(spec, scope: null);
        expect(record, isNotNull);
        state = coordinator.stateFor('test_resource', scope: null);
        expect(state.freshness, equals(Freshness.unverified));

        // Store should still have the entry (read twice, entries still has it)
        expect(store.entries.length, equals(1));
        expect(store.entries.keys.first.resource, equals('test_resource'));
      });

      test('computes stale after softTtl but before maxTrustedAge', () async {
        final spec = _makeSpec(
          softTtl: const Duration(minutes: 30),
          maxTrustedAge: const Duration(hours: 24),
        );

        await coordinator.sync(
          spec: spec,
          scope: null,
          fetch: () async => {'value': 1},
        );

        // Advance past softTtl but before maxTrustedAge
        now = now.add(const Duration(minutes: 31));

        final record = await coordinator.readCached(spec, scope: null);
        expect(record, isNotNull);

        final state = coordinator.stateFor('test_resource', scope: null);
        expect(state.freshness, equals(Freshness.stale));
      });
    });

    group('coerced cancellation', () {
      test('isStale returning true before fetch means fetch never called, outcome cancelled', () async {
        final spec = _makeSpec();
        bool fetchCalled = false;

        final result = await coordinator.sync(
          spec: spec,
          scope: null,
          fetch: () async {
            fetchCalled = true;
            return {'value': 1};
          },
          isStale: () => true, // Always stale
        );

        expect(fetchCalled, isFalse);
        expect(result.outcome, equals(SyncOutcome.cancelled));
        expect(result.value, isNull);

        // State: activity idle, outcome cancelled, freshness unknown
        final state = coordinator.stateFor('test_resource', scope: null);
        expect(state.activity, equals(SyncActivity.idle));
        expect(state.lastOutcome, equals(SyncOutcome.cancelled));
        expect(state.freshness, equals(Freshness.unknown));

        // No notices for cancelled
        expect(coordinator.notices, isEmpty);
      });
    });

    group('record', () {
      test('persists a value and emits changed notice when it differs from stored digest', () async {
        final spec = _makeSpec();

        // First, sync to establish a cache
        await coordinator.sync(
          spec: spec,
          scope: null,
          fetch: () async => {'value': 1},
        );
        coordinator.clearNotices();

        // Now record a different value
        final writeResult = await coordinator.record(
          spec: spec,
          value: {'value': 2},
          scope: null,
        );

        expect(writeResult, isNotNull);
        expect(writeResult!.changedInValue, isTrue);
        expect(writeResult.isFirstWrite, isFalse);

        // State should be fresh
        final state = coordinator.stateFor('test_resource', scope: null);
        expect(state.freshness, equals(Freshness.fresh));
        expect(state.lastSuccessAt, equals(now));

        // Notices: changed (since value differs)
        final kinds = coordinator.notices.map((n) => n.kind).toList();
        expect(kinds, equals([SyncNoticeKind.changed]));
      });

      test(
        'record emits succeeded notice when value is same and not first write',
        () async {
          final spec = _makeSpec();

          // First sync
          await coordinator.sync(
            spec: spec,
            scope: null,
            fetch: () async => {'value': 1},
          );
          coordinator.clearNotices();

          // Record same value
          final writeResult = await coordinator.record(
            spec: spec,
            value: {'value': 1},
            scope: null,
          );

          expect(writeResult, isNotNull);
          expect(writeResult!.changedInValue, isFalse);
          expect(writeResult.isFirstWrite, isFalse);

          // Notices: succeeded
          final kinds = coordinator.notices.map((n) => n.kind).toList();
          expect(kinds, equals([SyncNoticeKind.succeeded]));
        },
      );

      test('record does not throw on error, returns null and logs', () async {
        final spec = _makeSpec();

        // Make the store fail on write
        store.failNextWrite = true;

        final writeResult = await coordinator.record(
          spec: spec,
          value: {'value': 1},
          scope: null,
        );

        expect(writeResult, isNull);
        // Should not throw
      });
    });

    group('scope handling', () {
      test('different scopes have independent state and notices', () async {
        final spec = _makeSpec();

        // Sync for scope A
        await coordinator.sync(
          spec: spec,
          scope: 'scopeA',
          fetch: () async => {'value': 'A'},
        );
        // Sync for scope B
        await coordinator.sync(
          spec: spec,
          scope: 'scopeB',
          fetch: () async => {'value': 'B'},
        );

        final stateA = coordinator.stateFor('test_resource', scope: 'scopeA');
        final stateB = coordinator.stateFor('test_resource', scope: 'scopeB');

        expect(stateA.freshness, equals(Freshness.fresh));
        expect(stateB.freshness, equals(Freshness.fresh));
        expect(stateA.lastSuccessAt, equals(now));
        expect(stateB.lastSuccessAt, equals(now));

        // Notices should include both scopes
        final resources = coordinator.notices.map((n) => n.resource).toSet();
        expect(resources, equals({'test_resource'}));
        // Two started notices
        final startedCount = coordinator.notices
            .where((n) => n.kind == SyncNoticeKind.started)
            .length;
        expect(startedCount, equals(2));
      });
    });

    group('reset and clearNotices', () {
      test('reset clears states, notices, coalescing timestamps, and in-flight entries', () async {
        final spec = _makeSpec();

        await coordinator.sync(
          spec: spec,
          scope: null,
          fetch: () async => {'value': 1},
        );
        coordinator.clearNotices();

        // Record another to have coalescing timestamps
        await coordinator.record(spec: spec, value: {'value': 2}, scope: null);

        // Verify state exists
        expect(
          coordinator.stateFor('test_resource', scope: null).freshness,
          equals(Freshness.fresh),
        );
        expect(coordinator.notices.isNotEmpty, isTrue);

        coordinator.reset();

        // Everything cleared
        expect(
          coordinator.stateFor('test_resource', scope: null).freshness,
          equals(Freshness.unknown),
        );
        expect(coordinator.notices, isEmpty);
        expect(
          coordinator.stateFor('test_resource', scope: 'anyscope').freshness,
          equals(Freshness.unknown),
        );
      });
    });

    group('consecutiveIncomplete tracking', () {
      test(
        'incomplete increments counter, three escalate to failed notice',
        () async {
          final spec = _makeSpec(isComplete: (v) => v['complete'] == true);

          // First sync to establish cache
          await coordinator.sync(
            spec: spec,
            scope: null,
            fetch: () async => {'value': 1, 'complete': true},
          );
          coordinator.clearNotices();

          // First incomplete
          var result = await coordinator.sync(
            spec: spec,
            scope: null,
            fetch: () async => {'value': 2, 'complete': false},
          );
          expect(result.outcome, equals(SyncOutcome.incomplete));
          expect(result.consecutiveIncomplete, equals(1));
          expect(
            coordinator.notices
                .where((n) => n.kind == SyncNoticeKind.failed)
                .length,
            equals(0),
          ); // Not yet 3

          // Second incomplete
          result = await coordinator.sync(
            spec: spec,
            scope: null,
            fetch: () async => {'value': 3, 'complete': false},
          );
          expect(result.consecutiveIncomplete, equals(2));
          expect(
            coordinator.notices
                .where((n) => n.kind == SyncNoticeKind.failed)
                .length,
            equals(0),
          );

          // Third incomplete - should emit failed
          result = await coordinator.sync(
            spec: spec,
            scope: null,
            fetch: () async => {'value': 4, 'complete': false},
          );
          expect(result.consecutiveIncomplete, equals(3));
          final kinds = coordinator.notices.map((n) => n.kind).toList();
          expect(kinds.contains(SyncNoticeKind.failed), isTrue);

          // Now a success - counter should reset
          coordinator.clearNotices();
          result = await coordinator.sync(
            spec: spec,
            scope: null,
            fetch: () async => {'value': 5, 'complete': true},
          );
          expect(result.consecutiveIncomplete, equals(0));
          expect(result.outcome, equals(SyncOutcome.success));
        },
      );
    });

    group('notice coalescing', () {
      test('coalesces changed and succeeded within window', () async {
        final spec = _makeSpec();

        await coordinator.sync(
          spec: spec,
          scope: null,
          fetch: () async => {'value': 1},
        );
        coordinator.clearNotices();

        // First changed
        await coordinator.sync(
          spec: spec,
          scope: null,
          fetch: () async => {'value': 2},
        );
        expect(
          coordinator.notices
              .where((n) => n.kind == SyncNoticeKind.changed)
              .length,
          equals(1),
        );

        // Second changed within 60 seconds - should be coalesced
        now = now.add(const Duration(seconds: 30));
        await coordinator.sync(
          spec: spec,
          scope: null,
          fetch: () async => {'value': 3},
        );
        expect(
          coordinator.notices
              .where((n) => n.kind == SyncNoticeKind.changed)
              .length,
          equals(1),
        ); // Still 1, second was coalesced

        // Third changed after 60 seconds - should emit
        now = now.add(const Duration(seconds: 40));
        await coordinator.sync(
          spec: spec,
          scope: null,
          fetch: () async => {'value': 4},
        );
        expect(
          coordinator.notices
              .where((n) => n.kind == SyncNoticeKind.changed)
              .length,
          equals(2),
        ); // Now 2
      });

      test('failures are not coalesced', () async {
        final spec = _makeSpec();

        // Establish cache
        await coordinator.sync(
          spec: spec,
          scope: null,
          fetch: () async => {'value': 1},
        );
        coordinator.clearNotices();

        // First failure
        await coordinator.sync(
          spec: spec,
          scope: null,
          fetch: () async => throw StateError('error 1'),
        );
        var failedCount = coordinator.notices
            .where((n) => n.kind == SyncNoticeKind.staleOffline)
            .length;
        expect(failedCount, equals(1));

        // Second failure immediately - should NOT be coalesced
        await coordinator.sync(
          spec: spec,
          scope: null,
          fetch: () async => throw StateError('error 2'),
        );
        failedCount = coordinator.notices
            .where((n) => n.kind == SyncNoticeKind.staleOffline)
            .length;
        expect(failedCount, equals(2));
      });
    });

    group('max 50 notices', () {
      test('keeps at most 50 notices, drops oldest', () async {
        final spec = _makeSpec();

        // Generate 55 syncs (each produces at least started notice)
        for (var i = 0; i < 55; i++) {
          await coordinator.sync(
            spec: spec,
            scope: null,
            fetch: () async => {'value': i},
          );
          // Advance clock slightly to avoid coalescing
          now = now.add(const Duration(seconds: 2));
        }

        expect(coordinator.notices.length, equals(50));
      });
    });
  });
}

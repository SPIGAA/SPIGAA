// Tests for the cache-hydration guards (CodeRabbit inline comment A and
// architecture finding 6).
//
// Two properties are locked here:
//
//   - a read that was invalidated while it waited for the disk may publish
//     neither a value nor a freshness (architecture finding 6);
//   - a re-read of the same validation never erases the result of an
//     incomplete attempt, never manufactures a successful validation and never
//     resets the incomplete streak (inline comment A).

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';

import 'package:student_portal/core/models/grades.dart';
import 'package:student_portal/data/cache/cache_key.dart';
import 'package:student_portal/data/cache/cache_record.dart';
import 'package:student_portal/data/cache/cache_repository.dart';
import 'package:student_portal/data/sync/resource_spec.dart';
import 'package:student_portal/data/sync/sync_coordinator.dart';
import 'package:student_portal/data/sync/sync_engine.dart';
import 'package:student_portal/data/sync/sync_state.dart';

import '../cache/fake_cache_store.dart';

GradeComponent _grade(String description) => GradeComponent(
  description: description,
  officialAverage: 7,
  finalResult: null,
  year: 2026,
  term: 1,
  units: const <GradeUnit>[],
);

/// A grade report without a description fails the completeness predicate, so
/// the coordinator rejects it exactly like a scaffold-missing response.
GradeComponent _incompleteGrade() => _grade('');

/// A store whose reads can be held open, so a hydration can be caught in
/// flight.
class _GatedStore extends FakeCacheStore {
  /// Holds the next read until [gate] completes.
  Completer<void>? gate;

  /// Completes when a read entered the gate.
  final Completer<void> entered = Completer<void>();

  @override
  Future<CacheEnvelope?> read(CacheKey key) async {
    final hold = gate;
    if (hold != null) {
      if (!entered.isCompleted) entered.complete();
      await hold.future;
    }
    return super.read(key);
  }
}

void main() {
  late _GatedStore store;
  late CacheRepository repository;
  late SyncCoordinator coordinator;
  late DateTime now;

  setUp(() {
    now = DateTime.utc(2026, 1, 1, 12);
    store = _GatedStore();
    repository = CacheRepository(
      store: store,
      accountKey: () => 'test_account',
      clock: () => now,
    );
    coordinator = SyncCoordinator(
      engine: SyncEngine(repository: repository),
      repository: repository,
      clock: () => now,
    );
  });

  group('an invalidated hydration publishes nothing', () {
    test('the scoped freshness of an obsolete hydration is discarded', () async {
      await coordinator.record(
        spec: ResourceCatalog.grades,
        value: _grade('Subject A'),
        scope: 'a',
      );
      coordinator.reset();
      expect(
        coordinator.stateFor('grades', scope: 'a').freshness,
        Freshness.unknown,
      );

      // The read is held while the invalidation happens.
      store.gate = Completer<void>();
      final hydration = coordinator.readAllCachedAndHydrate(
        ResourceCatalog.grades,
      );
      await store.entered.future;
      coordinator.invalidateResource(ResourceCatalog.grades.id);
      store.gate!.complete();
      final records = await hydration;

      // The record is still returned to the caller, but it publishes nothing:
      // its freshness describes a session that is gone.
      expect(records, hasLength(1));
      expect(
        coordinator.stateFor('grades', scope: 'a').freshness,
        Freshness.unknown,
      );
      expect(coordinator.stateFor('grades', scope: 'a').lastSuccessAt, isNull);
    });

    test('the freshness of an obsolete single read is discarded', () async {
      await coordinator.record(
        spec: ResourceCatalog.grades,
        value: _grade('Subject A'),
        scope: 'a',
      );
      coordinator.reset();

      store.gate = Completer<void>();
      final read = coordinator.readCached(
        ResourceCatalog.grades,
        scope: 'a',
      );
      await store.entered.future;
      coordinator.invalidateResource(ResourceCatalog.grades.id);
      store.gate!.complete();
      await read;

      expect(
        coordinator.stateFor('grades', scope: 'a').freshness,
        Freshness.unknown,
      );
    });

    test('a hydration that was not invalidated still publishes', () async {
      await coordinator.record(
        spec: ResourceCatalog.grades,
        value: _grade('Subject A'),
        scope: 'a',
      );
      coordinator.reset();

      await coordinator.readAllCachedAndHydrate(ResourceCatalog.grades);

      expect(
        coordinator.stateFor('grades', scope: 'a').freshness,
        Freshness.fresh,
      );
    });
  });

  group('a re-read of the same validation', () {
    test('never erases the result of an incomplete attempt', () async {
      await coordinator.record(
        spec: ResourceCatalog.grades,
        value: _grade('Subject A'),
        scope: 'a',
      );
      // Two incomplete attempts: the stored value stays the last good one and
      // the scope is no longer fresh.
      await coordinator.record(
        spec: ResourceCatalog.grades,
        value: _incompleteGrade(),
        scope: 'a',
      );
      await coordinator.record(
        spec: ResourceCatalog.grades,
        value: _incompleteGrade(),
        scope: 'a',
      );

      final before = coordinator.stateFor('grades', scope: 'a');
      expect(before.freshness, Freshness.stale);
      expect(before.lastOutcome, SyncOutcome.incomplete);
      expect(before.consecutiveIncomplete, 2);

      // Reading the same validation again must not promote it to fresh.
      await coordinator.readAllCachedAndHydrate(ResourceCatalog.grades);

      final after = coordinator.stateFor('grades', scope: 'a');
      expect(after.freshness, Freshness.stale);
      expect(after.lastOutcome, SyncOutcome.incomplete);
      expect(after.consecutiveIncomplete, 2);
    });

    test('never manufactures a successful validation', () async {
      await coordinator.record(
        spec: ResourceCatalog.grades,
        value: _grade('Subject A'),
        scope: 'a',
      );
      coordinator.reset();

      await coordinator.readAllCachedAndHydrate(ResourceCatalog.grades);

      final state = coordinator.stateFor('grades', scope: 'a');
      expect(state.lastOutcome, SyncOutcome.none);
      expect(state.consecutiveIncomplete, 0);
    });

    test('lets a newer successful validation become fresh', () async {
      await coordinator.record(
        spec: ResourceCatalog.grades,
        value: _grade('Subject A'),
        scope: 'a',
      );
      await coordinator.record(
        spec: ResourceCatalog.grades,
        value: _incompleteGrade(),
        scope: 'a',
      );
      expect(
        coordinator.stateFor('grades', scope: 'a').freshness,
        Freshness.stale,
      );

      // A newer validation of the same scope is new evidence.
      now = now.add(const Duration(minutes: 1));
      await coordinator.record(
        spec: ResourceCatalog.grades,
        value: _grade('Subject A updated'),
        scope: 'a',
      );

      final state = coordinator.stateFor('grades', scope: 'a');
      expect(state.freshness, Freshness.fresh);
      expect(state.lastOutcome, SyncOutcome.success);
      expect(state.consecutiveIncomplete, 0);
    });

    test('marks an aged record unverified', () async {
      final writtenAt = DateTime.utc(2026, 1, 1, 12).subtract(
        const Duration(days: 15),
      );
      now = writtenAt;
      await coordinator.record(
        spec: ResourceCatalog.grades,
        value: _grade('Subject A'),
        scope: 'a',
      );
      now = DateTime.utc(2026, 1, 1, 12);
      coordinator.reset();

      await coordinator.readAllCachedAndHydrate(ResourceCatalog.grades);

      expect(
        coordinator.stateFor('grades', scope: 'a').freshness,
        Freshness.unverified,
      );
    });

    test('keeps an aged record unverified even after an incomplete attempt',
        () async {
      final writtenAt = DateTime.utc(2026, 1, 1, 12).subtract(
        const Duration(days: 15),
      );
      now = writtenAt;
      await coordinator.record(
        spec: ResourceCatalog.grades,
        value: _grade('Subject A'),
        scope: 'a',
      );
      now = DateTime.utc(2026, 1, 1, 12);
      await coordinator.record(
        spec: ResourceCatalog.grades,
        value: _incompleteGrade(),
        scope: 'a',
      );

      await coordinator.readAllCachedAndHydrate(ResourceCatalog.grades);

      final state = coordinator.stateFor('grades', scope: 'a');
      expect(state.freshness, Freshness.unverified);
      expect(state.consecutiveIncomplete, 1);
    });
  });
}

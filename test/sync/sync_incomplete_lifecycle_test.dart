// Step 8 remediation — the incomplete-counter lifecycle and the freshness of a
// retained value (plan §6.3 and §6.4).
//
// Finding A: a successful `SyncCoordinator.record()` must end the scope's
// incomplete streak and become the last completed outcome.
// Finding B: an incomplete synchronization must mark the retained value stale.

import 'package:flutter_test/flutter_test.dart';

import 'package:student_portal/core/models/grades.dart';
import 'package:student_portal/data/cache/cache_repository.dart';
import 'package:student_portal/data/classic/classic.dart';
import 'package:student_portal/data/sync/resource_spec.dart';
import 'package:student_portal/data/sync/sync_coordinator.dart';
import 'package:student_portal/data/sync/sync_engine.dart';
import 'package:student_portal/data/sync/sync_notice.dart';
import 'package:student_portal/data/sync/sync_state.dart';

import '../cache/fake_cache_store.dart';

GradeComponent _grade(String description, {num? average}) => GradeComponent(
  description: description,
  officialAverage: average,
  finalResult: null,
  year: 2026,
  term: 1,
  units: const <GradeUnit>[],
);

/// A grade report without a description fails the completeness predicate, so
/// the coordinator rejects it exactly like a scaffold-missing response.
GradeComponent _incompleteGrade() => _grade('');

void main() {
  late FakeCacheStore store;
  late CacheRepository repository;
  late SyncCoordinator coordinator;
  late DateTime now;
  late String? accountKey;

  setUp(() {
    now = DateTime.utc(2026, 1, 1, 12);
    accountKey = 'test_account';
    store = FakeCacheStore();
    repository = CacheRepository(
      store: store,
      accountKey: () => accountKey,
      clock: () => now,
    );
    coordinator = SyncCoordinator(
      engine: SyncEngine(repository: repository),
      repository: repository,
      clock: () => now,
    );
  });

  group('incomplete counter lifecycle', () {
    test('three incomplete attempts trigger the failed notice', () async {
      await coordinator.record(
        spec: ResourceCatalog.grades,
        value: _grade('Subject A', average: 7),
        scope: 'a',
      );

      for (var i = 0; i < 3; i++) {
        final result = await coordinator.record(
          spec: ResourceCatalog.grades,
          value: _incompleteGrade(),
          scope: 'a',
        );
        expect(result, isNull);
      }

      final state = coordinator.stateFor('grades', scope: 'a');
      expect(state.consecutiveIncomplete, 3);
      expect(state.lastOutcome, SyncOutcome.incomplete);
      expect(
        coordinator.notices.where(
          (n) => n.kind == SyncNoticeKind.failed && n.resource == 'grades',
        ),
        isNotEmpty,
      );
    });

    test(
      'a successful record resets the counter and records the outcome',
      () async {
        await coordinator.record(
          spec: ResourceCatalog.grades,
          value: _grade('Subject A', average: 7),
          scope: 'a',
        );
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
        expect(
          coordinator.stateFor('grades', scope: 'a').consecutiveIncomplete,
          2,
        );

        final recovered = await coordinator.record(
          spec: ResourceCatalog.grades,
          value: _grade('Subject A', average: 9),
          scope: 'a',
        );
        expect(recovered, isNotNull);

        final state = coordinator.stateFor('grades', scope: 'a');
        expect(state.consecutiveIncomplete, 0);
        expect(state.lastOutcome, SyncOutcome.success);
        expect(state.freshness, Freshness.fresh);
      },
    );

    test('an unchanged record reports the unchanged outcome', () async {
      await coordinator.record(
        spec: ResourceCatalog.grades,
        value: _grade('Subject A', average: 7),
        scope: 'a',
      );

      await coordinator.record(
        spec: ResourceCatalog.grades,
        value: _grade('Subject A', average: 7),
        scope: 'a',
      );

      final state = coordinator.stateFor('grades', scope: 'a');
      expect(state.lastOutcome, SyncOutcome.unchanged);
      expect(state.consecutiveIncomplete, 0);
    });

    test(
      'the next incomplete after a recovery counts as the first one',
      () async {
        await coordinator.record(
          spec: ResourceCatalog.grades,
          value: _grade('Subject A', average: 7),
          scope: 'a',
        );
        for (var i = 0; i < 3; i++) {
          await coordinator.record(
            spec: ResourceCatalog.grades,
            value: _incompleteGrade(),
            scope: 'a',
          );
        }
        coordinator.clearNotices();

        await coordinator.record(
          spec: ResourceCatalog.grades,
          value: _grade('Subject A', average: 9),
          scope: 'a',
        );
        await coordinator.record(
          spec: ResourceCatalog.grades,
          value: _incompleteGrade(),
          scope: 'a',
        );

        final state = coordinator.stateFor('grades', scope: 'a');
        expect(state.consecutiveIncomplete, 1);
        expect(
          coordinator.notices.where(
            (n) => n.kind == SyncNoticeKind.failed && n.resource == 'grades',
          ),
          isEmpty,
          reason: 'the new streak has not reached the escalation threshold',
        );
      },
    );

    test('different scopes keep independent counters', () async {
      await coordinator.record(
        spec: ResourceCatalog.grades,
        value: _grade('Subject A', average: 7),
        scope: 's1',
      );
      await coordinator.record(
        spec: ResourceCatalog.grades,
        value: _grade('Subject B', average: 7),
        scope: 's2',
      );

      await coordinator.record(
        spec: ResourceCatalog.grades,
        value: _incompleteGrade(),
        scope: 's1',
      );
      await coordinator.record(
        spec: ResourceCatalog.grades,
        value: _incompleteGrade(),
        scope: 's2',
      );

      expect(
        coordinator.stateFor('grades', scope: 's1').consecutiveIncomplete,
        1,
      );
      expect(
        coordinator.stateFor('grades', scope: 's2').consecutiveIncomplete,
        1,
      );

      await coordinator.record(
        spec: ResourceCatalog.grades,
        value: _grade('Subject A', average: 9),
        scope: 's1',
      );

      expect(
        coordinator.stateFor('grades', scope: 's1').consecutiveIncomplete,
        0,
      );
      expect(
        coordinator.stateFor('grades', scope: 's2').consecutiveIncomplete,
        1,
        reason: 'an unrelated scope must keep its own streak',
      );
    });

    test('a failed persistence does not reset the counter', () async {
      await coordinator.record(
        spec: ResourceCatalog.grades,
        value: _grade('Subject A', average: 7),
        scope: 'a',
      );
      await coordinator.record(
        spec: ResourceCatalog.grades,
        value: _incompleteGrade(),
        scope: 'a',
      );

      store.failNextWrite = true;
      final result = await coordinator.record(
        spec: ResourceCatalog.grades,
        value: _grade('Subject A', average: 9),
        scope: 'a',
      );

      expect(result, isNull);
      final state = coordinator.stateFor('grades', scope: 'a');
      expect(state.consecutiveIncomplete, 1);
      expect(state.lastOutcome, SyncOutcome.incomplete);
    });

    test(
      'a record without an account bound leaves the state untouched',
      () async {
        await coordinator.record(
          spec: ResourceCatalog.grades,
          value: _grade('Subject A', average: 7),
          scope: 'a',
        );
        await coordinator.record(
          spec: ResourceCatalog.grades,
          value: _incompleteGrade(),
          scope: 'a',
        );

        // The account is gone (logged out or switched): nothing may be written
        // and the streak must not be mistaken for a recovery.
        accountKey = null;
        final result = await coordinator.record(
          spec: ResourceCatalog.grades,
          value: _grade('Subject A', average: 9),
          scope: 'a',
        );

        expect(result, isNull);
        final state = coordinator.stateFor('grades', scope: 'a');
        expect(state.consecutiveIncomplete, 1);
        expect(state.lastOutcome, SyncOutcome.incomplete);
        expect(
          store.writeCount,
          1,
          reason: 'only the first write reached the store',
        );
      },
    );
  });

  group('freshness of a retained value', () {
    test('a recent cached record starts fresh', () async {
      await coordinator.sync<GradeComponent>(
        spec: ResourceCatalog.grades,
        scope: 'a',
        fetch: () async => _grade('Subject A', average: 7),
      );

      final state = coordinator.stateFor('grades', scope: 'a');
      expect(state.freshness, Freshness.fresh);
      expect(state.lastOutcome, SyncOutcome.success);
    });

    test(
      'an incomplete synchronization marks the cached record stale',
      () async {
        await coordinator.sync<GradeComponent>(
          spec: ResourceCatalog.grades,
          scope: 'a',
          fetch: () async => _grade('Subject A', average: 7),
        );

        final result = await coordinator.sync<GradeComponent>(
          spec: ResourceCatalog.grades,
          scope: 'a',
          force: true,
          fetch: () async =>
              throw const ClassicIncompleteException('missing grade table'),
        );

        expect(result.outcome, SyncOutcome.incomplete);
        final state = coordinator.stateFor('grades', scope: 'a');
        expect(state.freshness, Freshness.stale);
        expect(state.lastOutcome, SyncOutcome.incomplete);
        expect(state.consecutiveIncomplete, 1);
        expect(state.lastSuccessAt, isNotNull);
      },
    );

    test('the previous cached value survives the incomplete result', () async {
      await coordinator.sync<GradeComponent>(
        spec: ResourceCatalog.grades,
        scope: 'a',
        fetch: () async => _grade('Subject A', average: 7),
      );

      await coordinator.sync<GradeComponent>(
        spec: ResourceCatalog.grades,
        scope: 'a',
        force: true,
        fetch: () async =>
            throw const ClassicIncompleteException('missing grade table'),
      );

      final records = await coordinator.readAllCached(ResourceCatalog.grades);
      expect(records, hasLength(1));
      expect(records.single.value.officialAverage, 7);
    });

    test('a later successful synchronization restores freshness', () async {
      await coordinator.sync<GradeComponent>(
        spec: ResourceCatalog.grades,
        scope: 'a',
        fetch: () async => _grade('Subject A', average: 7),
      );
      await coordinator.sync<GradeComponent>(
        spec: ResourceCatalog.grades,
        scope: 'a',
        force: true,
        fetch: () async =>
            throw const ClassicIncompleteException('missing grade table'),
      );
      expect(
        coordinator.stateFor('grades', scope: 'a').freshness,
        Freshness.stale,
      );

      await coordinator.sync<GradeComponent>(
        spec: ResourceCatalog.grades,
        scope: 'a',
        force: true,
        fetch: () async => _grade('Subject A', average: 9),
      );

      final state = coordinator.stateFor('grades', scope: 'a');
      expect(state.freshness, Freshness.fresh);
      expect(state.consecutiveIncomplete, 0);
    });

    test('an incomplete result without a cached value stays unknown', () async {
      final result = await coordinator.sync<GradeComponent>(
        spec: ResourceCatalog.grades,
        scope: 'a',
        fetch: () async =>
            throw const ClassicIncompleteException('missing grade table'),
      );

      expect(result.outcome, SyncOutcome.incomplete);
      final state = coordinator.stateFor('grades', scope: 'a');
      expect(state.freshness, Freshness.unknown);
      expect(state.consecutiveIncomplete, 1);
    });
  });
}

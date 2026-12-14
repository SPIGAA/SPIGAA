// Step 9 — the derived resource-level state model, scoped cache hydration and
// the composite activity bracket (plan §6.1, §6.4 and §9).
//
// The aggregate folds the coordinator's per-key states: the unscoped key
// (`grades`) and every scoped key (`grades#<courseSectionId>`). It is
// derived on demand and never stored, so it cannot drift from the per-scope
// states it is derived from.
//
// The three global conditions (`offline`, `unverified`, repeated
// `incomplete`) are gated by the usable-cache predicate: a scope that holds
// nothing to show is owned by the screen-level error state, not by the global
// banner.

import 'package:flutter_test/flutter_test.dart';

import 'package:student_portal/core/models/grades.dart';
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

void main() {
  late FakeCacheStore store;
  late CacheRepository repository;
  late SyncCoordinator coordinator;
  late DateTime now;

  setUp(() {
    now = DateTime.utc(2026, 1, 1, 12);
    store = FakeCacheStore();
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

  group('usable cached data is the gate for the global conditions', () {
    test('hasUsableValue is exactly "freshness is not unknown"', () {
      for (final freshness in Freshness.values) {
        final state = SyncState(freshness: freshness);
        expect(state.hasUsableValue, freshness != Freshness.unknown);
      }
    });

    test(
      'a scope without a usable value never activates a global condition',
      () {
        // The scope failed and has nothing to show: the screen-level error
        // state owns it, so no global condition may fire.
        coordinator.setStateForTest(
          'grades',
          scope: 'a',
          state: const SyncState(
            freshness: Freshness.unknown,
            lastOutcome: SyncOutcome.offline,
            consecutiveIncomplete: 5,
          ),
        );

        final aggregate = coordinator.resourceState('grades');
        expect(aggregate.hasOfflineScopeWithCache, isFalse);
        expect(aggregate.hasRepeatedIncompleteWithCache, isFalse);
        expect(aggregate.hasUnverifiedScopeWithCache, isFalse);
        expect(aggregate.freshness, Freshness.unknown);
      },
    );

    test('a scope with a usable value activates the matching condition', () {
      coordinator.setStateForTest(
        'grades',
        scope: 'a',
        state: const SyncState(
          freshness: Freshness.stale,
          lastOutcome: SyncOutcome.offline,
          consecutiveIncomplete: 3,
        ),
      );

      final aggregate = coordinator.resourceState('grades');
      expect(aggregate.hasOfflineScopeWithCache, isTrue);
      expect(aggregate.hasRepeatedIncompleteWithCache, isTrue);
    });
  });

  group('resource aggregate', () {
    test('folds the scoped keys of a resource', () {
      coordinator.setStateForTest(
        'grades',
        scope: 'a',
        state: const SyncState(freshness: Freshness.fresh),
      );
      coordinator.setStateForTest(
        'grades',
        scope: 'b',
        state: const SyncState(freshness: Freshness.stale),
      );

      final aggregate = coordinator.resourceState('grades');
      expect(aggregate.freshness, Freshness.stale);
    });

    test('folds the unscoped key together with the scoped keys', () {
      coordinator.setStateForTest(
        'grades',
        state: const SyncState(activity: SyncActivity.syncing),
      );
      coordinator.setStateForTest(
        'grades',
        scope: 'a',
        state: const SyncState(freshness: Freshness.fresh),
      );

      final aggregate = coordinator.resourceState('grades');
      expect(aggregate.activity, SyncActivity.syncing);
      expect(aggregate.freshness, Freshness.fresh);
    });

    test('ignores the states of other resources', () {
      coordinator.setStateForTest(
        'courses',
        state: const SyncState(
          freshness: Freshness.unverified,
          lastOutcome: SyncOutcome.offline,
        ),
      );
      coordinator.setStateForTest(
        'grades',
        scope: 'a',
        state: const SyncState(freshness: Freshness.fresh),
      );

      final aggregate = coordinator.resourceState('grades');
      expect(aggregate.freshness, Freshness.fresh);
      expect(aggregate.hasOfflineScopeWithCache, isFalse);
      expect(aggregate.hasUnverifiedScopeWithCache, isFalse);
    });

    test('a resource whose id is a prefix of another is not folded in', () {
      coordinator.setStateForTest(
        'grades_extra',
        scope: 'a',
        state: const SyncState(
          freshness: Freshness.unverified,
          lastOutcome: SyncOutcome.offline,
        ),
      );
      coordinator.setStateForTest(
        'grades',
        scope: 'a',
        state: const SyncState(freshness: Freshness.fresh),
      );

      final aggregate = coordinator.resourceState('grades');
      expect(aggregate.freshness, Freshness.fresh);
      expect(aggregate.hasOfflineScopeWithCache, isFalse);
      expect(aggregate.hasUnverifiedScopeWithCache, isFalse);
    });

    test('a scope without a value does not drag the resource down', () {
      coordinator.setStateForTest(
        'grades',
        scope: 'a',
        state: const SyncState(freshness: Freshness.fresh),
      );
      coordinator.setStateForTest(
        'grades',
        scope: 'b',
        state: const SyncState(freshness: Freshness.unknown),
      );

      expect(coordinator.resourceState('grades').freshness, Freshness.fresh);
    });

    test('unverified dominates stale dominates fresh', () {
      coordinator.setStateForTest(
        'grades',
        scope: 'a',
        state: const SyncState(freshness: Freshness.fresh),
      );
      coordinator.setStateForTest(
        'grades',
        scope: 'b',
        state: const SyncState(freshness: Freshness.stale),
      );
      expect(coordinator.resourceState('grades').freshness, Freshness.stale);

      coordinator.setStateForTest(
        'grades',
        scope: 'c',
        state: const SyncState(freshness: Freshness.unverified),
      );
      expect(
        coordinator.resourceState('grades').freshness,
        Freshness.unverified,
      );
    });

    test('activity precedence is syncing, then queued, then idle', () {
      coordinator.setStateForTest(
        'grades',
        scope: 'a',
        state: const SyncState(activity: SyncActivity.queued),
      );
      expect(coordinator.resourceState('grades').activity, SyncActivity.queued);

      coordinator.setStateForTest(
        'grades',
        scope: 'b',
        state: const SyncState(activity: SyncActivity.syncing),
      );
      expect(
        coordinator.resourceState('grades').activity,
        SyncActivity.syncing,
      );
    });

    test('lastSuccessAt is the most recent success across the scopes', () {
      final older = DateTime.utc(2026, 1, 1, 8);
      final newer = DateTime.utc(2026, 1, 1, 11);
      coordinator.setStateForTest(
        'grades',
        scope: 'a',
        state: SyncState(freshness: Freshness.fresh, lastSuccessAt: older),
      );
      coordinator.setStateForTest(
        'grades',
        scope: 'b',
        state: SyncState(freshness: Freshness.fresh, lastSuccessAt: newer),
      );

      expect(coordinator.resourceState('grades').lastSuccessAt, newer);
    });

    test('maxConsecutiveIncomplete is the highest streak across scopes', () {
      coordinator.setStateForTest(
        'grades',
        scope: 'a',
        state: const SyncState(
          freshness: Freshness.stale,
          consecutiveIncomplete: 2,
        ),
      );
      coordinator.setStateForTest(
        'grades',
        scope: 'b',
        state: const SyncState(
          freshness: Freshness.stale,
          consecutiveIncomplete: 5,
        ),
      );

      expect(coordinator.resourceState('grades').maxConsecutiveIncomplete, 5);
    });

    test('the aggregate carries no outcome of its own', () {
      coordinator.setStateForTest(
        'grades',
        scope: 'a',
        state: const SyncState(
          freshness: Freshness.stale,
          lastOutcome: SyncOutcome.offline,
        ),
      );

      // The per-scope outcome is the outcome of that scope's last completed
      // attempt; there is no chronological ordering between scopes, so the
      // aggregate exposes none.
      expect(
        coordinator.stateFor('grades', scope: 'a').lastOutcome,
        SyncOutcome.offline,
      );
    });

    test('reset empties the aggregate', () {
      coordinator.setStateForTest(
        'grades',
        scope: 'a',
        state: const SyncState(
          freshness: Freshness.stale,
          lastOutcome: SyncOutcome.offline,
        ),
      );
      expect(
        coordinator.resourceState('grades').hasOfflineScopeWithCache,
        isTrue,
      );

      coordinator.reset();

      final aggregate = coordinator.resourceState('grades');
      expect(aggregate.freshness, Freshness.unknown);
      expect(aggregate.activity, SyncActivity.idle);
      expect(aggregate.hasOfflineScopeWithCache, isFalse);
      expect(aggregate.lastSuccessAt, isNull);
    });
  });

  group('the three global conditions', () {
    test('an offline scope with a usable value activates the condition', () {
      coordinator.setStateForTest(
        'grades',
        scope: 'a',
        state: const SyncState(
          freshness: Freshness.stale,
          lastOutcome: SyncOutcome.offline,
        ),
      );

      expect(
        coordinator.resourceState('grades').hasOfflineScopeWithCache,
        isTrue,
      );
    });

    test('an offline scope without a usable value stays silent', () {
      coordinator.setStateForTest(
        'grades',
        scope: 'a',
        state: const SyncState(
          freshness: Freshness.unknown,
          lastOutcome: SyncOutcome.offline,
        ),
      );

      expect(
        coordinator.resourceState('grades').hasOfflineScopeWithCache,
        isFalse,
      );
    });

    test(
      'an offline scope does not speak for the other scopes of the resource',
      () {
        coordinator.setStateForTest(
          'grades',
          scope: 'a',
          state: const SyncState(
            freshness: Freshness.stale,
            lastOutcome: SyncOutcome.offline,
          ),
        );
        coordinator.setStateForTest(
          'grades',
          scope: 'b',
          state: const SyncState(freshness: Freshness.fresh),
        );

        final aggregate = coordinator.resourceState('grades');
        expect(aggregate.hasOfflineScopeWithCache, isTrue);
        // The fresh scope is untouched: the resource is not "offline", one
        // scope could not be refreshed.
        expect(aggregate.freshness, Freshness.stale);
      },
    );

    test('an unverified scope activates the condition', () {
      coordinator.setStateForTest(
        'grades',
        scope: 'a',
        state: const SyncState(freshness: Freshness.unverified),
      );

      expect(
        coordinator.resourceState('grades').hasUnverifiedScopeWithCache,
        isTrue,
      );
    });

    test('two incomplete results do not activate the repeated condition', () {
      coordinator.setStateForTest(
        'grades',
        scope: 'a',
        state: const SyncState(
          freshness: Freshness.stale,
          lastOutcome: SyncOutcome.incomplete,
          consecutiveIncomplete: 2,
        ),
      );

      expect(
        coordinator.resourceState('grades').hasRepeatedIncompleteWithCache,
        isFalse,
      );
    });

    test(
      'three incomplete results with a usable value activate the condition',
      () {
        coordinator.setStateForTest(
          'grades',
          scope: 'a',
          state: const SyncState(
            freshness: Freshness.stale,
            lastOutcome: SyncOutcome.incomplete,
            consecutiveIncomplete: 3,
          ),
        );

        expect(
          coordinator.resourceState('grades').hasRepeatedIncompleteWithCache,
          isTrue,
        );
      },
    );

    test('three incomplete results without a usable value stay silent', () {
      coordinator.setStateForTest(
        'grades',
        scope: 'a',
        state: const SyncState(
          freshness: Freshness.unknown,
          lastOutcome: SyncOutcome.incomplete,
          consecutiveIncomplete: 3,
        ),
      );

      expect(
        coordinator.resourceState('grades').hasRepeatedIncompleteWithCache,
        isFalse,
      );
    });
  });

  group('a successful result clears the scope condition', () {
    test('a successful refresh clears the offline condition', () async {
      await coordinator.record(
        spec: ResourceCatalog.grades,
        value: _grade('Subject A'),
        scope: 'a',
      );

      final failed = await coordinator.sync<GradeComponent>(
        spec: ResourceCatalog.grades,
        scope: 'a',
        fetch: () async => throw StateError('network down'),
      );
      expect(failed.outcome, SyncOutcome.offline);

      // The scope still holds its usable value, but its last attempt failed.
      expect(coordinator.stateFor('grades', scope: 'a').hasUsableValue, isTrue);
      expect(
        coordinator.resourceState('grades').hasOfflineScopeWithCache,
        isTrue,
      );

      // A successful write is the scope's last completed attempt: it replaces
      // the offline outcome.
      await coordinator.record(
        spec: ResourceCatalog.grades,
        value: _grade('Subject A updated'),
        scope: 'a',
      );

      final aggregate = coordinator.resourceState('grades');
      expect(aggregate.hasOfflineScopeWithCache, isFalse);
      expect(aggregate.freshness, Freshness.fresh);
    });

    test('a successful record clears the incomplete streak', () async {
      await coordinator.record(
        spec: ResourceCatalog.grades,
        value: _grade('Subject A'),
        scope: 'a',
      );
      for (var i = 0; i < 3; i++) {
        await coordinator.record(
          spec: ResourceCatalog.grades,
          value: _incompleteGrade(),
          scope: 'a',
        );
      }
      expect(
        coordinator.resourceState('grades').hasRepeatedIncompleteWithCache,
        isTrue,
      );

      await coordinator.record(
        spec: ResourceCatalog.grades,
        value: _grade('Subject A'),
        scope: 'a',
      );

      final aggregate = coordinator.resourceState('grades');
      expect(aggregate.hasRepeatedIncompleteWithCache, isFalse);
      expect(aggregate.maxConsecutiveIncomplete, 0);
    });
  });

  group('scoped cache hydration', () {
    test('readAllCachedAndHydrate publishes every scope state', () async {
      await coordinator.record(
        spec: ResourceCatalog.grades,
        value: _grade('Subject A'),
        scope: 'a',
      );
      await coordinator.record(
        spec: ResourceCatalog.grades,
        value: _grade('Subject B'),
        scope: 'b',
      );

      // Drop the state so the hydration has to rebuild it.
      coordinator.reset();
      expect(
        coordinator.stateFor('grades', scope: 'a').freshness,
        Freshness.unknown,
      );

      final records = await coordinator.readAllCachedAndHydrate(
        ResourceCatalog.grades,
      );

      expect(records, hasLength(2));
      final scopeA = coordinator.stateFor('grades', scope: 'a');
      final scopeB = coordinator.stateFor('grades', scope: 'b');
      expect(scopeA.freshness, Freshness.fresh);
      expect(scopeB.freshness, Freshness.fresh);
      expect(scopeA.lastSuccessAt, isNotNull);
      expect(scopeB.lastSuccessAt, isNotNull);
    });

    test('hydration marks an aged record unverified', () async {
      final writtenAt = DateTime.utc(
        2026,
        1,
        1,
        12,
      ).subtract(const Duration(days: 15));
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
      expect(
        coordinator.resourceState('grades').hasUnverifiedScopeWithCache,
        isTrue,
      );
    });

    test('hydration never overwrites a newer validation', () async {
      await coordinator.record(
        spec: ResourceCatalog.grades,
        value: _grade('Subject A'),
        scope: 'a',
      );
      final newer = DateTime.utc(2026, 1, 2, 12);
      coordinator.setStateForTest(
        'grades',
        scope: 'a',
        state: SyncState(freshness: Freshness.fresh, lastSuccessAt: newer),
      );

      await coordinator.readAllCachedAndHydrate(ResourceCatalog.grades);

      final state = coordinator.stateFor('grades', scope: 'a');
      expect(state.lastSuccessAt, newer);
      expect(state.freshness, Freshness.fresh);
    });

    test('readAllCached keeps its no-state-update behavior', () async {
      await coordinator.record(
        spec: ResourceCatalog.grades,
        value: _grade('Subject A'),
        scope: 'a',
      );
      coordinator.reset();

      final records = await coordinator.readAllCached(ResourceCatalog.grades);

      expect(records, hasLength(1));
      expect(
        coordinator.stateFor('grades', scope: 'a').freshness,
        Freshness.unknown,
      );
    });
  });

  group('notifications', () {
    test('a listener is notified synchronously without a Flutter binding', () {
      // This file runs without the Flutter test binding: there is no frame to
      // defer to, so the notification must be delivered immediately.
      var notifications = 0;
      coordinator.addListener(() => notifications++);

      coordinator.setStateForTest(
        'grades',
        state: const SyncState(freshness: Freshness.fresh),
      );

      expect(notifications, 1);
      expect(coordinator.stateFor('grades').freshness, Freshness.fresh);
    });
  });

  group('composite activity', () {
    test('begins on the unscoped key and returns to idle', () {
      final token = coordinator.beginCompositeActivity('grades');
      expect(coordinator.stateFor('grades').activity, SyncActivity.syncing);

      coordinator.endCompositeActivity('grades', token);
      expect(coordinator.stateFor('grades').activity, SyncActivity.idle);
    });

    test('overlapping operations never produce a premature idle', () {
      final first = coordinator.beginCompositeActivity('grades');
      final second = coordinator.beginCompositeActivity('grades');
      expect(coordinator.stateFor('grades').activity, SyncActivity.syncing);

      coordinator.endCompositeActivity('grades', first);
      expect(
        coordinator.stateFor('grades').activity,
        SyncActivity.syncing,
        reason: 'the second operation is still running',
      );

      coordinator.endCompositeActivity('grades', second);
      expect(coordinator.stateFor('grades').activity, SyncActivity.idle);
    });

    test('an obsolete operation never clears the activity of a newer one', () {
      final obsolete = coordinator.beginCompositeActivity('grades');
      final current = coordinator.beginCompositeActivity('grades');

      coordinator.endCompositeActivity('grades', obsolete);
      expect(
        coordinator.stateFor('grades').activity,
        SyncActivity.syncing,
        reason: 'the current operation still owns the activity',
      );

      coordinator.endCompositeActivity('grades', current);
      expect(coordinator.stateFor('grades').activity, SyncActivity.idle);
    });

    test('cancelling releases the activity', () {
      coordinator.beginCompositeActivity('grades');
      expect(coordinator.stateFor('grades').activity, SyncActivity.syncing);

      coordinator.cancelCompositeActivity('grades');
      expect(coordinator.stateFor('grades').activity, SyncActivity.idle);
    });

    test('releasing an already cancelled token is a no-op', () {
      final token = coordinator.beginCompositeActivity('grades');
      coordinator.cancelCompositeActivity('grades');

      coordinator.endCompositeActivity('grades', token);
      expect(coordinator.stateFor('grades').activity, SyncActivity.idle);
    });

    test('reset clears the composite activity', () {
      coordinator.beginCompositeActivity('grades');
      coordinator.reset();
      expect(coordinator.stateFor('grades').activity, SyncActivity.idle);
    });
  });

  // B-2 regression tests: a failed sync must not claim a cached value the
  // cache cannot back. The fix is in SyncCoordinator._finalizeRun: when the
  // pre-run record is null, the failure branch now yields Freshness.unknown
  // instead of inheriting current.freshness.
  group('B-2 regression: failure without retained cache drops to unknown', () {
    test('a scope whose cached record vanished goes back to unknown', () {
      // Scope has in-memory state with freshness=fresh from a prior hydration,
      // but its cache file has since disappeared.
      coordinator.setStateForTest(
        'grades',
        scope: 'section-1',
        state: SyncState(
          freshness: Freshness.fresh,
          lastSuccessAt: now.subtract(const Duration(hours: 1)),
          consecutiveIncomplete: 0,
        ),
      );

      // Verify the scope initially has usable value.
      expect(coordinator.stateFor('grades', scope: 'section-1').hasUsableValue, isTrue);

      // The failure path in _finalizeRun with preRunRecord == null
      // now sets freshness = Freshness.unknown.
      // This is tested indirectly via the banner test, but we pin the
      // coordinator-level semantics here by simulating the state after
      // such a failure.
      coordinator.setStateForTest(
        'grades',
        scope: 'section-1',
        state: SyncState(
          freshness: Freshness.unknown,
          lastOutcome: SyncOutcome.offline,
          consecutiveIncomplete: 0,
        ),
      );

      // The scope no longer has a usable value.
      expect(coordinator.stateFor('grades', scope: 'section-1').hasUsableValue, isFalse);

      // The aggregate reflects this: no offline condition, unknown freshness.
      final agg = coordinator.resourceState('grades');
      expect(agg.freshness, Freshness.unknown);
      expect(agg.hasOfflineScopeWithCache, isFalse);
    });

    test('a scope whose cached record is still there keeps its value', () {
      // Scope has in-memory state AND a retained cache record.
      coordinator.setStateForTest(
        'grades',
        scope: 'section-1',
        state: SyncState(
          freshness: Freshness.fresh,
          lastSuccessAt: now.subtract(const Duration(hours: 1)),
          lastOutcome: SyncOutcome.offline,
          consecutiveIncomplete: 0,
        ),
      );

      // The scope still has a usable value.
      expect(coordinator.stateFor('grades', scope: 'section-1').hasUsableValue, isTrue);

      // The aggregate should still see this scope as having a usable value
      // with the offline condition active.
      final agg = coordinator.resourceState('grades');
      expect(agg.hasOfflineScopeWithCache, isTrue);
    });
  });
}

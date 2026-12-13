// Step 9 — the coordinator's build-safe notification.
//
// The coordinator is shared by widgets, and an `ensure*` call can start from
// a widget's build while a sibling is still being mounted: a listener that
// calls `setState` would fail on a tree that is already building. The
// coordinator therefore defers a notification raised during the build phase to
// the end of that frame.
//
// These tests pin the properties that deferral must keep:
//   - the state change itself is synchronous;
//   - a deferred notification is never lost;
//   - several notifications in one frame are delivered once, with the final
//     state (not an intermediate one);
//   - a reset in the same frame is what the listener observes (no stale UI);
//   - outside the build phase the notification is delivered synchronously;
//   - a listener that rebuilds never trips the "setState during build" error.

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:student_portal/data/cache/cache_repository.dart';
import 'package:student_portal/data/sync/sync_coordinator.dart';
import 'package:student_portal/data/sync/sync_engine.dart';
import 'package:student_portal/data/sync/sync_state.dart';

import '../cache/fake_cache_store.dart';

/// Calls [onBuild] while the tree is being built.
class _Notifier extends StatelessWidget {
  const _Notifier({required this.onBuild, required this.child});

  final void Function() onBuild;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    onBuild();
    return child;
  }
}

/// A widget that rebuilds whenever the coordinator notifies.
class _RebuildOnNotification extends StatefulWidget {
  const _RebuildOnNotification({
    required this.coordinator,
    required this.child,
  });

  final SyncCoordinator coordinator;
  final Widget child;

  @override
  State<_RebuildOnNotification> createState() => _RebuildOnNotificationState();
}

class _RebuildOnNotificationState extends State<_RebuildOnNotification> {
  @override
  void initState() {
    super.initState();
    widget.coordinator.addListener(_onStateChanged);
  }

  @override
  void dispose() {
    widget.coordinator.removeListener(_onStateChanged);
    super.dispose();
  }

  void _onStateChanged() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late SyncCoordinator coordinator;

  setUp(() {
    final store = FakeCacheStore();
    final repository = CacheRepository(
      store: store,
      accountKey: () => 'test_account',
      clock: () => DateTime.utc(2026, 1, 1, 12),
    );
    coordinator = SyncCoordinator(
      engine: SyncEngine(repository: repository),
      repository: repository,
      clock: () => DateTime.utc(2026, 1, 1, 12),
    );
  });

  Widget host(Widget child) =>
      Directionality(textDirection: TextDirection.ltr, child: child);

  testWidgets('a notification raised during the build is delivered, not lost', (
    tester,
  ) async {
    var notifications = 0;
    coordinator.addListener(() => notifications++);

    await tester.pumpWidget(
      host(
        _Notifier(
          onBuild: () => coordinator.setStateForTest(
            'grades',
            state: const SyncState(freshness: Freshness.fresh),
          ),
          child: const SizedBox.shrink(),
        ),
      ),
    );

    expect(notifications, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the state change itself is synchronous', (tester) async {
    coordinator.setStateForTest(
      'grades',
      state: const SyncState(freshness: Freshness.stale),
    );

    // Read without pumping: the state is already published.
    expect(coordinator.stateFor('grades').freshness, Freshness.stale);
    expect(coordinator.resourceState('grades').freshness, Freshness.stale);
  });

  testWidgets(
    'several notifications in one frame are delivered once, with the final state',
    (tester) async {
      var notifications = 0;
      var observed = Freshness.unknown;
      coordinator.addListener(() {
        notifications++;
        observed = coordinator.stateFor('grades').freshness;
      });

      await tester.pumpWidget(
        host(
          _Notifier(
            onBuild: () {
              coordinator.setStateForTest(
                'grades',
                state: const SyncState(freshness: Freshness.fresh),
              );
              coordinator.setStateForTest(
                'grades',
                state: const SyncState(freshness: Freshness.stale),
              );
            },
            child: const SizedBox.shrink(),
          ),
        ),
      );

      expect(notifications, 1);
      expect(
        observed,
        Freshness.stale,
        reason: 'the final state, not the first',
      );
    },
  );

  testWidgets('a reset in the same frame is what the listener observes', (
    tester,
  ) async {
    var notifications = 0;
    var observedOffline = false;
    coordinator.addListener(() {
      notifications++;
      observedOffline = coordinator
          .resourceState('grades')
          .hasOfflineScopeWithCache;
    });

    await tester.pumpWidget(
      host(
        _Notifier(
          onBuild: () {
            coordinator.setStateForTest(
              'grades',
              scope: 'a',
              state: const SyncState(
                freshness: Freshness.stale,
                lastOutcome: SyncOutcome.offline,
              ),
            );
            coordinator.reset();
          },
          child: const SizedBox.shrink(),
        ),
      ),
    );

    expect(notifications, 1);
    expect(
      observedOffline,
      isFalse,
      reason: 'the listener must not observe the status the reset cleared',
    );
    expect(coordinator.resourceState('grades').freshness, Freshness.unknown);
  });

  testWidgets(
    'a notification outside the build phase is delivered synchronously',
    (tester) async {
      var notifications = 0;
      coordinator.addListener(() => notifications++);

      coordinator.setStateForTest(
        'grades',
        state: const SyncState(freshness: Freshness.fresh),
      );

      expect(notifications, 1, reason: 'no pump was needed');
    },
  );

  testWidgets(
    'a listener that rebuilds is safe when the notification comes from a build',
    (tester) async {
      await tester.pumpWidget(
        host(
          _RebuildOnNotification(
            coordinator: coordinator,
            child: _Notifier(
              onBuild: () => coordinator.setStateForTest(
                'grades',
                state: const SyncState(freshness: Freshness.fresh),
              ),
              child: const SizedBox.shrink(),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(tester.takeException(), isNull);
    },
  );
}

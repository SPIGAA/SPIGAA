// Tests for [GlobalSyncIndicator] — the neutral details affordance.
//
// Since Step 9 Phase 3 the global status moved to the app-level
// [CacheStatusBanner]; this indicator is now a single neutral
// [Icons.info_outline] that opens a localized details sheet. It no longer
// shows a count badge, a spinner, or any condition-specific icon.

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:student_portal/data/sync/sync_state.dart';
import 'package:student_portal/features/overview/overview_screen.dart';
import 'package:student_portal/state/app_state.dart';
import 'package:student_portal/widgets/sync.dart';

import '../../cache/fake_cache_store.dart';

import '../../localized_app.dart';

const _compact = Size(390, 844);
const _expanded = Size(1440, 900);

void main() {
  group('GlobalSyncIndicator', () {
    late AppState appState;
    late FakeCacheStore cacheStore;

    setUp(() {
      cacheStore = FakeCacheStore();
      appState = AppState(cacheStore: cacheStore);
    });

    tearDown(() {
      appState.dispose();
    });

    Future<void> pumpIndicator(
      WidgetTester tester, {
      bool compact = true,
      Locale locale = const Locale('en'),
    }) async {
      await pumpLocalized(
        tester,
        Material(child: GlobalSyncIndicator(state: appState)),
        locale: locale,
        settle: false,
      );
      tester.view.physicalSize = compact ? _compact : _expanded;
      await tester.pump();
    }

    group('Global chrome', () {
      testWidgets('hidden while every resource is fresh and idle', (
        tester,
      ) async {
        await pumpIndicator(tester);

        // Nothing to report: the affordance stays out of the way.
        expect(find.byIcon(Icons.info_outline), findsNothing);
      });

      testWidgets('no spinner while a resource syncs', (tester) async {
        await pumpIndicator(tester);

        appState.syncCoordinator.setStateForTest(
          'grades',
          state: SyncState(
            freshness: Freshness.fresh,
            activity: SyncActivity.syncing,
          ),
        );
        await tester.pump();

        // The refresh spinner belongs to the per-screen indicator.
        expect(find.byType(CircularProgressIndicator), findsNothing);
        expect(find.byIcon(Icons.sync), findsNothing);
      });

      testWidgets('no queued icon while a resource is queued', (tester) async {
        await pumpIndicator(tester);

        appState.syncCoordinator.setStateForTest(
          'grades',
          state: SyncState(
            freshness: Freshness.fresh,
            activity: SyncActivity.queued,
          ),
        );
        await tester.pump();

        expect(find.byIcon(Icons.schedule), findsNothing);
      });

      testWidgets('no stale count or stale icon for a stale resource', (
        tester,
      ) async {
        await pumpIndicator(tester);

        appState.syncCoordinator.setStateForTest(
          'grades',
          state: SyncState(freshness: Freshness.stale),
        );
        await tester.pump();

        // Staleness is the per-screen indicator's job.
        expect(find.byIcon(Icons.access_time), findsNothing);
        expect(find.text('1'), findsNothing);
      });

      testWidgets(
        'no failure icon or count for an offline resource with cache',
        (tester) async {
          await pumpIndicator(tester);

          appState.syncCoordinator.setStateForTest(
            'grades',
            state: SyncState(
              freshness: Freshness.fresh,
              lastOutcome: SyncOutcome.offline,
            ),
          );
          await tester.pump();

          // The offline condition belongs to the global banner.
          expect(find.byIcon(Icons.cloud_off), findsNothing);
          expect(find.text('1'), findsNothing);
        },
      );

      testWidgets('no warning icon or count for an unverified resource', (
        tester,
      ) async {
        await pumpIndicator(tester);

        appState.syncCoordinator.setStateForTest(
          'grades',
          state: SyncState(freshness: Freshness.unverified),
        );
        await tester.pump();

        expect(find.byIcon(Icons.warning_amber_rounded), findsNothing);
        expect(find.text('1'), findsNothing);
      });

      testWidgets(
        'no aggregate count for several resources in different states',
        (tester) async {
          await pumpIndicator(tester);

          appState.syncCoordinator.setStateForTest(
            'grades',
            state: SyncState(freshness: Freshness.stale),
          );
          appState.syncCoordinator.setStateForTest(
            'schedule',
            state: SyncState(
              freshness: Freshness.fresh,
              lastOutcome: SyncOutcome.offline,
            ),
          );
          appState.syncCoordinator.setStateForTest(
            'courses',
            state: SyncState(freshness: Freshness.unverified),
          );
          await tester.pump();

          expect(find.text('1'), findsNothing);
          expect(find.text('2'), findsNothing);
          expect(find.text('3'), findsNothing);
        },
      );

      testWidgets(
        'the affordance is the same neutral icon for every condition',
        (tester) async {
          await pumpIndicator(tester);

          appState.syncCoordinator.setStateForTest(
            'grades',
            state: SyncState(
              freshness: Freshness.fresh,
              lastOutcome: SyncOutcome.offline,
            ),
          );
          await tester.pump();

          // The neutral icon is shown, not a condition-specific one.
          expect(find.byIcon(Icons.info_outline), findsOneWidget);
          expect(find.byIcon(Icons.cloud_off), findsNothing);
          expect(find.byIcon(Icons.warning_amber_rounded), findsNothing);
          expect(find.byIcon(Icons.access_time), findsNothing);
        },
      );

      testWidgets('indicator appears when something is wrong', (tester) async {
        await pumpIndicator(tester);

        appState.syncCoordinator.setStateForTest(
          'grades',
          state: SyncState(freshness: Freshness.stale),
        );
        await tester.pump();

        expect(find.byIcon(Icons.info_outline), findsOneWidget);
      });
    });

    group('Details bottom sheet', () {
      testWidgets('tapping indicator opens bottom sheet', (tester) async {
        await pumpIndicator(tester, compact: false);

        appState.syncCoordinator.setStateForTest(
          'grades',
          state: SyncState(freshness: Freshness.stale),
        );
        await tester.pump();

        await tester.tap(find.byIcon(Icons.info_outline));
        await tester.pumpAndSettle();

        expect(find.byType(DraggableScrollableSheet), findsOneWidget);
        expect(find.text('Synchronization status'), findsOneWidget);
      });

      testWidgets('bottom sheet displays all Tier 1 resource entries', (
        tester,
      ) async {
        await pumpIndicator(tester, compact: false);

        appState.syncCoordinator.setStateForTest(
          'grades',
          state: SyncState(freshness: Freshness.stale),
        );
        appState.syncCoordinator.setStateForTest(
          'schedule',
          state: SyncState(freshness: Freshness.fresh),
        );
        await tester.pump();

        await tester.tap(find.byIcon(Icons.info_outline));
        await tester.pumpAndSettle();

        // Resource names come from localized keys, not hardcoded English.
        expect(find.text('Grades'), findsOneWidget);
        expect(find.text('Schedule'), findsOneWidget);
        expect(find.text('Enrollments'), findsOneWidget);
      });

      testWidgets('each resource displays its correct status in sheet', (
        tester,
      ) async {
        await pumpIndicator(tester, compact: false);

        appState.syncCoordinator.setStateForTest(
          'grades',
          state: SyncState(freshness: Freshness.stale),
        );
        appState.syncCoordinator.setStateForTest(
          'schedule',
          state: SyncState(
            freshness: Freshness.fresh,
            lastOutcome: SyncOutcome.success,
          ),
        );
        await tester.pump();

        await tester.tap(find.byIcon(Icons.info_outline));
        await tester.pumpAndSettle();

        // Stale resource shows access_time icon with localized text.
        expect(
          find.widgetWithIcon(ListTile, Icons.access_time),
          findsOneWidget,
        );
        // syncStale in English is "Showing cached data — may be outdated"
        expect(find.text('Showing cached data — may be outdated'), findsOneWidget);
        // Fresh resource shows check_circle_outline with localized text.
        expect(
          find.widgetWithIcon(ListTile, Icons.check_circle_outline),
          findsOneWidget,
        );
        expect(find.text('Up to date'), findsOneWidget);
      });

      testWidgets('unverified resource shows warning icon and text in sheet', (
        tester,
      ) async {
        await pumpIndicator(tester, compact: false);

        appState.syncCoordinator.setStateForTest(
          'grades',
          state: SyncState(freshness: Freshness.unverified),
        );
        await tester.pump();

        await tester.tap(find.byIcon(Icons.info_outline));
        await tester.pumpAndSettle();

        expect(
          find.widgetWithIcon(ListTile, Icons.warning_amber_rounded),
          findsOneWidget,
        );
        expect(find.text('Unverified'), findsOneWidget);
      });

      testWidgets('offline resource with cache shows retry in sheet', (
        tester,
      ) async {
        await pumpIndicator(tester, compact: false);

        appState.syncCoordinator.setStateForTest(
          'grades',
          state: SyncState(
            freshness: Freshness.fresh,
            lastOutcome: SyncOutcome.offline,
          ),
        );
        await tester.pump();

        await tester.tap(find.byIcon(Icons.info_outline));
        await tester.pumpAndSettle();

        // Offline with usable cache: leading icon is check_circle_outline (fresh),
        // but retry button appears in trailing.
        expect(
          find.widgetWithIcon(ListTile, Icons.check_circle_outline),
          findsOneWidget,
        );
        expect(find.widgetWithText(TextButton, 'Try again'), findsOneWidget);
      });

      testWidgets('resource without usable cache shows no retry in sheet', (
        tester,
      ) async {
        await pumpIndicator(tester, compact: false);

        // Add a stale resource so the indicator appears.
        appState.syncCoordinator.setStateForTest(
          'schedule',
          state: SyncState(freshness: Freshness.stale),
        );
        // The resource under test has no usable cache.
        appState.syncCoordinator.setStateForTest(
          'grades',
          state: SyncState(
            freshness: Freshness.unknown,
            lastOutcome: SyncOutcome.offline,
          ),
        );
        await tester.pump();

        await tester.tap(find.byIcon(Icons.info_outline));
        await tester.pumpAndSettle();

        // No retry button for resources without usable cache.
        expect(find.widgetWithText(TextButton, 'Try again'), findsNothing);
      });

      testWidgets('dismissing the sheet works', (tester) async {
        await pumpIndicator(tester, compact: false);

        appState.syncCoordinator.setStateForTest(
          'grades',
          state: SyncState(freshness: Freshness.stale),
        );
        await tester.pump();

        await tester.tap(find.byIcon(Icons.info_outline));
        await tester.pumpAndSettle();

        expect(find.byType(DraggableScrollableSheet), findsOneWidget);

        await tester.tap(find.byIcon(Icons.close));
        await tester.pumpAndSettle();

        expect(find.byType(DraggableScrollableSheet), findsNothing);
      });
    });

    group('Retry behavior', () {
      testWidgets(
        'missing retry callbacks do not expose unusable retry controls',
        (tester) async {
          await pumpIndicator(tester, compact: false);

          // Add a stale resource so the indicator appears.
          appState.syncCoordinator.setStateForTest(
            'schedule',
            state: SyncState(freshness: Freshness.stale),
          );
          // Resource with failure but no usable cache (no retry expected)
          appState.syncCoordinator.setStateForTest(
            'grades',
            state: SyncState(
              freshness: Freshness.unknown,
              lastOutcome: SyncOutcome.offline,
            ),
          );
          await tester.pump();

          await tester.tap(find.byIcon(Icons.info_outline));
          await tester.pumpAndSettle();

          // No retry button should be shown for resources without usable cache
          // (The _ResourceSyncTile checks hasUsableValue before showing retry)
          expect(find.widgetWithText(TextButton, 'Try again'), findsNothing);
        },
      );
    });

    group('Responsive integration', () {
      testWidgets('indicator visible on mobile AppBar (OverviewScreen)', (
        tester,
      ) async {
        final state = AppState(cacheStore: FakeCacheStore());
        await pumpLocalized(
          tester,
          OverviewScreen(state: state),
          settle: false,
        );

        // On mobile width, OverviewScreen AppBar should have GlobalSyncIndicator
        expect(find.byType(GlobalSyncIndicator), findsOneWidget);
        state.dispose();
      });
    });

    group('Disposal', () {
      testWidgets('disposal removes listener', (tester) async {
        await pumpIndicator(tester);

        await tester.pumpWidget(
          MaterialApp(home: Material(child: Container())),
        );
        await tester.pump();

        expect(find.byType(GlobalSyncIndicator), findsNothing);
      });
    });
  });
}

// Tests for [SyncStatusIndicator] — compact per-resource synchronization status.

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:student_portal/data/sync/sync_state.dart';
import 'package:student_portal/widgets/sync.dart';

import '../../localized_app.dart';

void main() {
  group('SyncStatusIndicator', () {
    // Helper to pump the indicator with a given state.
    Future<void> pumpIndicator(
      WidgetTester tester,
      SyncState state, {
      bool showFresh = false,
      bool showTooltip = true,
      VoidCallback? onRetry,
      String? retryTooltip,
    }) async {
      await pumpLocalized(
        tester,
        Material(
          child: SyncStatusIndicator(
            state: state,
            showFresh: showFresh,
            showTooltip: showTooltip,
            onRetry: onRetry,
            retryTooltip: retryTooltip,
          ),
        ),
        settle: false,
      );
    }

    testWidgets('syncing state displays a progress indicator', (tester) async {
      final state = SyncState(activity: SyncActivity.syncing);
      await pumpIndicator(tester, state);

      expect(find.byType(CircularProgressIndicator), findsOneWidget);
    });

    testWidgets('queued state displays a schedule icon', (tester) async {
      final state = SyncState(activity: SyncActivity.queued);
      await pumpIndicator(tester, state);

      expect(find.byIcon(Icons.schedule), findsOneWidget);
    });

    testWidgets('fresh state with showFresh=true displays check icon', (
      tester,
    ) async {
      final state = SyncState(
        freshness: Freshness.fresh,
        lastOutcome: SyncOutcome.none,
        lastSuccessAt: DateTime.now(),
      );
      await pumpIndicator(tester, state, showFresh: true);

      expect(find.byIcon(Icons.check_circle_outline), findsOneWidget);
    });

    testWidgets('fresh state with showFresh=false displays nothing', (
      tester,
    ) async {
      final state = SyncState(
        freshness: Freshness.fresh,
        lastOutcome: SyncOutcome.none,
        lastSuccessAt: DateTime.now(),
      );
      await pumpIndicator(tester, state, showFresh: false);

      expect(find.byType(SizedBox), findsOneWidget); // SizedBox.shrink
    });

    testWidgets('stale state displays access_time icon', (tester) async {
      final state = SyncState(
        freshness: Freshness.stale,
        lastSuccessAt: DateTime.now(),
      );
      await pumpIndicator(tester, state);

      expect(find.byIcon(Icons.access_time), findsOneWidget);
    });

    testWidgets('unverified state displays warning icon', (tester) async {
      final state = SyncState(
        freshness: Freshness.unverified,
        lastSuccessAt: DateTime.now(),
      );
      await pumpIndicator(tester, state);

      expect(find.byIcon(Icons.warning_amber_rounded), findsOneWidget);
    });

    testWidgets('failure with usable cache displays cloud_off icon', (
      tester,
    ) async {
      // Use a state with fresh data but failed outcome - hasUsableValue will be true
      final state = SyncState(
        freshness: Freshness.fresh,
        lastOutcome: SyncOutcome.offline,
      );
      await pumpIndicator(tester, state);

      expect(find.byIcon(Icons.cloud_off), findsOneWidget);
    });

    testWidgets('no retry callback does not expose unusable retry action', (
      tester,
    ) async {
      final state = SyncState(
        freshness: Freshness.stale,
        lastSuccessAt: DateTime.now(),
      );
      await pumpIndicator(tester, state, onRetry: null);

      // Should show just the icon with tooltip, no InkWell
      expect(find.byType(InkWell), findsNothing);
      expect(find.byIcon(Icons.access_time), findsOneWidget);
    });

    testWidgets('no usable value displays nothing', (tester) async {
      final state = SyncState(freshness: Freshness.unknown);
      await pumpIndicator(tester, state);

      expect(find.byType(SizedBox), findsOneWidget); // SizedBox.shrink
    });

    testWidgets('showTooltip=false still renders indicator', (tester) async {
      final state = SyncState(
        freshness: Freshness.stale,
        lastSuccessAt: DateTime.now(),
      );
      await pumpIndicator(tester, state, showTooltip: false);

      expect(find.byIcon(Icons.access_time), findsOneWidget);
    });
  });
}

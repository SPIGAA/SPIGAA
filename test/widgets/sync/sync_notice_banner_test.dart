// Tests for [SyncNoticeListener].

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:student_portal/data/sync/sync_notice.dart';
import 'package:student_portal/state/app_state.dart';
import 'package:student_portal/widgets/sync.dart';

import '../../cache/fake_cache_store.dart';

import '../../localized_app.dart';

void main() {
  group('SyncNoticeListener', () {
    late AppState appState;
    late FakeCacheStore cacheStore;

    setUp(() {
      cacheStore = FakeCacheStore();
      appState = AppState(cacheStore: cacheStore);
    });

    tearDown(() {
      appState.dispose();
    });

    Future<void> pumpListener(
      WidgetTester tester, {
      String? resourceFilter,
      void Function(SyncNotice notice)? onRetry,
    }) async {
      await pumpLocalized(
        tester,
        MaterialApp(
          home: Scaffold(
            body: SyncNoticeListener(
              state: appState,
              resourceFilter: resourceFilter,
              onRetry: onRetry,
              autoDismiss: null, // Disable auto-dismiss for tests
              child: Container(),
            ),
          ),
        ),
        settle: false,
      );
    }

    testWidgets('listener builds and subscribes', (tester) async {
      await pumpListener(tester);
      expect(find.byType(SyncNoticeListener), findsOneWidget);
    });

    testWidgets('listener builds with resourceFilter', (tester) async {
      await pumpListener(tester, resourceFilter: 'grades');
      expect(find.byType(SyncNoticeListener), findsOneWidget);
    });

    testWidgets('listener disposal removes subscriptions', (tester) async {
      await pumpListener(tester);

      // Emit a notice
      appState.syncCoordinator.emitNoticeForTest(
        SyncNotice(
          kind: SyncNoticeKind.failed,
          resource: 'grades',
          at: DateTime.now(),
        ),
      );
      await tester.pump();

      // Dispose by pumping a new widget without the listener
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: Container())));
      await tester.pump();

      // Add another notice - should not crash
      appState.syncCoordinator.emitNoticeForTest(
        SyncNotice(
          kind: SyncNoticeKind.failed,
          resource: 'grades',
          at: DateTime.now().add(const Duration(seconds: 1)),
        ),
      );
      await tester.pump();

      // Listener is disposed, no crash
      expect(find.byType(SyncNoticeListener), findsNothing);
    });

    testWidgets('onRetry callback is accepted', (tester) async {
      await pumpListener(tester, onRetry: (_) {});

      // The listener builds without crashing
      expect(find.byType(SyncNoticeListener), findsOneWidget);
    });
  });
}

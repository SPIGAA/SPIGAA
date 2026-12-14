// Tests for [SyncNoticeListener].
//
// Since Step 9 Phase 3 the app-level listener only turns `changed` notices
// into a global banner: the "updated" affordance. `failed` and `staleOffline`
// describe *conditions*, and those are owned by the app-level
// `CacheStatusBanner` (outline §7.8) — rendering them here as well would put
// two global banners on screen for the same condition.
//
// The notice feed itself is unchanged: the notices are still produced and
// still listed, they are simply not turned into a second global banner.

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:student_portal/data/sync/sync_notice.dart';
import 'package:student_portal/state/app_state.dart';
import 'package:student_portal/widgets/sync.dart';

import '../../cache/fake_cache_store.dart';

import '../../localized_app.dart';

/// The text of the "changed" banner (Portuguese).
const _changedText = 'Atualizado';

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
      // The listener reads the app's localized strings, so it has to live
      // under the localized MaterialApp that [pumpLocalized] builds.
      await pumpLocalized(
        tester,
        Scaffold(
          body: SyncNoticeListener(
            state: appState,
            resourceFilter: resourceFilter,
            onRetry: onRetry,
            autoDismiss: null, // Disable auto-dismiss for tests
            child: Container(),
          ),
        ),
        settle: false,
      );
    }

    /// Emits [notice] and lets the listener rebuild.
    ///
    /// The listener observes the [AppState], so the app has to publish a
    /// notification for the new notice to be seen — exactly what the app does
    /// around the operations that produce notices.
    Future<void> emit(SyncNotice notice, WidgetTester tester) async {
      appState.syncCoordinator.emitNoticeForTest(notice);
      appState.notifyListeners();
      await tester.pump();
      // The banner is raised from a post-frame callback.
      await tester.pump();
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

    testWidgets('a changed notice shows a global banner', (tester) async {
      await pumpListener(tester);

      await emit(
        SyncNotice(
          kind: SyncNoticeKind.changed,
          resource: 'grades',
          at: DateTime.now(),
        ),
        tester,
      );

      expect(find.text(_changedText), findsOneWidget);
      // The notice is still in the feed.
      expect(appState.syncNotices, hasLength(1));
    });

    testWidgets('a failed notice does NOT show a global banner', (tester) async {
      await pumpListener(tester);

      await emit(
        SyncNotice(
          kind: SyncNoticeKind.failed,
          resource: 'grades',
          at: DateTime.now(),
        ),
        tester,
      );

      // Failed is a condition, not an event — the banner owns it.
      expect(find.byType(MaterialBanner), findsNothing);
      // But the notice is still in the feed.
      expect(appState.syncNotices, hasLength(1));
    });

    testWidgets('a staleOffline notice does NOT show a global banner', (
      tester,
    ) async {
      await pumpListener(tester);

      await emit(
        SyncNotice(
          kind: SyncNoticeKind.staleOffline,
          resource: 'grades',
          at: DateTime.now(),
        ),
        tester,
      );

      // StaleOffline is a condition — the banner owns it.
      expect(find.byType(MaterialBanner), findsNothing);
      // But the notice is still in the feed.
      expect(appState.syncNotices, hasLength(1));
    });

    testWidgets('a changed notice still shows after a failed one', (tester) async {
      await pumpListener(tester);

      // First emit a failed notice (should not show)
      await emit(
        SyncNotice(
          kind: SyncNoticeKind.failed,
          resource: 'grades',
          at: DateTime.now(),
        ),
        tester,
      );

      // Then emit a changed notice (should show)
      await emit(
        SyncNotice(
          kind: SyncNoticeKind.changed,
          resource: 'grades',
          at: DateTime.now().add(const Duration(seconds: 1)),
        ),
        tester,
      );

      expect(find.text(_changedText), findsOneWidget);
    });

    testWidgets('a changed notice under a resource filter is shown', (tester) async {
      await pumpListener(tester, resourceFilter: 'grades');

      await emit(
        SyncNotice(
          kind: SyncNoticeKind.changed,
          resource: 'grades',
          at: DateTime.now(),
        ),
        tester,
      );

      expect(find.text(_changedText), findsOneWidget);
    });

    testWidgets('a changed notice for a different resource is filtered out', (
      tester,
    ) async {
      await pumpListener(tester, resourceFilter: 'grades');

      await emit(
        SyncNotice(
          kind: SyncNoticeKind.changed,
          resource: 'schedule',
          at: DateTime.now(),
        ),
        tester,
      );

      expect(find.text(_changedText), findsNothing);
    });

    testWidgets('a failed notice under a resource filter is not shown either', (
      tester,
    ) async {
      await pumpListener(tester, resourceFilter: 'grades');

      await emit(
        SyncNotice(
          kind: SyncNoticeKind.failed,
          resource: 'grades',
          at: DateTime.now(),
        ),
        tester,
      );

      expect(find.byType(MaterialBanner), findsNothing);
    });

    testWidgets('started and succeeded notices never show a banner', (tester) async {
      await pumpListener(tester);

      await emit(
        SyncNotice(
          kind: SyncNoticeKind.started,
          resource: 'grades',
          at: DateTime.now(),
        ),
        tester,
      );
      expect(find.byType(MaterialBanner), findsNothing);

      await emit(
        SyncNotice(
          kind: SyncNoticeKind.succeeded,
          resource: 'grades',
          at: DateTime.now().add(const Duration(seconds: 1)),
        ),
        tester,
      );
      expect(find.byType(MaterialBanner), findsNothing);
    });
  });
}
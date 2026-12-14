// Step 9 — the global cache-status banner (plan §9, outline §7).
//
// The banner is a projection of the coordinator's derived aggregate: it owns
// no state, reads nothing from the device, and renders at most one condition
// line. These tests pin the rendered behaviour, not the implementation.
//
// The three conditions are:
//   - offline: a scope could not be refreshed and its cached value is shown;
//   - unverified: a scope's cached value is past its trust window;
//   - repeated incomplete: a scope could not be verified three times in a row.
//
// Every condition is gated by the usable-cache predicate: a scope that holds
// nothing to show is owned by the screen-level error state, so the banner
// stays silent for it.

import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:student_portal/app/app.dart';
import 'package:student_portal/data/cache/account_store.dart';
import 'package:student_portal/data/cache/cache_key.dart';
import 'package:student_portal/data/cache/cache_record.dart';
import 'package:student_portal/data/cache/cache_repository.dart';
import 'package:student_portal/data/sync/resource_spec.dart';
import 'package:student_portal/data/sync/sync_coordinator.dart';
import 'package:student_portal/data/sync/sync_engine.dart';
import 'package:student_portal/data/sync/sync_notice.dart';
import 'package:student_portal/data/sync/sync_state.dart';
import 'package:student_portal/models.dart';
import 'package:student_portal/state/app_state.dart';
import 'package:student_portal/widgets/cache_status_banner.dart';

import '../cache/fake_cache_store.dart';
import '../classic_fixtures.dart';
import '../localized_app.dart';

// The three condition lines, in the order the banner shows them.
const _ptOffline = 'Offline — mostrando dados em cache';
const _ptUnverified = 'Estes dados são mais antigos que a janela de confiança';
const _ptIncomplete = 'Não foi possível verificar alguns dados';
const _enOffline = 'Offline — showing cached data';
const _enUnverified = 'This data is older than the trust window';
const _enIncomplete = 'Some data could not be verified';

/// Every text the banner can render (Portuguese).
const _conditionTexts = <String>[_ptOffline, _ptUnverified, _ptIncomplete];

/// A scope identifier that must never reach the screen.
const _scopeId = '20261MAT1001';

GradeComponent _grade(String description) => GradeComponent(
  description: description,
  officialAverage: 7,
  finalResult: null,
  year: 2026,
  term: 1,
  units: const <GradeUnit>[],
);

void main() {
  late FakeCacheStore store;
  late CacheRepository repository;
  late SyncCoordinator coordinator;
  late String? accountKey;
  late DateTime now;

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

  void seedGrade({
    required String scope,
    required DateTime validatedAt,
    required GradeComponent grade,
  }) {
    final codec = ResourceCatalog.grades.codec;
    store.seed(
      CacheKey(
        accountKey: 'test_account',
        resource: 'grades',
        scopeId: scope,
      ),
      CacheEnvelope(
        account: 'test_account',
        resource: 'grades',
        scope: scope,
        storedAt: validatedAt,
        validatedAt: validatedAt,
        digest: codec.digest(grade),
        data: codec.encode(grade),
      ),
    );
    coordinator.setStateForTest(
      'grades',
      scope: scope,
      state: SyncState(
        freshness: Freshness.fresh,
        lastOutcome: SyncOutcome.success,
        lastSuccessAt: validatedAt,
      ),
    );
  }

  Future<void> pumpBanner(
    WidgetTester tester, {
    Locale locale = const Locale('pt'),
  }) async {
    await pumpLocalized(
      tester,
      CacheStatusBanner(coordinator: coordinator),
      locale: locale,
    );
  }

  /// The text currently rendered by the banner.
  List<String> renderedTexts(WidgetTester tester) => tester
      .widgetList<Text>(find.byType(Text))
      .map((text) => text.data ?? text.textSpan?.toPlainText() ?? '')
      .toList();

  /// The banner is hidden: none of its condition lines is on screen.
  void expectHidden(WidgetTester tester) {
    for (final text in _conditionTexts) {
      expect(
        find.text(text),
        findsNothing,
        reason: 'the banner must be hidden',
      );
    }
  }

  /// The banner shows exactly one condition line, and it is [shown].
  void expectOnly(WidgetTester tester, String shown) {
    for (final text in _conditionTexts) {
      expect(
        find.text(text),
        text == shown ? findsOneWidget : findsNothing,
        reason: 'the banner shows exactly one condition line',
      );
    }
  }

  group('the offline condition', () {
    testWidgets(
      'shows the offline line when an offline scope still has a usable value',
      (tester) async {
        coordinator.setStateForTest(
          'grades',
          scope: 'a',
          state: const SyncState(
            freshness: Freshness.stale,
            lastOutcome: SyncOutcome.offline,
          ),
        );

        await pumpBanner(tester);

        expectOnly(tester, _ptOffline);
      },
    );

    testWidgets(
      'hides the offline line when the offline scope has no usable value',
      (tester) async {
        coordinator.setStateForTest(
          'grades',
          scope: 'a',
          state: const SyncState(
            freshness: Freshness.unknown,
            lastOutcome: SyncOutcome.offline,
          ),
        );

        await pumpBanner(tester);

        expectHidden(tester);
      },
    );
  });

  group('the unverified condition', () {
    testWidgets(
      'shows the unverified line when a scope is past the trust window',
      (tester) async {
        // A grade written 15 days ago: the grades trust window is 14 days.
        final writtenAt = DateTime.utc(
          2026,
          1,
          1,
          12,
        ).subtract(const Duration(days: 15));
        now = writtenAt;
        seedGrade(
          scope: 'a',
          validatedAt: writtenAt,
          grade: _grade('Subject A'),
        );
        now = DateTime.utc(2026, 1, 1, 12);
        coordinator.reset();
        await coordinator.readAllCachedAndHydrate(ResourceCatalog.grades);

        expect(
          coordinator.stateFor('grades', scope: 'a').freshness,
          Freshness.unverified,
        );

        await pumpBanner(tester);

        expectOnly(tester, _ptUnverified);
      },
    );

    testWidgets(
      'hides the unverified line when the scope has no usable value',
      (tester) async {
        final writtenAt = DateTime.utc(
          2026,
          1,
          1,
          12,
        ).subtract(const Duration(days: 15));
        now = writtenAt;
        seedGrade(
          scope: 'a',
          validatedAt: writtenAt,
          grade: _grade('Subject A'),
        );
        now = DateTime.utc(2026, 1, 1, 12);

        // The cache is lost before the app reads it: there is nothing to show,
        // so the screen's own empty state owns the case.
        store.corrupt(
          CacheKey(
            accountKey: 'test_account',
            resource: 'grades',
            scopeId: 'a',
          ),
        );
        coordinator.reset();
        await coordinator.readAllCachedAndHydrate(ResourceCatalog.grades);

        expect(
          coordinator.stateFor('grades', scope: 'a').freshness,
          Freshness.unknown,
        );

        await pumpBanner(tester);

        expectHidden(tester);
      },
    );
  });

  group('the repeated incomplete condition', () {
    testWidgets('shows the incomplete line after three incomplete results', (
      tester,
    ) async {
      seedGrade(
        scope: 'a',
        validatedAt: now,
        grade: _grade('Subject A'),
      );
      for (var i = 0; i < 3; i++) {
        coordinator.recordIncomplete(spec: ResourceCatalog.grades, scope: 'a');
      }

      expect(
        coordinator.stateFor('grades', scope: 'a').consecutiveIncomplete,
        3,
      );

      await pumpBanner(tester);

      expectOnly(tester, _ptIncomplete);
    });

    testWidgets(
      'hides the incomplete line when the scope has no usable value',
      (tester) async {
        for (var i = 0; i < 3; i++) {
          coordinator.recordIncomplete(
            spec: ResourceCatalog.grades,
            scope: 'a',
          );
        }

        expect(
          coordinator.stateFor('grades', scope: 'a').consecutiveIncomplete,
          3,
        );
        expect(
          coordinator.stateFor('grades', scope: 'a').freshness,
          Freshness.unknown,
        );

        await pumpBanner(tester);

        expectHidden(tester);
      },
    );
  });

  testWidgets('hides the banner again after a successful refresh', (
    tester,
  ) async {
    seedGrade(
      scope: 'a',
      validatedAt: now,
      grade: _grade('Subject A'),
    );

    coordinator.setStateForTest(
      'grades',
      scope: 'a',
      state: SyncState(
        freshness: Freshness.stale,
        lastOutcome: SyncOutcome.offline,
        lastSuccessAt: now,
      ),
    );

    await pumpBanner(tester);
    expectOnly(tester, _ptOffline);

    // A successful refresh is the scope's last completed attempt: it replaces
    // the offline outcome.
    seedGrade(
      scope: 'a',
      validatedAt: now,
      grade: _grade('Subject A updated'),
    );
    await tester.pump();

    expectHidden(tester);
  });

  testWidgets('reports the affected scope only in a mixed set of scopes', (
    tester,
  ) async {
    // One scope could not be refreshed but still has something to show.
    coordinator.setStateForTest(
      'grades',
      scope: 'a',
      state: const SyncState(
        freshness: Freshness.stale,
        lastOutcome: SyncOutcome.offline,
      ),
    );
    // One scope is fresh: it says nothing about the others.
    coordinator.setStateForTest(
      'grades',
      scope: 'b',
      state: const SyncState(freshness: Freshness.fresh),
    );
    // One scope failed with nothing to show: the screen owns that case.
    coordinator.setStateForTest(
      'grades',
      scope: 'c',
      state: const SyncState(
        freshness: Freshness.unknown,
        lastOutcome: SyncOutcome.offline,
      ),
    );

    await pumpBanner(tester);
    expectOnly(tester, _ptOffline);

    // When the usable scope recovers, the scope without a value cannot keep
    // the banner alive.
    coordinator.setStateForTest(
      'grades',
      scope: 'a',
      state: const SyncState(freshness: Freshness.fresh),
    );
    await tester.pump();

    expectHidden(tester);
  });

  testWidgets('never renders a raw scope identifier', (tester) async {
    coordinator.setStateForTest(
      'grades',
      scope: _scopeId,
      state: const SyncState(
        freshness: Freshness.stale,
        lastOutcome: SyncOutcome.offline,
      ),
    );

    await pumpBanner(tester);

    expectOnly(tester, _ptOffline);
    expect(find.textContaining(_scopeId), findsNothing);
    for (final text in renderedTexts(tester)) {
      expect(
        text.contains(_scopeId),
        isFalse,
        reason: 'a scope identifier must never reach the screen',
      );
    }
  });

  testWidgets('never renders a synced or success state', (tester) async {
    // Everything fresh and validated: there is no success representation.
    coordinator.setStateForTest(
      'grades',
      scope: 'a',
      state: const SyncState(
        freshness: Freshness.fresh,
        lastOutcome: SyncOutcome.success,
      ),
    );

    await pumpBanner(tester);
    expectHidden(tester);

    // Even while a condition is on, no "synced" wording appears.
    coordinator.setStateForTest(
      'grades',
      scope: 'a',
      state: const SyncState(
        freshness: Freshness.stale,
        lastOutcome: SyncOutcome.offline,
      ),
    );
    await tester.pump();

    for (final text in renderedTexts(tester)) {
      expect(text.toLowerCase(), isNot(contains('sync')));
      expect(text.toLowerCase(), isNot(contains('sincroniz')));
    }
  });

  testWidgets('hides the banner after an account reset', (tester) async {
    coordinator.setStateForTest(
      'grades',
      scope: 'a',
      state: const SyncState(
        freshness: Freshness.stale,
        lastOutcome: SyncOutcome.offline,
      ),
    );

    await pumpBanner(tester);
    expectOnly(tester, _ptOffline);

    // The account was reset (logout or switch): no state survives it.
    coordinator.reset();
    await tester.pump();

    expectHidden(tester);

    // The same is true while no account is bound at all.
    coordinator.setStateForTest(
      'grades',
      scope: 'a',
      state: const SyncState(
        freshness: Freshness.stale,
        lastOutcome: SyncOutcome.offline,
      ),
    );
    accountKey = null;
    await tester.pump();

    expectHidden(tester);
  });

  testWidgets('renders every condition in English and Portuguese', (
    tester,
  ) async {
    final cases = <(SyncState, String, String)>[
      (
        const SyncState(
          freshness: Freshness.stale,
          lastOutcome: SyncOutcome.offline,
        ),
        _enOffline,
        _ptOffline,
      ),
      (
        const SyncState(freshness: Freshness.unverified),
        _enUnverified,
        _ptUnverified,
      ),
      (
        const SyncState(
          freshness: Freshness.stale,
          lastOutcome: SyncOutcome.incomplete,
          consecutiveIncomplete: 3,
        ),
        _enIncomplete,
        _ptIncomplete,
      ),
    ];

    for (final (state, en, pt) in cases) {
      coordinator.setStateForTest('grades', scope: 'a', state: state);

      await pumpBanner(tester, locale: const Locale('en'));
      expect(find.text(en), findsOneWidget);
      expect(find.text(pt), findsNothing);

      await pumpBanner(tester, locale: const Locale('pt'));
      expect(find.text(pt), findsOneWidget);
      expect(find.text(en), findsNothing);
    }
  });

  group('the banner stays out of the way', () {
    testWidgets('hides the banner when everything is fresh', (tester) async {
      coordinator.setStateForTest(
        'grades',
        scope: 'a',
        state: const SyncState(freshness: Freshness.fresh),
      );
      coordinator.setStateForTest(
        'courses',
        state: const SyncState(freshness: Freshness.fresh),
      );

      await pumpBanner(tester);

      expectHidden(tester);
    });

    testWidgets('hides the banner when the data is merely stale', (
      tester,
    ) async {
      // Stale but online: the per-screen indicator owns staleness.
      coordinator.setStateForTest(
        'grades',
        scope: 'a',
        state: const SyncState(
          freshness: Freshness.stale,
          lastOutcome: SyncOutcome.unchanged,
        ),
      );

      await pumpBanner(tester);

      expectHidden(tester);
    });

    testWidgets('hides the banner while a refresh is in progress', (
      tester,
    ) async {
      coordinator.setStateForTest(
        'grades',
        scope: 'a',
        state: const SyncState(
          freshness: Freshness.stale,
          lastOutcome: SyncOutcome.offline,
        ),
      );

      // The refresh in progress belongs to the per-screen indicator.
      final token = coordinator.beginCompositeActivity('grades');

      await pumpBanner(tester);
      expectHidden(tester);

      // When the refresh settles without recovering the scope, the condition
      // is reported again.
      coordinator.endCompositeActivity('grades', token);
      await tester.pump();

      expectOnly(tester, _ptOffline);
    });

    testWidgets('removes its coordinator listener when disposed', (
      tester,
    ) async {
      await pumpBanner(tester);

      // Take the banner out of the tree.
      await tester.pumpWidget(const SizedBox.shrink());

      // The coordinator may still notify: the disposed banner must not react.
      coordinator.setStateForTest(
        'grades',
        scope: 'a',
        state: const SyncState(
          freshness: Freshness.stale,
          lastOutcome: SyncOutcome.offline,
        ),
      );
      await tester.pump();

      expect(tester.takeException(), isNull);
    });
  });

  group('a scope without cached data never reports offline', () {
    testWidgets('a failed scope whose cached record vanished stays silent', (
      tester,
    ) async {
      // The scope was hydrated and believes it still holds a usable value.
      seedGrade(
        scope: 'a',
        validatedAt: now,
        grade: _grade('Subject A'),
      );
      expect(coordinator.stateFor('grades', scope: 'a').hasUsableValue, isTrue);

      // The cache file is gone (removed by the OS, or unreadable): there is
      // nothing left to show.
      store.corrupt(
        CacheKey(accountKey: 'test_account', resource: 'grades', scopeId: 'a'),
      );

      coordinator.setStateForTest(
        'grades',
        scope: 'a',
        state: const SyncState(
          freshness: Freshness.unknown,
          lastOutcome: SyncOutcome.offline,
        ),
      );

      // The scope dropped to "nothing usable", so the banner must not claim
      // that cached data is being shown.
      expect(
        coordinator.stateFor('grades', scope: 'a').hasUsableValue,
        isFalse,
      );
      await pumpBanner(tester);
      expectHidden(tester);
    });
  });

  group('one condition at a time', () {
    testWidgets('reports the conditions with a fixed precedence', (
      tester,
    ) async {
      // Offline wins over unverified and over repeated incomplete.
      coordinator.setStateForTest(
        'grades',
        scope: 'a',
        state: const SyncState(
          freshness: Freshness.unverified,
          lastOutcome: SyncOutcome.offline,
          consecutiveIncomplete: 3,
        ),
      );

      await pumpBanner(tester);
      expectOnly(tester, _ptOffline);

      // Unverified wins over repeated incomplete.
      coordinator.setStateForTest(
        'grades',
        scope: 'a',
        state: const SyncState(
          freshness: Freshness.unverified,
          consecutiveIncomplete: 3,
        ),
      );
      await tester.pump();

      expectOnly(tester, _ptUnverified);
    });

    testWidgets('reports the condition of the coordinator aggregate', (
      tester,
    ) async {
      coordinator.setStateForTest(
        'grades',
        scope: 'a',
        state: const SyncState(
          freshness: Freshness.stale,
          lastOutcome: SyncOutcome.offline,
        ),
      );

      // The banner is a projection of the aggregate, nothing else.
      expect(
        CacheStatusBanner.conditionFor(coordinator),
        CacheStatusCondition.offline,
      );
      expect(
        coordinator.resourceState('grades').hasOfflineScopeWithCache,
        isTrue,
      );

      await pumpBanner(tester);

      expectOnly(tester, _ptOffline);
    });
  });

  group('App-level mount', () {
    const appUsername = 'student';
    const appStudentId = 700001;

    late FakeCacheStore appStore;
    late AccountStore appAccountStore;

    /// Pumps until [condition] holds, so the test never depends on a fixed
    /// number of frames.
    Future<void> pumpUntil(
      WidgetTester tester,
      bool Function() condition,
    ) async {
      for (var i = 0; i < 50 && !condition(); i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
      // One more frame: the widgets that were marked dirty while the
      // condition was met still have to rebuild.
      await tester.pump();
    }

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      appAccountStore = AccountStore(random: Random(7));
      final accountKey = await appAccountStore.accountKeyFor(appUsername);
      await appAccountStore.bind(
        username: appUsername,
        accessToken: 'access',
        refreshToken: 'refresh',
        expiresAt: DateTime.now().add(const Duration(hours: 1)),
        studentId: appStudentId,
      );

      appStore = FakeCacheStore();
      final repository = CacheRepository(
        store: appStore,
        accountKey: () => accountKey,
      );
      await repository.write(
        resource: ResourceCatalog.profile.id,
        codec: ResourceCatalog.profile.codec,
        value: const UserProfile(
          username: appUsername,
          name: 'Cached',
          surname: 'Student',
          email: 'cached@example.invalid',
        ),
      );
    });

    AppState buildAppState() => AppState(
      client: MockClient((_) async => http.Response('Unavailable', 503)),
      accountStore: appAccountStore,
      cacheStore: appStore,
      classicSourceOverride: FakeClassicSource(),
    );

    testWidgets(
      'the app shows exactly one global banner for an offline scope',
      (tester) async {
        final appState = buildAppState();

        await tester.pumpWidget(
          StudentPortalApp(state: appState, locale: const Locale('pt')),
        );
        await pumpUntil(tester, () => appState.status == AppStatus.ready);

        // The banner is mounted at app level, above the navigator.
        expect(find.byType(CacheStatusBanner), findsOneWidget);

        // Exactly one condition line — not two banners for one condition.
        expect(find.text(_ptOffline), findsOneWidget);

        // The banner is really laid out above the navigator, not a zero-size
        // box hidden in the tree.
        final bannerRect = tester.getRect(find.byType(CacheStatusBanner));
        expect(bannerRect.height, greaterThan(0));
        expect(bannerRect.width, greaterThan(0));
        expect(
          bannerRect.top,
          lessThan(tester.getSize(find.byType(Scaffold).first).height / 2),
          reason: 'the banner sits at the top of the app shell',
        );

        // The app-level notice listener did not raise a competing banner.
        expect(find.byType(MaterialBanner), findsNothing);

        // The notice feed itself is unchanged: the notice is still there.
        expect(
          appState.syncNotices.map((notice) => notice.kind),
          contains(SyncNoticeKind.staleOffline),
        );
      },
    );

    testWidgets('the app mounts the banner but keeps it hidden without an '
        'account', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final appState = AppState(
        client: MockClient((_) async => http.Response('Unavailable', 503)),
        cacheStore: FakeCacheStore(),
        classicSourceOverride: FakeClassicSource(),
      );

      await tester.pumpWidget(
        StudentPortalApp(state: appState, locale: const Locale('pt')),
      );
      await pumpUntil(tester, () => appState.status == AppStatus.loggedOut);

      // The banner is part of the app shell...
      expect(find.byType(CacheStatusBanner), findsOneWidget);
      // ...but there is no cache to report on.
      expect(find.text(_ptOffline), findsNothing);
      expect(find.text(_ptUnverified), findsNothing);
      expect(find.text(_ptIncomplete), findsNothing);
    });
  });
}

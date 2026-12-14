// Step 9 — the §12 airplane-mode acceptance gate (plan §12, outline §10.4).
//
// The test drives the real AppState with the fakes the repository already
// has: a gated HTTP client for Meu IFSC and a FakeClassicSource for SIGAA.
// It proves the three guarantees of §10.4:
//
//   A. cache-first hydration — the cached data is published and usable before
//      any network attempt completes, and the global banner is silent;
//   B. a failed revalidation never destroys the cache — the stored records
//      keep their digest, scope and validation time, nothing is written or
//      deleted, and the global banner reports the offline condition exactly
//      once;
//   C. recovery without a restart — when the network comes back the same
//      session refreshes, the new values are stored and the banner clears.
//
// A device-level airplane-mode run (the radio really off) cannot be executed
// in this environment: there is no Android/iOS device or emulator here. The
// manual procedure for that run is documented in
// docs/step9_phase3_report.md; this file is the deterministic, offline-safe
// equivalent that §10.4 asks for.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:student_portal/data/cache/account_store.dart';
import 'package:student_portal/data/cache/cache_repository.dart';
import 'package:student_portal/data/classic/classic_api.dart';
import 'package:student_portal/data/sync/resource_spec.dart';
import 'package:student_portal/data/sync/sync_state.dart';
import 'package:student_portal/models.dart';
import 'package:student_portal/state/app_state.dart';
import 'package:student_portal/widgets/cache_status_banner.dart';

import '../classic_fixtures.dart';
import '../localized_app.dart';
import 'fake_cache_store.dart';

const _username = 'student';
const _studentId = 700001;
const _sectionId = 'section-1';

const _profile = UserProfile(
  username: _username,
  name: 'Cached',
  surname: 'Student',
  email: 'cached@example.invalid',
);

const _enrollment = Enrollment(
  enrollmentNumber: 1001,
  studentId: _studentId,
  course: 'Sample course',
  year: 2026,
  term: 1,
);

const _schedule = <ScheduleDay>[
  ScheduleDay(
    weekday: 2,
    weekdayLabel: 'Monday',
    classes: <ClassSession>[
      ClassSession(
        courseName: 'Synthetic Course',
        active: true,
        location: 'Sala 1',
        start: '08:00',
        end: '09:50',
        order: 1,
      ),
    ],
  ),
];

const _section = CourseSection(
  courseSectionId: _sectionId,
  name: 'Synthetic Course',
  location: 'Sala 1',
  scheduleText: '2M12',
);

const _grade = GradeComponent(
  description: 'Synthetic Course',
  officialAverage: 7,
  finalResult: null,
  year: 2026,
  term: 1,
  units: <GradeUnit>[],
);

const _attendance = SubjectAttendance(
  courseSection: _section,
  absences: AbsenceList(
    list: <AbsenceDay>[],
    totalAbsences: 0,
    maxAbsences: 12,
  ),
);

/// The offline line of the global banner (Portuguese).
const _ptOffline = 'Offline — mostrando dados em cache';

/// Runs the body with the desktop target platform.
///
/// The Android widget bridge has nothing to do with the offline cache and
/// would spawn a real process in the test host; the desktop platform skips
/// it. The override is reset through [addTearDown] because the test framework
/// verifies that no foundation debug variable is left changed when the test
/// ends.
void _useDesktopPlatform() {
  debugDefaultTargetPlatformOverride = TargetPlatform.linux;
  addTearDown(() => debugDefaultTargetPlatformOverride = null);
}

/// A Meu IFSC client whose requests are released by [gate].
///
/// While the gate is closed a request never completes, which lets the test
/// observe the window between the cache hydration and the end of the network
/// attempt — the window §10.4 A has to look at. Once the gate is open the
/// client answers with live data while [online] is true and fails as an
/// unreachable network otherwise.
class _Network {
  _Network() : gate = Completer<void>();

  final Completer<void> gate;

  /// Whether the "network" answers with live data.
  bool online = false;

  /// How many requests were made.
  int requests = 0;

  /// The paths that were requested.
  final List<String> paths = <String>[];

  late final http.Client client = MockClient((request) async {
    requests++;
    paths.add(request.url.path);
    await gate.future;
    if (!online) throw const SocketException('Network is unreachable');
    return http.Response(
      _bodyFor(request.url.path),
      200,
      headers: const {'content-type': 'application/json'},
    );
  });

  static String _bodyFor(String path) {
    if (path == '/user') {
      return jsonEncode(<String, Object>{
        'usuario': _username,
        'nome': 'Online',
        'sobrenome': 'Student',
        'email': 'online@example.invalid',
      });
    }
    if (path == '/v1/matriculas') {
      return jsonEncode(<Object>[
        <String, Object>{
          'matricula': 2002,
          'idDiscente': _studentId,
          'curso': 'Fresh course',
          'ano': 2026,
          'periodo': 2,
        },
      ]);
    }
    if (path.startsWith('/v1/horarios/')) return '[]';
    return '{}';
  }
}

/// The seeded cache and the account it belongs to.
class _Seeded {
  _Seeded(this.store, this.accountStore, this.accountKey);

  final FakeCacheStore store;
  final AccountStore accountStore;
  final String accountKey;
}

/// A snapshot of every stored envelope: digest, scope and validation time.
Map<String, String> _snapshot(FakeCacheStore store) => <String, String>{
  for (final entry in store.entries.entries)
    entry.key.toString():
        '${entry.value.digest}|${entry.value.scope}|'
        '${entry.value.validatedAt.toIso8601String()}',
};

/// Every write or delete the store has seen.
List<String> _writesOrDeletes(FakeCacheStore store) => store.log
    .where((entry) => entry.startsWith('write ') || entry.startsWith('delete '))
    .toList();

Future<_Seeded> _seededAccount() async {
  SharedPreferences.setMockInitialValues({});
  final accountStore = AccountStore(random: Random(7));
  final accountKey = await accountStore.accountKeyFor(_username);
  await accountStore.bind(
    username: _username,
    accessToken: 'access',
    refreshToken: 'refresh',
    expiresAt: DateTime.now().add(const Duration(hours: 1)),
    studentId: _studentId,
  );
  return _Seeded(FakeCacheStore(), accountStore, accountKey);
}

/// Writes one seeded record, [age] old.
Future<void> _seed<T>(
  _Seeded seeded,
  ResourceSpec<T> spec,
  T value, {
  String? scope,
  Duration age = Duration.zero,
}) async {
  final repository = CacheRepository(
    store: seeded.store,
    accountKey: () => seeded.accountKey,
    clock: () => DateTime.now().subtract(age),
  );
  final written = await repository.write(
    resource: spec.id,
    codec: spec.codec,
    value: value,
    scope: scope,
  );
  expect(written, isNotNull, reason: 'the ${spec.id} seed must be stored');
}

/// Seeds every Tier 1 resource the acceptance test uses.
///
/// [coursesAge] decides whether the courses record is still fresh: a stale
/// record makes the app try to refresh it, which is what the offline phase
/// needs.
Future<void> _seedAll(
  _Seeded seeded, {
  Duration coursesAge = Duration.zero,
}) async {
  await _seed(seeded, ResourceCatalog.profile, _profile);
  await _seed(seeded, ResourceCatalog.enrollments, <Enrollment>[_enrollment]);
  await _seed(seeded, ResourceCatalog.schedule, _schedule);
  await _seed(seeded, ResourceCatalog.courses, <CourseSection>[
    _section,
  ], age: coursesAge);
  await _seed(seeded, ResourceCatalog.grades, _grade, scope: _sectionId);
  await _seed(
    seeded,
    ResourceCatalog.attendance,
    _attendance,
    scope: _sectionId,
  );
}

/// Makes [source] serve the repository fixtures, as a healthy SIGAA does.
///
/// While the source has no fixture for a path it fails the request, which is
/// how the offline phase is simulated.
void _serveHealthyClassicData(FakeClassicSource source) {
  source
    ..onGet(ClassicApi.portalPath, fixture('portal.html'))
    ..onGet(ClassicApi.coursesPath, fixture('turmas.html'))
    ..onPost(
      '/sigaa/portais/discente/turmas.jsf',
      fixture('course_base.html').replaceFirst(
        '/sigaa/ensino/turma/consultar_turma.jsf',
        '/sigaa/ava/index.jsf',
      ),
    )
    ..onPost('/sigaa/ava/index.jsf', fixture('grades.html'));
}

/// Pumps until [condition] holds, so the test never depends on a fixed
/// number of frames.
Future<void> _pumpUntil(WidgetTester tester, bool Function() condition) async {
  for (var i = 0; i < 100 && !condition(); i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
  // One more frame: the widgets marked dirty while the condition was met
  // still have to rebuild.
  await tester.pump();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('airplane mode (plan §12, outline §10.4)', () {
    testWidgets(
      'A. the cached data is published before any network attempt completes',
      (tester) async {
        _useDesktopPlatform();

        final seeded = await _seededAccount();
        await _seedAll(seeded);
        final network = _Network();
        final state = AppState(
          client: network.client,
          accountStore: seeded.accountStore,
          cacheStore: seeded.store,
          classicSourceOverride: FakeClassicSource(),
        )..classicLinked = true;
        addTearDown(state.dispose);

        // The network never answers during this phase.
        final restore = state.restore();
        await _pumpUntil(tester, () => state.userProfile != null);

        // The cached profile, enrollments and schedule are already published.
        expect(state.userProfile?.fullName, 'Cached Student');
        expect(state.enrollments.single.enrollmentNumber, 1001);
        expect(
          state.schedule.single.classes.single.courseName,
          'Synthetic Course',
        );

        // The scoped caches hydrate too.
        await state.ensureGradesLoaded();
        await state.classicContent.ensureAttendance();
        await state.classicContent.ensureCourses();
        expect(state.grades.single.description, 'Synthetic Course');
        expect(
          state.classicContent.attendance?.single.courseSection.courseSectionId,
          _sectionId,
        );
        expect(
          state.classicContent.courses?.single.courseSectionId,
          _sectionId,
        );

        // Nothing has failed yet, so the global banner has nothing to say.
        expect(
          CacheStatusBanner.conditionFor(state.syncCoordinator),
          isNull,
          reason: 'the banner must stay silent before the network answers',
        );
        expect(state.syncStateFor('profile').lastOutcome, SyncOutcome.none);
        expect(network.requests, greaterThan(0));

        // Now let the network answer: it fails, and only then the banner may
        // report the offline condition.
        network.gate.complete();
        await restore;
        await tester.pump();

        expect(state.syncStateFor('profile').lastOutcome, SyncOutcome.offline);
        expect(
          CacheStatusBanner.conditionFor(state.syncCoordinator),
          CacheStatusCondition.offline,
        );
      },
    );

    testWidgets(
      'B. a failed revalidation keeps the cache and reports one offline banner',
      (tester) async {
        _useDesktopPlatform();

        final seeded = await _seededAccount();
        // The courses record is stale: the app will try to refresh it.
        await _seedAll(seeded, coursesAge: const Duration(hours: 7));
        final network = _Network()..gate.complete();
        final state = AppState(
          client: network.client,
          accountStore: seeded.accountStore,
          cacheStore: seeded.store,
          classicSourceOverride: FakeClassicSource(),
        )..classicLinked = true;
        addTearDown(state.dispose);

        final before = _snapshot(seeded.store);
        final writesBefore = seeded.store.writeCount;
        seeded.store.log.clear();

        await state.restore();
        await state.classicContent.ensureCourses();

        // The cached values are still the cached ones.
        expect(_snapshot(seeded.store), before);
        expect(state.userProfile?.fullName, 'Cached Student');
        expect(
          state.classicContent.courses?.single.courseSectionId,
          _sectionId,
        );

        // The failed refresh never wrote or deleted anything.
        expect(seeded.store.writeCount, writesBefore);
        expect(_writesOrDeletes(seeded.store), isEmpty);

        // The scope is degraded, but it still has a usable value.
        final profileState = state.syncStateFor('profile');
        expect(profileState.hasUsableValue, isTrue);
        expect(profileState.lastOutcome, SyncOutcome.offline);

        // The global banner reports the offline condition...
        expect(
          CacheStatusBanner.conditionFor(state.syncCoordinator),
          CacheStatusCondition.offline,
        );
        await pumpLocalized(
          tester,
          CacheStatusBanner(coordinator: state.syncCoordinator),
          settle: false,
        );
        await tester.pump();

        // ...exactly once, and nothing competes with it.
        expect(find.text(_ptOffline), findsOneWidget);
        expect(find.byType(MaterialBanner), findsNothing);
      },
    );

    testWidgets(
      'C. the app recovers without a restart when the network comes back',
      (tester) async {
        _useDesktopPlatform();

        final seeded = await _seededAccount();
        await _seedAll(seeded, coursesAge: const Duration(hours: 7));
        final network = _Network()..gate.complete();
        final source = FakeClassicSource();
        final state = AppState(
          client: network.client,
          accountStore: seeded.accountStore,
          cacheStore: seeded.store,
          classicSourceOverride: source,
        )..classicLinked = true;
        addTearDown(state.dispose);

        // The offline phase first.
        await state.restore();
        await state.classicContent.ensureCourses();
        expect(
          CacheStatusBanner.conditionFor(state.syncCoordinator),
          CacheStatusCondition.offline,
        );

        // The network comes back, with live data.
        network.online = true;
        _serveHealthyClassicData(source);

        final writesBefore = seeded.store.writeCount;

        await state.refresh();
        await state.classicContent.refreshCourses();

        // The new values replaced the cached ones.
        expect(state.userProfile?.fullName, 'Online Student');
        expect(state.enrollments.single.enrollmentNumber, 2002);
        expect(
          state.classicContent.courses?.single.courseSectionId,
          'fixture-section-a',
        );

        // The cache grew: the recovered values were stored.
        expect(seeded.store.writeCount, greaterThan(writesBefore));

        // The scopes are fresh again and the banner is silent.
        expect(state.syncStateFor('profile').freshness, Freshness.fresh);
        expect(state.syncStateFor('profile').lastOutcome, SyncOutcome.success);
        expect(state.syncStateFor('courses').freshness, Freshness.fresh);
        expect(
          CacheStatusBanner.conditionFor(state.syncCoordinator),
          isNull,
          reason: 'the banner must clear once the data recovered',
        );
        await pumpLocalized(
          tester,
          CacheStatusBanner(coordinator: state.syncCoordinator),
          settle: false,
        );
        await tester.pump();

        expect(find.text(_ptOffline), findsNothing);
      },
    );

    testWidgets(
      'the whole flight: cache first, offline, and back — in one session',
      (tester) async {
        _useDesktopPlatform();

        final seeded = await _seededAccount();
        await _seedAll(seeded, coursesAge: const Duration(hours: 7));
        final network = _Network()..gate.complete();
        final source = FakeClassicSource();
        final state = AppState(
          client: network.client,
          accountStore: seeded.accountStore,
          cacheStore: seeded.store,
          classicSourceOverride: source,
        )..classicLinked = true;
        addTearDown(state.dispose);

        final before = _snapshot(seeded.store);

        // Offline: the data is served from the cache and nothing is lost.
        await state.restore();
        await state.classicContent.ensureCourses();
        expect(_snapshot(seeded.store), before);
        expect(state.userProfile?.fullName, 'Cached Student');
        expect(
          state.classicContent.courses?.single.courseSectionId,
          _sectionId,
        );
        expect(
          CacheStatusBanner.conditionFor(state.syncCoordinator),
          CacheStatusCondition.offline,
        );

        // Back online: the same session recovers, without a restart.
        network.online = true;
        _serveHealthyClassicData(source);

        await state.refresh();
        await state.classicContent.refreshCourses();

        expect(state.userProfile?.fullName, 'Online Student');
        expect(_snapshot(seeded.store), isNot(before));
        expect(CacheStatusBanner.conditionFor(state.syncCoordinator), isNull);
      },
    );
  });
}

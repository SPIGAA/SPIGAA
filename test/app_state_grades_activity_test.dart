// Step 9 — the composite grades activity bracket (plan §6.4 and §9).
//
// The grades batch is one composite operation over many scoped fetches, so
// its progress is reported on the unscoped `grades` key. The bracket must:
//   - begin before the operation starts;
//   - end on every terminal path (success, failure, cancellation, refusal);
//   - never clear the activity of a newer operation;
//   - never report idle while another operation is still running;
//   - leave the per-scope grades state untouched.

import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:student_portal/core/models/grades.dart';
import 'package:student_portal/data/auth_service.dart';
import 'package:student_portal/data/cache/cache_store.dart';
import 'package:student_portal/data/classic/classic.dart';
import 'package:student_portal/data/session.dart';
import 'package:student_portal/data/sync/resource_spec.dart';
import 'package:student_portal/data/sync/sync_state.dart';
import 'package:student_portal/state/app_state.dart';
import 'package:student_portal/state/classic_credentials.dart';

import 'cache/fake_cache_store.dart';
import 'classic_fixtures.dart';

const _syntheticStudentId = 700001;

const _scopeId = 'fixture-section-a';

const GradeComponent _cachedGrade = GradeComponent(
  description: 'Synthetic Course',
  officialAverage: 7,
  finalResult: null,
  year: 2026,
  term: 1,
  units: <GradeUnit>[],
);

class _StubAuth extends AuthService {
  @override
  Future<Session> login(String username, String password) async => Session(
    accessToken: 'test-access',
    refreshToken: 'test-refresh',
    expiresAt: DateTime.now().add(const Duration(hours: 1)),
  );
}

class _StubCredentials extends ClassicCredentialsStore {
  @override
  Future<void> save(String username, String password) async {}

  /// The logout tests must never reach the real secure storage: the
  /// production [clear] would delete keys in the device keychain.
  @override
  Future<void> clear() async {}
}

/// The fixture source, plus per-call gates on the portal GET so a test can
/// hold an operation mid-flight and observe concurrency/lifecycle behavior.
class _GatedClassicSource extends FakeClassicSource {
  final _portalGates = <int, Completer<void>>{};
  final _portalEntered = <int, Completer<void>>{};
  int _pendingHolds = 0;
  int portalGetCount = 0;

  /// Holds the next portal GET.
  void holdNextPortalRequest() {
    final index = portalGetCount + _pendingHolds;
    _pendingHolds++;
    _portalGates[index] = Completer<void>();
    _portalEntered[index] = Completer<void>();
  }

  Future<void> entered(int index) => _portalEntered[index]!.future;

  void release(int index) => _portalGates[index]!.complete();

  @override
  Future<String> get(String path) async {
    if (path == ClassicApi.portalPath) {
      final index = portalGetCount++;
      final gate = _portalGates[index];
      if (gate != null) {
        _pendingHolds--;
        _portalEntered[index]!.complete();
        await gate.future;
      }
    }
    return super.get(path);
  }
}

_GatedClassicSource _fixtureSource() => _GatedClassicSource()
  ..onGet(ClassicApi.portalPath, fixture('grades_portal.html'))
  ..onGet(ClassicApi.coursesPath, fixture('turmas.html'))
  ..onPost(
    '/sigaa/portais/discente/turmas.jsf',
    fixture('course_base.html').replaceFirst(
      '/sigaa/ensino/turma/consultar_turma.jsf',
      '/sigaa/ava/index.jsf',
    ),
  )
  ..onPost('/sigaa/ava/index.jsf', fixture('grades.html'));

/// A source without a portal fixture: every portal read fails.
_GatedClassicSource _failingSource() => _GatedClassicSource()
  ..onGet(ClassicApi.coursesPath, fixture('turmas.html'))
  ..onPost(
    '/sigaa/portais/discente/turmas.jsf',
    fixture('course_base.html').replaceFirst(
      '/sigaa/ensino/turma/consultar_turma.jsf',
      '/sigaa/ava/index.jsf',
    ),
  )
  ..onPost('/sigaa/ava/index.jsf', fixture('grades.html'));

http.Client _mockClient() => MockClient((request) async {
  switch (request.url.path) {
    case '/user':
      return http.Response(
        jsonEncode({
          'usuario': 'student',
          'nome': 'Test',
          'sobrenome': 'Student',
          'email': 'student@example.invalid',
        }),
        200,
      );
    case '/v1/matriculas':
      return http.Response(
        jsonEncode([
          {
            'matricula': 1001,
            'idDiscente': _syntheticStudentId,
            'curso': 'Sample course',
            'ano': 2026,
            'periodo': 2,
          },
        ]),
        200,
      );
    case '/v1/horarios/$_syntheticStudentId':
      return http.Response('[]', 200);
    default:
      return http.Response('Unexpected Meu IFSC request', 500);
  }
});

Future<AppState> _loggedInState(
  ClassicHtmlSource source, {
  CacheStore? cacheStore,
}) async {
  SharedPreferences.setMockInitialValues({});
  final state = AppState(
    auth: _StubAuth(),
    client: _mockClient(),
    classicCredentials: _StubCredentials(),
    classicSourceOverride: source,
    cacheStore: cacheStore ?? FakeCacheStore(),
  )..classicLinked = true;
  addTearDown(state.dispose);
  await state.login('student', 'password');
  return state;
}

/// Pumps the event queue until [condition] holds (or the budget runs out).
Future<void> _pumpUntil(bool Function() condition) async {
  for (var i = 0; i < 100 && !condition(); i++) {
    await pumpEventQueue();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('the grades activity is syncing while the batch runs', () async {
    final source = _fixtureSource();
    final state = await _loggedInState(source);
    source.holdNextPortalRequest();

    final pending = state.ensureGradesLoaded();
    await source.entered(0);

    expect(
      state.syncCoordinator.stateFor('grades').activity,
      SyncActivity.syncing,
    );

    source.release(0);
    await pending;

    expect(
      state.syncCoordinator.stateFor('grades').activity,
      SyncActivity.idle,
    );
  });

  test('a failed grades load ends the activity', () async {
    final source = _failingSource();
    final state = await _loggedInState(source);

    await state.ensureGradesLoaded();

    expect(state.gradesLoading, isFalse);
    expect(
      state.syncCoordinator.stateFor('grades').activity,
      SyncActivity.idle,
    );
  });

  test('logout during an in-flight load ends the activity', () async {
    final source = _fixtureSource();
    final state = await _loggedInState(source);
    source.holdNextPortalRequest();

    final pending = state.ensureGradesLoaded();
    await source.entered(0);
    expect(
      state.syncCoordinator.stateFor('grades').activity,
      SyncActivity.syncing,
    );

    await state.logout();
    source.release(0);
    await pending;
    await Future<void>.delayed(Duration.zero);

    expect(
      state.syncCoordinator.stateFor('grades').activity,
      SyncActivity.idle,
    );
  });

  test('logout clears the global conditions of the aggregate', () async {
    final source = _fixtureSource();
    final state = await _loggedInState(source, cacheStore: FakeCacheStore());

    // A scope that failed while holding a usable value: the global condition
    // is active.
    state.syncCoordinator.setStateForTest(
      'grades',
      scope: _scopeId,
      state: const SyncState(
        freshness: Freshness.stale,
        lastOutcome: SyncOutcome.offline,
      ),
    );
    expect(
      state.syncCoordinator.resourceState('grades').hasOfflineScopeWithCache,
      isTrue,
    );

    await state.logout();

    // The account is gone: nothing may keep describing the old session.
    final aggregate = state.syncCoordinator.resourceState('grades');
    expect(aggregate.hasOfflineScopeWithCache, isFalse);
    expect(aggregate.hasUnverifiedScopeWithCache, isFalse);
    expect(aggregate.hasRepeatedIncompleteWithCache, isFalse);
    expect(aggregate.freshness, Freshness.unknown);
    expect(aggregate.lastSuccessAt, isNull);
  });

  test(
    'a superseded operation does not clear the activity of its successor',
    () async {
      final source = _fixtureSource();
      final state = await _loggedInState(source);
      source.holdNextPortalRequest();

      final stale = state.ensureGradesLoaded();
      await source.entered(0);

      // The refresh is queued behind the in-flight operation, but it already
      // owns an activity: the obsolete operation must not release it.
      source.holdNextPortalRequest();
      final refresh = state.refreshGrades();
      await pumpEventQueue();
      expect(source.portalGetCount, 1);

      source.release(0);
      await stale;
      await source.entered(1);

      expect(
        state.syncCoordinator.stateFor('grades').activity,
        SyncActivity.syncing,
        reason: 'the successor still owns the activity',
      );

      source.release(1);
      await refresh;

      expect(
        state.syncCoordinator.stateFor('grades').activity,
        SyncActivity.idle,
      );
    },
  );

  test('a successful load publishes the per-scope grades state', () async {
    final source = _fixtureSource();
    // The account binding needs a cache store: without one the coordinator
    // cannot scope a cache write, so no per-scope state would be published.
    final state = await _loggedInState(source, cacheStore: FakeCacheStore());

    await state.ensureGradesLoaded();

    expect(state.gradeSubjects, hasLength(1));
    final scoped = state.syncCoordinator.stateFor(
      'grades',
      scope: state.gradeSubjects.single.courseSectionId,
    );
    expect(scoped.freshness, Freshness.fresh);
    expect(scoped.hasUsableValue, isTrue);
    expect(scoped.lastSuccessAt, isNotNull);

    // The aggregate folds the scoped state.
    final aggregate = state.syncCoordinator.resourceState('grades');
    expect(aggregate.freshness, Freshness.fresh);
    expect(aggregate.lastSuccessAt, scoped.lastSuccessAt);
  });

  test('the cached grades are hydrated into the scoped state', () async {
    final source = _fixtureSource();
    final store = FakeCacheStore();
    final state = await _loggedInState(source, cacheStore: store);

    // Seed the cache with one scope through the coordinator.
    await state.syncCoordinator.record(
      spec: ResourceCatalog.grades,
      value: _cachedGrade,
      scope: _scopeId,
    );

    // Drop the state: only the cache keeps the value.
    state.syncCoordinator.reset();
    expect(
      state.syncCoordinator.stateFor('grades', scope: _scopeId).freshness,
      Freshness.unknown,
    );

    // The next ensure hydrates from the cache: the scoped state is published
    // even though nothing was fetched.
    await state.markClassicLinked(photoUrl: null);
    await _pumpUntil(
      () =>
          state.syncCoordinator.stateFor('grades', scope: _scopeId).freshness !=
          Freshness.unknown,
    );

    final scoped = state.syncCoordinator.stateFor('grades', scope: _scopeId);
    expect(scoped.freshness, Freshness.fresh);
    expect(scoped.lastSuccessAt, isNotNull);
    expect(state.grades, hasLength(1));
    expect(state.gradeSubjects.single.courseSectionId, _scopeId);
    expect(
      state.syncCoordinator.resourceState('grades').freshness,
      Freshness.fresh,
    );
  });
}

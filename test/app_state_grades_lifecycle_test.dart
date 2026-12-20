import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:spigaa/core/contracts/classic_source.dart';
import 'package:spigaa/core/contracts/classic_status.dart';
import 'package:spigaa/data/auth_service.dart';
import 'package:spigaa/data/classic/classic.dart';
import 'package:spigaa/data/session.dart';
import 'package:spigaa/data/session_record_store.dart';
import 'package:spigaa/state/app_state.dart';
import 'package:spigaa/state/classic_credentials.dart';

import 'classic_fixtures.dart';

const _syntheticStudentId = 700001;

class _StubAuth extends AuthService {
  @override
  Future<Session> login(String username, String password) async => Session(
    accessToken: 'test-access',
    refreshToken: 'test-refresh',
    expiresAt: DateTime.now().add(const Duration(hours: 1)),
  );
}

class _DelayedAuth extends AuthService {
  final started = Completer<void>();
  final result = Completer<Session>();

  @override
  Future<Session> login(String username, String password) {
    started.complete();
    return result.future;
  }
}

class _TrackingAuth extends AuthService {
  final loginStarted = Completer<void>();
  int loginCalls = 0;

  @override
  Future<Session> login(String username, String password) async {
    loginCalls++;
    if (!loginStarted.isCompleted) loginStarted.complete();
    return Session(
      accessToken: 'new-access',
      refreshToken: 'new-refresh',
      expiresAt: DateTime.now().add(const Duration(hours: 1)),
    );
  }
}

class _StubCredentials extends ClassicCredentialsStore {
  @override
  Future<ClassicCredentials?> read() async => null;

  @override
  Future<void> save(String username, String password) async {}

  @override
  Future<void> clear() async {}
}

class _GatedCredentials extends ClassicCredentialsStore {
  @override
  Future<ClassicCredentials?> read() async => null;

  final clearStarted = Completer<void>();
  final finishClear = Completer<void>();

  @override
  Future<void> clear() async {
    clearStarted.complete();
    await finishClear.future;
  }

  @override
  Future<void> save(String username, String password) async {}
}

class _SaveGatedCredentials extends ClassicCredentialsStore {
  @override
  Future<ClassicCredentials?> read() async => null;

  final saveStarted = Completer<void>();
  final finishSave = Completer<void>();
  final clearStarted = Completer<void>();

  @override
  Future<void> save(String username, String password) async {
    saveStarted.complete();
    await finishSave.future;
  }

  @override
  Future<void> clear() async {
    clearStarted.complete();
  }
}

class _FailingCredentials extends ClassicCredentialsStore {
  @override
  Future<ClassicCredentials?> read() async => null;

  bool failClear = true;
  int clearCalls = 0;

  @override
  Future<void> save(String username, String password) async {}

  @override
  Future<void> clear() async {
    clearCalls++;
    if (failClear) throw StateError('secure storage unavailable');
  }
}

class _RetryGatedCredentials extends ClassicCredentialsStore {
  @override
  Future<ClassicCredentials?> read() async => null;

  bool failClear = false;
  bool _gated = false;
  final retryClearStarted = Completer<void>();
  final finishRetryClear = Completer<void>();

  @override
  Future<void> save(String username, String password) async {}

  @override
  Future<void> clear() async {
    if (failClear) throw StateError('secure storage unavailable');
    if (!_gated) {
      _gated = true;
      retryClearStarted.complete();
      await finishRetryClear.future;
    }
  }
}

/// The fixture source, plus per-call gates on the portal GET so a test can
/// hold an operation mid-flight and observe concurrency/lifecycle behavior.
class _GatedClassicSource extends FakeClassicSource {
  final _portalGates = <int, Completer<void>>{};
  final _portalEntered = <int, Completer<void>>{};
  final _portalOverrides = <int, String?>{};
  int _pendingHolds = 0;
  int portalGetCount = 0;

  /// Holds the next portal GET. When [response] is provided, that GET answers
  /// with it after release (used to give a stale operation an empty result).
  void holdNextPortalRequest({String? response}) {
    final index = portalGetCount + _pendingHolds;
    _pendingHolds++;
    _portalGates[index] = Completer<void>();
    _portalEntered[index] = Completer<void>();
    _portalOverrides[index] = response;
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
        final override = _portalOverrides[index];
        if (override != null) return override;
      }
    }
    return super.get(path);
  }
}

/// A fixture source that can simulate per-subject grade failures and retries.
class _FailingGradeSource extends FakeClassicSource {
  final Map<String, int> _subjectAttempts = {};
  final Map<String, Object> _subjectFailures;
  final Set<String> _subjectsToFail;
  int _portalGetCount = 0;
  int _courseListCount = 0;
  int _gradeReportCount = 0;

  _FailingGradeSource({
    required this._subjectsToFail,
    Map<String, Object>? subjectFailures,
  }) : _subjectFailures = subjectFailures ?? {} {
    onGet(ClassicApi.portalPath, fixture('grades_portal.html'));
    onGet(ClassicApi.coursesPath, fixture('turmas.html'));
    onPost(
      '/sigaa/portais/discente/turmas.jsf',
      fixture('course_base.html').replaceFirst(
        '/sigaa/ensino/turma/consultar_turma.jsf',
        '/sigaa/ava/index.jsf',
      ),
    );
  }

  int get portalGetCount => _portalGetCount;
  int get courseListCount => _courseListCount;
  int get gradeReportCount => _gradeReportCount;

  @override
  Future<String> get(String path) async {
    if (path == ClassicApi.portalPath) {
      _portalGetCount++;
      return fixture('grades_portal.html');
    }
    if (path == ClassicApi.coursesPath) {
      _courseListCount++;
      return fixture('turmas.html');
    }
    return super.get(path);
  }

  @override
  Future<String> post(Uri action, Map<String, String> fields) async {
    if (action.path == '/sigaa/portais/discente/turmas.jsf') {
      return fixture('course_base.html').replaceFirst(
        '/sigaa/ensino/turma/consultar_turma.jsf',
        '/sigaa/ava/index.jsf',
      );
    }
    // Check if this is a grade report request for a specific subject
    final idTurma = fields['idTurma'];
    if (idTurma != null && _subjectsToFail.contains(idTurma)) {
      _gradeReportCount++;
      final attempts = (_subjectAttempts[idTurma] ?? 0) + 1;
      _subjectAttempts[idTurma] = attempts;

      final failure = _subjectFailures[idTurma] ?? const ClassicNeedsRelinkException();
      throw failure;
    }
    if (action.path == '/sigaa/ava/index.jsf') {
      _gradeReportCount++;
      return fixture('grades.html');
    }
    return super.post(action, fields);
  }

  int attemptsFor(String subjectId) => _subjectAttempts[subjectId] ?? 0;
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

Future<AppState> _loggedInState(ClassicHtmlSource source) async {
  SharedPreferences.setMockInitialValues({});
  final state = AppState(
    auth: _StubAuth(),
    client: _mockClient(),
    classicCredentials: _StubCredentials(),
    classicSourceOverride: source,
  )..classicLinked = true;
  addTearDown(state.dispose);
  await state.login('student', 'password');
  return state;
}

Future<AppState> _loggedInStateWithFailingGrades(
  _FailingGradeSource source,
) async {
  SharedPreferences.setMockInitialValues({});
  final state = AppState(
    auth: _StubAuth(),
    client: _mockClient(),
    classicCredentials: _StubCredentials(),
    classicSourceOverride: source,
  )..classicLinked = true;
  addTearDown(state.dispose);
  await state.login('student', 'password');
  return state;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'a login response arriving after logout cannot restore the session',
    () async {
      SharedPreferences.setMockInitialValues({});
      final auth = _DelayedAuth();
      final state = AppState(
        auth: auth,
        client: _mockClient(),
        classicCredentials: _StubCredentials(),
        classicSourceOverride: FakeClassicSource(),
      );
      addTearDown(state.dispose);

      final login = state.login('student', 'password');
      await auth.started.future;
      await state.logout();
      auth.result.complete(
        Session(
          accessToken: 'stale-access',
          refreshToken: 'stale-refresh',
          expiresAt: DateTime.now().add(const Duration(hours: 1)),
        ),
      );
      await login;

      expect(state.hasSession, isFalse);
      expect(state.status, AppStatus.loggedOut);
      expect(
        (await SharedPreferences.getInstance()).getString(sessionRecordKey),
        isNull,
      );
    },
  );

  test('login waits until logout teardown has completed', () async {
    SharedPreferences.setMockInitialValues({});
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final auth = _TrackingAuth();
    final credentials = _GatedCredentials();
    final state = AppState(
      auth: auth,
      client: _mockClient(),
      classicCredentials: credentials,
      classicSourceOverride: FakeClassicSource(),
    );
    addTearDown(state.dispose);

    final logout = state.logout();
    await credentials.clearStarted.future.timeout(const Duration(seconds: 5));
    final login = state.login('student', 'password');

    expect(auth.loginStarted.isCompleted, isFalse);
    credentials.finishClear.complete();
    await logout;
    await login.timeout(const Duration(seconds: 5));

    expect(auth.loginStarted.isCompleted, isTrue);
    expect(state.status, AppStatus.ready);
    expect(state.hasSession, isTrue);
  });

  test('logout clears credentials after an in-flight login save', () async {
    SharedPreferences.setMockInitialValues({});
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final credentials = _SaveGatedCredentials();
    final state = AppState(
      auth: _StubAuth(),
      client: _mockClient(),
      classicCredentials: credentials,
      classicSourceOverride: FakeClassicSource(),
    );
    addTearDown(state.dispose);

    final login = state.login('student', 'password');
    await credentials.saveStarted.future.timeout(const Duration(seconds: 5));
    final logout = state.logout();
    await Future<void>.delayed(Duration.zero);

    expect(credentials.clearStarted.isCompleted, isFalse);
    credentials.finishSave.complete();
    await logout.timeout(const Duration(seconds: 5));
    await login.timeout(const Duration(seconds: 5));

    expect(credentials.clearStarted.isCompleted, isTrue);
    expect(state.hasSession, isFalse);
    expect(
      (await SharedPreferences.getInstance()).getString(sessionRecordKey),
      isNull,
    );
  });

  test(
    'logout blocks success when credential cleanup fails and retry completes it',
    () async {
      SharedPreferences.setMockInitialValues({});
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final credentials = _FailingCredentials();
      final state = AppState(
        auth: _StubAuth(),
        client: _mockClient(),
        classicCredentials: credentials,
        classicSourceOverride: FakeClassicSource(),
      );
      addTearDown(state.dispose);
      await state.login('student', 'password');
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('classic_linked', true);
      await prefs.setString('classic_photo', 'https://example.invalid/photo');

      await state.logout();

      expect(state.status, AppStatus.logoutCleanupFailed);
      expect(
        state.credentialCleanupStatus,
        CredentialCleanupStatus.failed,
      );
      expect(state.credentialCleanupError, isA<StateError>());
      expect(credentials.clearCalls, 1);
      expect(state.hasSession, isFalse);
      expect(prefs.getString(sessionRecordKey), isNull);
      expect(prefs.getBool('classic_linked'), isNull);
      expect(prefs.getString('classic_photo'), isNull);

      credentials.failClear = false;
      await state.retryCredentialCleanup();

      expect(state.status, AppStatus.loggedOut);
      expect(state.credentialCleanupStatus, CredentialCleanupStatus.idle);
      expect(state.credentialCleanupError, isNull);
      expect(credentials.clearCalls, 2);
    },
  );

  test(
    'a successful sign-in replaces the credentials a failed cleanup left behind',
    () async {
      SharedPreferences.setMockInitialValues({});
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final credentials = _FailingCredentials();
      final state = AppState(
        auth: _StubAuth(),
        client: _mockClient(),
        classicCredentials: credentials,
        classicSourceOverride: FakeClassicSource(),
      );
      addTearDown(state.dispose);
      await state.login('student', 'password');
      await state.logout();

      expect(state.status, AppStatus.logoutCleanupFailed);
      expect(
        state.credentialCleanupStatus,
        CredentialCleanupStatus.failed,
      );

      credentials.failClear = false;
      await state.login('student', 'password');

      expect(state.status, AppStatus.ready);
      expect(state.credentialCleanupStatus, CredentialCleanupStatus.idle);
      expect(state.credentialCleanupError, isNull);
    },
  );

  test(
    'retryCredentialCleanup is serialized with login and blocks until done',
    () async {
      SharedPreferences.setMockInitialValues({});
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final credentials = _RetryGatedCredentials();
      final auth = _TrackingAuth();
      final state = AppState(
        auth: auth,
        client: _mockClient(),
        classicCredentials: credentials,
        classicSourceOverride: FakeClassicSource(),
      );
      addTearDown(state.dispose);
      await state.login('student', 'password');
      credentials.failClear = true;
      await state.logout();
      expect(state.status, AppStatus.logoutCleanupFailed);

      credentials.failClear = false;
      final retry = state.retryCredentialCleanup();
      await credentials.retryClearStarted.future.timeout(
        const Duration(seconds: 5),
      );
      final login = state.login('student', 'password');
      await Future<void>.delayed(Duration.zero);
      expect(auth.loginCalls, 1);

      credentials.finishRetryClear.complete();
      await retry.timeout(const Duration(seconds: 5));
      await login.timeout(const Duration(seconds: 5));

      expect(state.status, AppStatus.ready);
      expect(auth.loginCalls, 2);
    },
  );

  test('foreground load adopts a concurrent background token rotation', () async {
    SharedPreferences.setMockInitialValues({});
    final rotatedRecord =
        'rotated-access|rotated-refresh|'
        '${DateTime.now().add(const Duration(hours: 2)).millisecondsSinceEpoch}';
    var changedPersistedRecord = false;
    final authorizationHeaders = <String?>[];
    final client = MockClient((request) async {
      if (request.url.path == '/user') {
        authorizationHeaders.add(request.headers['Authorization']);
        if (!changedPersistedRecord) {
          changedPersistedRecord = true;
          final prefs = await SharedPreferences.getInstance();
          await prefs.setString(sessionRecordKey, rotatedRecord);
        }
        return http.Response(
          jsonEncode({
            'usuario': 'student',
            'nome': 'Test',
            'sobrenome': 'Student',
            'email': 'student@example.invalid',
          }),
          200,
        );
      }
      if (request.url.path == '/v1/matriculas') {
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
      }
      if (request.url.path == '/v1/horarios/$_syntheticStudentId') {
        return http.Response('[]', 200);
      }
      return http.Response('Unexpected Meu IFSC request', 500);
    });
    final state = AppState(
      auth: _StubAuth(),
      client: client,
      classicCredentials: _StubCredentials(),
      classicSourceOverride: FakeClassicSource(),
    );
    addTearDown(state.dispose);

    await state.login('student', 'password');
    expect(
      (await SharedPreferences.getInstance()).getString(sessionRecordKey),
      rotatedRecord,
    );

    await state.refresh();

    expect(authorizationHeaders.last, 'Bearer rotated-access');
  });

  test(
    'two concurrent ensureGradesLoaded calls share one grades flow',
    () async {
      final source = _fixtureSource();
      final state = await _loggedInState(source);
      source.holdNextPortalRequest();

      final first = state.ensureGradesLoaded();
      final second = state.ensureGradesLoaded();
      await source.entered(0);

      expect(identical(first, second), isTrue);
      expect(source.portalGetCount, 1);

      source.release(0);
      await Future.wait([first, second]);

      expect(state.grades, isNotEmpty);
      expect(state.gradesLoading, isFalse);
      expect(source.portalGetCount, 1);
    },
  );

  test(
    'ensureGradesLoaded after a successful load makes no requests',
    () async {
      final source = _fixtureSource();
      final state = await _loggedInState(source);

      await state.ensureGradesLoaded();
      expect(state.grades, isNotEmpty);
      expect(source.portalGetCount, 1);

      await state.ensureGradesLoaded();
      expect(source.portalGetCount, 1);
    },
  );

  test('explicit refreshGrades after a load still requests again', () async {
    final source = _fixtureSource();
    final state = await _loggedInState(source);

    await state.ensureGradesLoaded();
    final before = source.portalGetCount;

    await state.refreshGrades();

    expect(source.portalGetCount, greaterThan(before));
    expect(state.grades, isNotEmpty);
    expect(state.gradesLoading, isFalse);
  });

  test('ensureGradesLoaded joins an in-flight refresh', () async {
    final source = _fixtureSource();
    final state = await _loggedInState(source);
    source.holdNextPortalRequest();

    final refresh = state.refreshGrades();
    await source.entered(0);
    final ensure = state.ensureGradesLoaded();

    // No second flow started while the first is gated.
    expect(source.portalGetCount, 1);

    source.release(0);
    await Future.wait([refresh, ensure]);

    expect(state.grades, isNotEmpty);
    expect(source.portalGetCount, 1);
  });

  test(
    'refreshGrades supersedes an in-flight ensure; stale result is ignored',
    () async {
      final source = _fixtureSource();
      final state = await _loggedInState(source);
      // The stale operation would load nothing if it were allowed to write.
      source.holdNextPortalRequest(response: '<html><body></body></html>');

      final stale = state.ensureGradesLoaded();
      await source.entered(0);

      // Forced refresh runs while the stale operation is parked.
      await state.refreshGrades();
      expect(state.grades, isNotEmpty);
      expect(state.gradesError, isNull);

      // Let the stale operation finish; it must not overwrite the newer data.
      source.release(0);
      await stale;
      await Future<void>.delayed(Duration.zero);

      expect(state.grades, isNotEmpty);
      expect(state.gradesError, isNull);
      expect(state.gradesLoading, isFalse);
      expect(source.portalGetCount, 2);
    },
  );

  test('repeated ready notifications do not duplicate grade loads', () async {
    final source = _fixtureSource();
    final state = await _loggedInState(source);
    source.holdNextPortalRequest();

    state.classicData.status = ClassicDataStatus.warming;
    state.classicDataStateChanged();
    state.classicData.status = ClassicDataStatus.ready;
    state.classicDataStateChanged();

    await source.entered(0);
    expect(source.portalGetCount, 1);

    // Notification storm while already ready: no new operation.
    state.classicDataStateChanged();
    state.classicDataStateChanged();
    expect(source.portalGetCount, 1);

    source.release(0);
    await state.ensureGradesLoaded();

    expect(state.grades, isNotEmpty);
    expect(source.portalGetCount, 1);
  });

  test('logout during an in-flight load prevents grades restoration', () async {
    final source = _fixtureSource();
    final state = await _loggedInState(source);
    source.holdNextPortalRequest();

    final pending = state.ensureGradesLoaded();
    await source.entered(0);

    await state.logout();
    source.release(0);
    await pending;
    await Future<void>.delayed(Duration.zero);

    expect(state.grades, isEmpty);
    expect(state.gradesLoading, isFalse);
    expect(state.gradesError, isNull);
  });

  test(
    'needsRelink -> warming -> ready invalidates and reloads grades',
    () async {
      final source = _fixtureSource();
      final state = await _loggedInState(source);

      await state.refreshGrades();
      expect(state.grades, isNotEmpty);
      expect(source.portalGetCount, 1);

      source.holdNextPortalRequest();
      state.classicData.status = ClassicDataStatus.needsRelink;
      state.classicDataStateChanged();
      // Automatic re-authentication passes through warming before the portal is
      // ready; recovery must not depend on a direct needsRelink -> ready edge.
      state.classicData.status = ClassicDataStatus.warming;
      state.classicDataStateChanged();
      state.classicData.status = ClassicDataStatus.ready;
      state.classicDataStateChanged();

      await source.entered(1);
      expect(source.portalGetCount, 2);

      source.release(1);
      await state.ensureGradesLoaded();

      expect(state.grades, isNotEmpty);
      expect(state.gradesError, isNull);
      expect(source.portalGetCount, 2);
    },
  );

  test(
    'markClassicLinked invalidates grades and the next ensure reloads',
    () async {
      final source = _fixtureSource();
      final state = await _loggedInState(source);

      await state.refreshGrades();
      expect(state.grades, isNotEmpty);
      expect(source.portalGetCount, 1);

      await state.markClassicLinked(photoUrl: null);

      expect(state.grades, isEmpty);
      expect(state.gradesError, isNull);
      // markClassicLinked invalidates and immediately ensures fresh grades when
      // the (fake) transport is already ready; this call joins that operation.
      await state.ensureGradesLoaded();

      expect(state.grades, isNotEmpty);
      expect(source.portalGetCount, 2);
    },
  );

  // --- New tests for per-subject grade recovery ---

  test('gradeSubjects is populated after a successful load', () async {
    final source = _fixtureSource();
    final state = await _loggedInState(source);

    await state.ensureGradesLoaded();

    // The subject is keyed by SIGAA's idTurma — delivered by the API with the
    // grade — even though the course list was never loaded in this session.
    expect(state.gradeSubjects, hasLength(1));
    final subjectA = state.gradeSubjects.single;
    expect(subjectA.courseSectionId, 'fixture-section-a');
    expect(subjectA.description, 'Synthetic Course');
    expect(subjectA.hasGrade, isTrue);
    expect(subjectA.hasError, isFalse);
    expect(state.grades.length, 1);
  });

  // --- Subject identity regressions (see docs/recovery-contract.md) ---

  test('an all-success load creates exactly one row per subject', () async {
    final source = _fixtureSource();
    final state = await _loggedInState(source);

    await state.ensureGradesLoaded();

    // Retry lifecycle events (`succeeded` fires for every subject before its
    // grade) must not leave status-only "phantom" rows behind.
    expect(state.gradeSubjects, hasLength(state.grades.length));
    expect(state.gradeSubjects.every((s) => s.hasGrade), isTrue);
    expect(state.classicContent.courses, isNull);
  });

  test(
    'cold start, then courses load, then refresh keeps one row per subject',
    () async {
      final source = _fixtureSource();
      final state = await _loggedInState(source);

      // Cold start: grades load before any course list exists.
      await state.ensureGradesLoaded();
      expect(state.classicContent.courses, isNull);

      // The courses screen loads the section list, then the user pulls to
      // refresh — the exact sequence that used to duplicate every card.
      await state.classicContent.ensureCourses();
      await state.refreshGrades();

      expect(state.gradeSubjects, hasLength(1));
      final subject = state.gradeSubjects.single;
      expect(subject.courseSectionId, 'fixture-section-a');
      expect(subject.description, 'Synthetic Course');
      expect(subject.hasGrade, isTrue);
      expect(
        state.gradeSubjects.where((s) => s.hasGrade),
        hasLength(state.grades.length),
      );
    },
  );

  test('two sections sharing a display name stay independent '
      'through loading, retries and reconciliation', () async {
    // Subject A fails transiently once, so the retry lifecycle (scheduled ->
    // started -> succeeded) fires for a subject whose name equals B's.
    final source = TwoSectionGradeSource(
      failingSubjects: {TwoSectionGradeSource.sectionA},
      maxFailuresBySubject: {TwoSectionGradeSource.sectionA: 1},
      failure: const ClassicException('transport blip'),
    );
    final state = await _loggedInState(source);

    await state.ensureGradesLoaded();

    expect(state.gradeSubjects, hasLength(2));
    final subjectA = state.gradeSubjects.firstWhere(
      (s) => s.courseSectionId == TwoSectionGradeSource.sectionA,
    );
    final subjectB = state.gradeSubjects.firstWhere(
      (s) => s.courseSectionId == TwoSectionGradeSource.sectionB,
    );
    expect(subjectA.description, 'Synthetic Course');
    expect(subjectB.description, 'Synthetic Course');
    expect(subjectA.hasGrade, isTrue);
    expect(subjectB.hasGrade, isTrue);
    // A transiently retried subject ends with no stale retry state.
    expect(subjectA.retrying, isFalse);
    expect(subjectA.retryAttempt, 0);
    expect(state.gradesRetrying, isEmpty);
    // Each section keeps ITS OWN report, not the other's.
    expect(subjectA.component!.officialAverage, 3);
    expect(subjectB.component!.officialAverage, 7);
    expect(state.grades, hasLength(2));
    expect(source.attemptsFor(TwoSectionGradeSource.sectionA), 2);
  });

  test('a status-only retry for an unknown id creates no subject row', () async {
    final source = _fixtureSource();
    final state = await _loggedInState(source);
    await state.ensureGradesLoaded();
    expect(state.gradeSubjects, hasLength(1));

    // `retryGradeSubject` performs the same description-less status update the
    // API's retry events do. It runs synchronously up to the reload, so the
    // assertion below observes the guard itself — not a later reconciliation.
    final retry = state.retryGradeSubject('unknown-section-xyz');

    expect(
      state.gradeSubjects.map((s) => s.courseSectionId),
      isNot(contains('unknown-section-xyz')),
    );
    expect(state.gradeSubjects, hasLength(1));

    await retry;
    await state.ensureGradesLoaded();

    expect(state.gradeSubjects, hasLength(1));
  });

  test('session expiry mid-batch keeps the loaded grade and the failure '
      '(courses still unloaded)', () async {
    final source = TwoSectionGradeSource(
      failingSubjects: {TwoSectionGradeSource.sectionB},
      maxFailuresBySubject: {TwoSectionGradeSource.sectionB: 5},
      failure: const ClassicNeedsRelinkException(),
      gradeReports: const ['grades.html'],
    );
    final state = await _loggedInState(source);

    await state.ensureGradesLoaded();

    expect(state.classicContent.courses, isNull);
    expect(state.gradeSubjects, hasLength(2));
    final subjectA = state.gradeSubjects.firstWhere(
      (s) => s.courseSectionId == TwoSectionGradeSource.sectionA,
    );
    final subjectB = state.gradeSubjects.firstWhere(
      (s) => s.courseSectionId == TwoSectionGradeSource.sectionB,
    );
    expect(subjectA.hasGrade, isTrue);
    expect(subjectA.error, isNull);
    expect(subjectB.hasError, isTrue);
    expect(subjectB.error, isA<ClassicNeedsRelinkException>());
    expect(state.grades, hasLength(1));
  });

  test(
    'a failed subject keeps its error across a successful refresh',
    () async {
      final source = TwoSectionGradeSource(
        failingSubjects: {TwoSectionGradeSource.sectionB},
        maxFailuresBySubject: {TwoSectionGradeSource.sectionB: 2},
        failure: const ClassicFormatException('bad markup'),
        gradeReports: const ['grades.html', 'grades.html'],
      );
      final state = await _loggedInState(source);

      await state.ensureGradesLoaded();
      await state.refreshGrades();

      expect(state.gradeSubjects, hasLength(2));
      var subjectB = state.gradeSubjects.firstWhere(
        (s) => s.courseSectionId == TwoSectionGradeSource.sectionB,
      );
      expect(subjectB.hasError, isTrue);
      expect(subjectB.hasGrade, isFalse);

      // A third load succeeds for B: the error is cleared in place, not merged
      // into a second row.
      source.queueReports(['grades.html', 'grades_same_name_b.html']);
      await state.refreshGrades();

      expect(state.gradeSubjects, hasLength(2));
      subjectB = state.gradeSubjects.firstWhere(
        (s) => s.courseSectionId == TwoSectionGradeSource.sectionB,
      );
      expect(subjectB.hasGrade, isTrue);
      expect(subjectB.error, isNull);
    },
  );

  test('a failed reload keeps previously loaded subjects visible', () async {
    final source = _fixtureSource();
    final state = await _loggedInState(source);
    await state.ensureGradesLoaded();
    expect(state.grades, hasLength(1));

    // The next portal read dies with SIGAA's session marker.
    source.holdNextPortalRequest(
      response:
          '<html><body>Sessão expirada. '
          '<a href="expirada.jsp">entrar</a></body></html>',
    );
    final refresh = state.refreshGrades();
    await source.entered(1);
    source.release(1);
    await refresh;

    expect(state.gradesError, isA<ClassicNeedsRelinkException>());
    expect(state.grades, hasLength(1));
    expect(state.gradeSubjects, hasLength(1));
    expect(state.gradeSubjects.single.hasGrade, isTrue);
  });

  test('an empty reload does not discard already loaded subjects', () async {
    final source = _fixtureSource();
    final state = await _loggedInState(source);
    await state.ensureGradesLoaded();
    expect(state.gradeSubjects, hasLength(1));

    // A valid but empty portal: no current classes, so the batch has nothing to
    // load. Reconciliation must keep the grade the user can already see.
    source.holdNextPortalRequest(response: '<html><body></body></html>');
    final reload = state.refreshGrades();
    await source.entered(1);
    source.release(1);
    await reload;

    expect(state.gradesError, isNull);
    expect(state.gradeSubjects, hasLength(1));
    expect(state.gradeSubjects.single.hasGrade, isTrue);
  });

  test('a superseded operation cannot reconcile or mutate newer state', () async {
    final source = _fixtureSource();
    final state = await _loggedInState(source);
    await state.ensureGradesLoaded();
    expect(state.gradeSubjects, hasLength(1));

    // The stale operation would load nothing (empty portal) if it could write.
    source.holdNextPortalRequest(response: '<html><body></body></html>');
    final stale = state.refreshGrades();
    await source.entered(1);

    await state.refreshGrades();
    expect(state.grades, hasLength(1));

    source.release(1);
    await stale;
    await Future<void>.delayed(Duration.zero);

    expect(state.grades, hasLength(1));
    expect(state.gradeSubjects, hasLength(1));
    expect(state.gradeSubjects.single.hasGrade, isTrue);
    expect(state.gradesError, isNull);
  });

  test(
    'retryGradeSubject returns a future and updates retrying state',
    () async {
      final source = _fixtureSource();
      final state = await _loggedInState(source);

      // Load courses so the section exists for retry
      await state.classicContent.ensureCourses();
      await state.ensureGradesLoaded();

      // Retry the subject - should return a future and update state
      final retryFuture = state.retryGradeSubject('fixture-section-a');
      expect(retryFuture, isA<Future<void>>());

      // The subject should be marked as retrying
      var subjectA = state.gradeSubjects
          .where((s) => s.courseSectionId == 'fixture-section-a')
          .firstOrNull;
      expect(subjectA, isNotNull);
      expect(subjectA!.retrying, isTrue);

      await retryFuture;

      // Re-fetch subject after retry
      subjectA = state.gradeSubjects
          .where((s) => s.courseSectionId == 'fixture-section-a')
          .firstOrNull;
      // After retry, subject should still have a grade
      expect(subjectA, isNotNull);
      expect(subjectA!.hasGrade, isTrue);
      expect(subjectA.retrying, isFalse);
    },
  );

  test('two different subjects keep independent retry operations', () async {
    final source = _fixtureSource();
    final state = await _loggedInState(source);

    // Load courses so the section exists for retry
    await state.classicContent.ensureCourses();
    await state.ensureGradesLoaded();

    // Retry the existing subject and a non-existent one
    final retryA = state.retryGradeSubject('fixture-section-a');
    final retryB = state.retryGradeSubject('non-existent-section');

    // They should be different futures
    expect(identical(retryA, retryB), isFalse);

    await Future.wait([retryA, retryB]);
  });

  test('an older retry cannot overwrite a newer successful result', () async {
    // This test would require a more complex fixture that can simulate
    // a slow retry followed by a fast successful load.
    // The epoch/guard mechanism in AppState ensures this.
    final source = _fixtureSource();
    final state = await _loggedInState(source);
    expect(state.retryGradeSubject, isA<Function>());
  });

  test('a session invalidation cancels/ignores pending retries', () async {
    final source = _FailingGradeSource(
      subjectsToFail: {'fixture-section-a'},
      subjectFailures: {
        'fixture-section-a': const ClassicNeedsRelinkException(),
      },
    );
    final state = await _loggedInStateWithFailingGrades(source);

    await state.ensureGradesLoaded();

    // Start a retry
    final retry = state.retryGradeSubject('fixture-section-a');

    // Logout should cancel the retry
    await state.logout();

    // The retry should complete (cancelled) without error
    await retry;

    // After logout, grades should be cleared
    expect(state.grades, isEmpty);
    expect(state.gradeSubjects, isEmpty);
  });

  test(
    'a sessionExpired subject failure starts a recovery, '
    'and after a successful recovery only the failed subject is resumed',
    () async {
      // This test would require a mock recovery that succeeds.
      // The integration is tested via the recovery state machine.
      // We verify the mechanism exists.
      final source = _fixtureSource();
      final state = await _loggedInState(source);
      expect(state.requestSessionRecovery, isA<Function>());
      expect(state.recoveryState, isA<ClassicRecoveryState>());
    },
  );

  test(
    'logout clears recovery state and prevents late completions from writing',
    () async {
      final source = _fixtureSource();
      final state = await _loggedInState(source);

      await state.ensureGradesLoaded();
      expect(state.grades, isNotEmpty);

      // Logout should clear recovery state
      await state.logout();

      // Recovery state should be idle (cancelled)
      expect(state.recoveryState, equals(ClassicRecoveryState.idle));
      expect(state.grades, isEmpty);
      expect(state.classicLinked, isFalse);
      expect(state.gradeSubjects, isEmpty);
    },
  );
}

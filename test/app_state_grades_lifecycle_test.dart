import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:student_portal/data/auth_service.dart';
import 'package:student_portal/data/classic/classic.dart';
import 'package:student_portal/data/session.dart';
import 'package:student_portal/features/classic/classic_data_controller.dart';
import 'package:student_portal/state/app_state.dart';
import 'package:student_portal/state/classic_credentials.dart';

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

class _StubCredentials extends ClassicCredentialsStore {
  @override
  Future<void> save(String username, String password) async {}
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

Future<AppState> _loggedInState(_GatedClassicSource source) async {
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
}

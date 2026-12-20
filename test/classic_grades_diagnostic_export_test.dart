import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:spigaa/data/auth_service.dart';
import 'package:spigaa/data/classic/classic.dart';
import 'package:spigaa/data/session.dart';
import 'package:spigaa/data/session_record_store.dart';
import 'package:spigaa/features/grades/classic_grades_diagnostic_export.dart';
import 'package:spigaa/state/app_state.dart';
import 'package:spigaa/state/classic_credentials.dart';

import 'classic_fixtures.dart';

const _syntheticStudentId = 700001;

class _StubAuth extends AuthService {
  @override
  Future<Session> login(String username, String password) async => Session(
    accessToken: 'test-access-token',
    refreshToken: 'test-refresh-token',
    expiresAt: DateTime.now().add(const Duration(hours: 1)),
  );
}

class _StubCredentials extends ClassicCredentialsStore {
  @override
  Future<ClassicCredentials?> read() async => null;

  @override
  Future<void> save(String username, String password) async {}

  @override
  Future<void> clear() async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    SessionRecordStore.fileLockEnabled = false;
  });

  test('classic diagnostic payload preserves grades without secrets', () async {
    SharedPreferences.setMockInitialValues({});
    final client = MockClient((
      request,
    ) async {
      switch (request.url.path) {
        case '/user':
          return http.Response(
            jsonEncode({
              'usuario': 'student-username',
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
        case '/v1/notas/$_syntheticStudentId':
          return http.Response('[]', 200);
        default:
          return http.Response('Unexpected request', 500);
      }
    });
    final source = FakeClassicSource()
      ..onGet(ClassicApi.portalPath, fixture('grades_portal.html'))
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
    final state = AppState(
      auth: _StubAuth(),
      client: client,
      classicCredentials: _StubCredentials(),
      classicSourceOverride: source,
    )..classicLinked = true;
    addTearDown(state.dispose);
    await state.login('student', 'password');
    await state.classicContent.ensureCourses();
    await state.refreshGrades();

    final payload = buildClassicGradesDiagnosticPayload(
      state,
      generatedAt: DateTime.utc(2026, 12, 18, 12),
    );
    final encoded = jsonEncode(payload);

    expect(payload['generatedAt'], '2026-12-18T12:00:00.000Z');
    expect(payload['classicLinked'], isTrue);
    expect(payload['gradesLoading'], isFalse);
    expect(payload['gradesError'], isNull);
    final subjects = payload['subjects']! as List<Object?>;
    final subject = subjects.single! as Map<String, Object?>;
    expect(subject['courseSectionId'], 'fixture-section-a');
    expect(subject['description'], 'Synthetic Course');
    expect(subject['source'], 'sigaaClassic');
    expect(subject['status'], 'success');
    final component = subject['component']! as Map<String, Object?>;
    expect(component['description'], 'Synthetic Course');
    expect(component['year'], 2026);
    expect(component['term'], 2);
    expect(component['officialAverage'], isNotNull);
    expect(component['units'], isNotEmpty);
    expect(payload['enrolledSections'], [
      {
        'courseSectionId': 'fixture-section-a',
        'name': 'Synthetic Course',
      },
    ]);

    expect(encoded, isNot(contains('test-access-token')));
    expect(encoded, isNot(contains('test-refresh-token')));
    expect(encoded, isNot(contains('$_syntheticStudentId')));
    expect(encoded, isNot(contains('student-username')));
    expect(encoded, isNot(contains('student@example.invalid')));
    expect(encoded, isNot(contains('password')));
    expect(encoded, isNot(contains('ViewState')));
  });
}

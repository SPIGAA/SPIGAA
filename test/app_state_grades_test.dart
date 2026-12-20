import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:spigaa/core/models/grade_subjects.dart';
import 'package:spigaa/data/auth_service.dart';
import 'package:spigaa/data/classic/classic.dart';
import 'package:spigaa/data/session.dart';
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

  test(
    'requests Meu IFSC /v1/notas and still verifies grades with SIGAA',
    () async {
    SharedPreferences.setMockInitialValues({});
    final requestedPaths = <String>[];
    final client = MockClient((request) async {
      requestedPaths.add(request.url.path);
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
        case '/v1/notas/$_syntheticStudentId':
          return http.Response('[]', 200);
        default:
          return http.Response('Unexpected Meu IFSC request', 500);
      }
    });
    final source = FakeClassicSource()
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

    await state.login('student', 'password');
    await state.refreshGrades();

    expect(state.grades, isNotEmpty);
    expect(
      state.grades.every((grade) => grade.description.trim().isNotEmpty),
      isTrue,
    );
    expect(state.gradesError, isNull);
    expect(state.gradeSubjects.single.source, GradeSource.sigaaClassic);
    expect(
      requestedPaths.where((path) => path == '/v1/notas/$_syntheticStudentId'),
      hasLength(1),
    );

    await state.logout();
    state.dispose();
  });
}

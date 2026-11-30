import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:student_portal/data/auth_service.dart';
import 'package:student_portal/data/classic/classic.dart';
import 'package:student_portal/data/session.dart';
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'loads grades from Classic and never calls Meu IFSC /v1/notas',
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
      expect(
        requestedPaths.where((path) => path.startsWith('/v1/notas/')),
        isEmpty,
      );

      await state.logout();
      state.dispose();
    },
  );

  test('each AppState owns its classic session queue', () {
    final first = AppState(classicSourceOverride: FakeClassicSource());
    final second = AppState(classicSourceOverride: FakeClassicSource());
    final firstApi = ClassicApi(first.classicSource);
    final secondApi = ClassicApi(second.classicSource);

    expect(
      firstApi.coordinator,
      isNot(same(secondApi.coordinator)),
      reason: 'authenticated sessions must not share a queue',
    );
    expect(
      firstApi.coordinator,
      same(
        ClassicApi(first.classicSource).coordinator,
      ),
      reason: 'APIs in one session must share that session queue',
    );

    first.dispose();
    second.dispose();
  });

  test('an override without a session host is rejected', () {
    expect(
      () => AppState(classicSourceOverride: _SourceWithoutHost()),
      throwsArgumentError,
    );
  });
}

class _SourceWithoutHost implements ClassicHtmlSource {
  @override
  Future<String> get(String path) async => '';

  @override
  Future<Uint8List> getBytes(Uri url) async => Uint8List(0);

  @override
  Future<String> post(Uri action, Map<String, String> fields) async => '';

  @override
  Future<String> postFields(
    Uri action,
    List<MapEntry<String, String>> fields,
  ) async => '';

  @override
  Future<Uint8List> postBytes(
    Uri action,
    Map<String, String> fields,
  ) async => Uint8List(0);

  @override
  Future<String> postMultipart(
    Uri action,
    Map<String, String> fields, {
    required String fileField,
    required String fileName,
    required Uint8List fileBytes,
  }) async => '';
}

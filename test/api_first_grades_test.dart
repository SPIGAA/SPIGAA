// API-first grades: Meu IFSC REST grades can accelerate verified sections as
// provisional data, while classic SIGAA scraping stays authoritative, verifies
// every section, and continues independently on API failures.

import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:spigaa/core/contracts/classic_source.dart';
import 'package:spigaa/core/models/grade_subjects.dart';
import 'package:spigaa/data/auth_service.dart';
import 'package:spigaa/data/classic/classic.dart';
import 'package:spigaa/data/session.dart';
import 'package:spigaa/data/session_record_store.dart';
import 'package:spigaa/domain/grade_provisional.dart';
import 'package:spigaa/state/app_state.dart';
import 'package:spigaa/state/classic_credentials.dart';

import 'classic_fixtures.dart';

const _syntheticStudentId = 700001;
const _sectionA = 'fixture-section-a';
const _sectionB = 'fixture-section-b';
const _sectionC = 'fixture-section-c';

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

String _courseBaseA() => fixture('course_base.html').replaceFirst(
  '/sigaa/ensino/turma/consultar_turma.jsf',
  '/sigaa/ava/index.jsf',
);

Map<String, Object?> _restRecord({
  String? idTurma,
  String? courseSectionId,
  int idMatriculaComponente = 501,
  required String description,
  num? media,
  List<Map<String, Object?>> units = const [],
}) => {
  'idMatriculaComponente': idMatriculaComponente,
  'idTurma': ?idTurma,
  'courseSectionId': ?courseSectionId,
  'componenteDescricao': description,
  'media': media,
  'ano': 2026,
  'periodo': 2,
  'notasUnidade': units,
};

Map<String, Object?> _unit(num? grade) => {
  'nota': grade,
  'avaliacaoUnidades': const <Map<String, Object?>>[],
};

/// Production-shaped `/v1/notas` record: it intentionally has no `idTurma`
/// or `courseSectionId`.
Map<String, Object?> _productionRestRecord({
  required String description,
  num? media,
  num? finalResult,
  int year = 2026,
  int term = 2,
  List<Map<String, Object?>> units = const [],
}) => {
  'idMatriculaComponente': 501,
  'componenteDescricao': description,
  'media': media,
  'resultadoFinal': finalResult,
  'ano': year,
  'periodo': term,
  'notasUnidade': units,
};

String _coursePage(String fixtureName) => fixture(fixtureName).replaceFirst(
  '/sigaa/ensino/turma/consultar_turma.jsf',
  '/sigaa/ava/index.jsf',
);

Map<String, ({String courseHtml, String reportHtml})> _twoCourseFixtureResponses() => {
  _sectionA: (
    courseHtml: _coursePage('course_base_a.html'),
    reportHtml: fixture('grades.html'),
  ),
  _sectionB: (
    courseHtml: _coursePage('course_base_b.html'),
    reportHtml: fixture('grades_same_name_b.html'),
  ),
};

Map<String, ({String courseHtml, String reportHtml})> _threeCourseFixtureResponses() => {
  _sectionA: (
    courseHtml: _coursePage('course_base_a.html'),
    reportHtml: fixture('grades.html'),
  ),
  _sectionB: (
    courseHtml: _coursePage('course_base_b.html'),
    reportHtml: fixture('grades_same_name_b.html'),
  ),
  _sectionC: (
    courseHtml: _coursePage('course_base_c.html'),
    reportHtml: fixture('grades.html').replaceFirst('TEST101', 'TEST103'),
  ),
};

Future<void> _drainAsync() async {
  for (var i = 0; i < 10; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

Future<void> _flushAsync() async {
  await Future<void>.delayed(Duration.zero);
  await Future<void>.microtask(() {});
  await Future<void>.delayed(Duration.zero);
}

/// Single-course SIGAA fixture source whose next grade report can be held
/// mid-flight to observe provisional state before classic verification.
class _GatedReportSource extends FakeClassicSource {
  _GatedReportSource() {
    onGet(ClassicApi.portalPath, fixture('grades_portal.html'));
    onGet(ClassicApi.coursesPath, fixture('turmas.html'));
    onPost('/sigaa/portais/discente/turmas.jsf', _courseBaseA());
    onPost('/sigaa/ava/index.jsf', fixture('grades.html'));
  }

  Completer<void>? _reportEntered;
  Completer<void>? _reportRelease;

  Future<void> get reportEntered => _reportEntered!.future;

  void holdNextReport() {
    _reportEntered = Completer<void>();
    _reportRelease = Completer<void>();
  }

  void releaseReport() {
    final release = _reportRelease;
    if (release != null && !release.isCompleted) release.complete();
  }

  @override
  Future<String> post(Uri action, Map<String, String> fields) async {
    final entered = _reportEntered;
    final release = _reportRelease;
    if (action.path == '/sigaa/ava/index.jsf' && entered != null && release != null) {
      if (!entered.isCompleted) entered.complete();
      await release.future;
      _reportEntered = null;
      _reportRelease = null;
    }
    return super.post(action, fields);
  }
}

/// Single-course source whose grade report fails to parse. The candidate API
/// grade must remain visibly provisional while the canonical subject exposes
/// the classic failure.
class _FailingReportSource extends FakeClassicSource {
  _FailingReportSource() {
    onGet(ClassicApi.portalPath, fixture('grades_portal.html'));
    onGet(ClassicApi.coursesPath, fixture('turmas.html'));
    onPost('/sigaa/portais/discente/turmas.jsf', _courseBaseA());
  }

  @override
  Future<String> post(Uri action, Map<String, String> fields) async {
    if (action.path == '/sigaa/ava/index.jsf') {
      throw const ClassicFormatException('synthetic incomplete grade report');
    }
    return super.post(action, fields);
  }
}

/// Single-course source whose class page has no "Ver Notas" submenu. Classic
/// has authoritatively confirmed there is no grade report, so any candidate
/// presentation must be removed.
class _GatedEmptyReportSource extends FakeClassicSource {
  _GatedEmptyReportSource() {
    onGet(ClassicApi.portalPath, fixture('grades_portal.html'));
    onGet(ClassicApi.coursesPath, fixture('turmas.html'));
  }

  final reportEntered = Completer<void>();
  final _reportRelease = Completer<void>();

  void releaseReport() {
    if (!_reportRelease.isCompleted) _reportRelease.complete();
  }

  @override
  Future<String> post(Uri action, Map<String, String> fields) async {
    if (action.path == '/sigaa/portais/discente/turmas.jsf') {
      if (!reportEntered.isCompleted) reportEntered.complete();
      await _reportRelease.future;
      return _courseBaseA().replaceAll('Ver Notas', 'Principal');
    }
    return super.post(action, fields);
  }
}

/// Two-selected-sections source (same display name, distinct ids) whose portal
/// GET can be held until the REST response is available, so prioritization is
/// deterministic without live timing.
class _PortalGatedTwoSectionSource extends TwoSectionGradeSource {
  _PortalGatedTwoSectionSource({required super.gradeReports});

  final portalEntered = Completer<void>();
  final portalRelease = Completer<void>();
  final openedOrder = <String>[];

  @override
  Future<String> get(String path) async {
    if (path == ClassicApi.portalPath) {
      if (!portalEntered.isCompleted) portalEntered.complete();
      await portalRelease.future;
    }
    return super.get(path);
  }

  @override
  Future<String> post(Uri action, Map<String, String> fields) async {
    if (action.path == '/sigaa/portais/discente/turmas.jsf') {
      final id = fields['idTurma'];
      if (id != null) openedOrder.add(id);
    }
    return super.post(action, fields);
  }
}

/// Serves distinct portal courses (so candidate descriptions are
/// unambiguous), records the order in which classic opens them, and can gate
/// the portal GET and first grade report for deterministic assertions.
class _GatedOrderedFixtureSource extends FakeClassicSource {
  _GatedOrderedFixtureSource({
    required String portalHtml,
    required String coursesHtml,
    required this.responses,
    this.holdFirstReport = false,
  }) {
    onGet(ClassicApi.portalPath, portalHtml);
    onGet(ClassicApi.coursesPath, coursesHtml);
    if (holdFirstReport) {
      _firstReportEntered = Completer<void>();
      _firstReportRelease = Completer<void>();
    }
  }

  final Map<String, ({String courseHtml, String reportHtml})> responses;
  final bool holdFirstReport;
  final portalEntered = Completer<void>();
  final portalRelease = Completer<void>();
  final openedOrder = <String>[];
  final reportOrder = <String>[];

  String? _openedSectionId;
  Completer<void>? _firstReportEntered;
  Completer<void>? _firstReportRelease;

  Future<void> get firstReportEntered => _firstReportEntered!.future;

  void releaseFirstReport() {
    final release = _firstReportRelease;
    if (release != null && !release.isCompleted) release.complete();
  }

  @override
  Future<String> get(String path) async {
    if (path == ClassicApi.portalPath) {
      if (!portalEntered.isCompleted) portalEntered.complete();
      await portalRelease.future;
    }
    return super.get(path);
  }

  @override
  Future<String> post(Uri action, Map<String, String> fields) async {
    if (action.path == '/sigaa/portais/discente/turmas.jsf') {
      final id = fields['idTurma'];
      if (id != null) {
        openedOrder.add(id);
        _openedSectionId = id;
        final response = responses[id];
        if (response != null) return response.courseHtml;
      }
    }
    if (action.path == '/sigaa/ava/index.jsf') {
      final id = _openedSectionId ?? '';
      reportOrder.add(id);
      final entered = _firstReportEntered;
      final release = _firstReportRelease;
      if (entered != null && release != null && !entered.isCompleted) {
        entered.complete();
        await release.future;
      }
      final response = responses[id];
      if (response != null) return response.reportHtml;
    }
    return super.post(action, fields);
  }
}

Future<AppState> _loginWithRest({
  required ClassicHtmlSource source,
  required Future<http.Response> Function() onGrades,
  List<String>? requestedPaths,
  void Function()? onRestRequested,
}) async {
  SharedPreferences.setMockInitialValues({});
  final client = MockClient((request) async {
    requestedPaths?.add(request.url.path);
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
        onRestRequested?.call();
        return onGrades();
      default:
        return http.Response('Unexpected Meu IFSC request', 500);
    }
  });
  final state = AppState(
    auth: _StubAuth(),
    client: client,
    classicCredentials: _StubCredentials(),
    classicSourceOverride: source,
  )..classicLinked = true;
  addTearDown(state.dispose);
  await state.login('student', 'password');
  return state;
}

Future<void> _waitFor(
  bool Function() condition, {
  required String reason,
}) async {
  for (var i = 0; i < 200; i++) {
    if (condition()) return;
    await Future<void>.delayed(Duration.zero);
  }
  fail('Timed out waiting for: $reason');
}

class _GatedLoad {
  _GatedLoad({
    required this.state,
    required this.source,
    required this.load,
    required this.restResponse,
  });

  final AppState state;
  final _GatedOrderedFixtureSource source;
  final Future<void> load;
  final Completer<http.Response> restResponse;

  Future<void> completeRestAndReleasePortal(http.Response response) async {
    restResponse.complete(response);
    await _drainAsync();
    source.portalRelease.complete();
  }
}

Future<_GatedLoad> _startGatedTwoCourseLoad({
  bool holdFirstReport = false,
}) async {
  final source = _GatedOrderedFixtureSource(
    portalHtml: fixture('portal_two_courses.html'),
    coursesHtml: fixture('turmas_two_current.html'),
    responses: _twoCourseFixtureResponses(),
    holdFirstReport: holdFirstReport,
  );
  final restRequested = Completer<void>();
  final restResponse = Completer<http.Response>();
  final state = await _loginWithRest(
    source: source,
    onRestRequested: () {
      if (!restRequested.isCompleted) restRequested.complete();
    },
    onGrades: () => restResponse.future,
  );
  final load = state.ensureGradesLoaded();
  await source.portalEntered.future;
  await restRequested.future;
  return _GatedLoad(
    state: state,
    source: source,
    load: load,
    restResponse: restResponse,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() {
    SessionRecordStore.fileLockEnabled = false;
  });

  test(
    'verified API grades show as provisional before classic completes, '
    'then classic supersedes them',
    () async {
      final source = _GatedReportSource()..holdNextReport();
      final state = await _loginWithRest(
        source: source,
        onGrades: () async => http.Response(
          jsonEncode([
            _restRecord(
              idTurma: _sectionA,
              description: 'Preliminary API Subject',
              media: 8,
              units: [_unit(8)],
            ),
          ]),
          200,
        ),
      );

      final load = state.ensureGradesLoaded();
      await source.reportEntered;
      await _waitFor(
        () => state.gradeSubjects.any((s) => s.isProvisional),
        reason: 'verified provisional API grade to be published',
      );

      final provisional = state.gradeSubjects.single;
      expect(provisional.courseSectionId, _sectionA);
      expect(provisional.source, GradeSource.apiProvisional);
      expect(provisional.component!.officialAverage, 8);
      expect(state.grades.single.description, 'Preliminary API Subject');
      expect(state.gradesError, isNull);

      source.releaseReport();
      await load;

      final verified = state.gradeSubjects.single;
      expect(verified.courseSectionId, _sectionA);
      expect(verified.source, GradeSource.sigaaClassic);
      expect(verified.isProvisional, isFalse);
      expect(verified.component!.officialAverage, 3);
      expect(state.grades.single.officialAverage, 3);
      expect(state.gradesError, isNull);
    },
  );

  test(
    'candidate-only API grade appears before classic completes and is replaced '
    'by the classic result',
    () async {
      final source = _GatedReportSource()..holdNextReport();
      final state = await _loginWithRest(
        source: source,
        onGrades: () async => http.Response(
          jsonEncode([
            _productionRestRecord(
              description: '  synthetic-course  ',
              media: 8,
              finalResult: null,
              units: [_unit(8)],
            ),
          ]),
          200,
        ),
      );

      final load = state.ensureGradesLoaded();
      await source.reportEntered;
      await _waitFor(
        () => state.provisionalGradeAssociations.isNotEmpty,
        reason: 'candidate-only API grade to be published',
      );

      final provisional = state.provisionalGradeAssociations.single;
      expect(provisional.restRecordId, '501');
      expect(provisional.candidateSectionId, _sectionA);
      expect(provisional.restDescription, '  synthetic-course  ');
      expect(provisional.candidateDescription, 'Synthetic Course');
      expect(provisional.status, ProvisionalGradeStatus.apiUnverified);
      // Candidate data stays outside canonical subject-scoped grades.
      expect(state.grades, isEmpty);
      expect(
        state.gradeSubjects.where((subject) => subject.source != null),
        isEmpty,
      );

      source.releaseReport();
      await load;

      expect(state.provisionalGradeAssociations, isEmpty);
      expect(state.gradeSubjects.single.source, GradeSource.sigaaClassic);
      expect(state.gradeSubjects.single.component!.officialAverage, 3);
      expect(state.grades.single.officialAverage, 3);
    },
  );

  test(
    'a failed classic scrape keeps the candidate provisional and exposes the '
    'classic failure',
    () async {
      final state = await _loginWithRest(
        source: _FailingReportSource(),
        onGrades: () async => http.Response(
          jsonEncode([
            _productionRestRecord(
              description: 'Synthetic Course',
              media: 8,
              finalResult: null,
              units: [_unit(8)],
            ),
          ]),
          200,
        ),
      );

      await state.ensureGradesLoaded();
      await _waitFor(
        () => state.provisionalGradeAssociations.isNotEmpty,
        reason: 'candidate-only API grade to survive the classic failure',
      );

      expect(state.provisionalGradeAssociations, hasLength(1));
      expect(
        state.provisionalGradeAssociations.single.candidateSectionId,
        _sectionA,
      );
      expect(state.grades, isEmpty);
      expect(state.gradeSubjects.single.hasGrade, isFalse);
      expect(state.gradeSubjects.single.hasError, isTrue);
      expect(state.gradeSubjects.single.source, isNull);
    },
  );

  test(
    'an authoritative classic empty result removes the candidate and both '
    'provenances disappear',
    () async {
      final source = _GatedEmptyReportSource();
      final state = await _loginWithRest(
        source: source,
        onGrades: () async => http.Response(
          jsonEncode([
            _productionRestRecord(
              description: 'Synthetic Course',
              media: 8,
              finalResult: null,
              units: [_unit(8)],
            ),
          ]),
          200,
        ),
      );

      final load = state.ensureGradesLoaded();
      await source.reportEntered.future;
      await _waitFor(
        () => state.provisionalGradeAssociations.isNotEmpty,
        reason: 'candidate-only API grade to be published before empty result',
      );
      expect(state.grades, isEmpty);

      source.releaseReport();
      await load;

      expect(state.provisionalGradeAssociations, isEmpty);
      expect(state.grades, isEmpty);
      expect(state.gradeSubjects, isEmpty);
    },
  );

  test('a conflicting academic period never publishes a candidate', () async {
    final source = _GatedReportSource()..holdNextReport();
    final state = await _loginWithRest(
      source: source,
      onGrades: () async => http.Response(
        jsonEncode([
          _productionRestRecord(
            description: 'Synthetic Course',
            media: 8,
            finalResult: null,
            year: 2025,
            units: [_unit(8)],
          ),
        ]),
        200,
      ),
    );

    final load = state.ensureGradesLoaded();
    await source.reportEntered;
    await _flushAsync();

    expect(state.provisionalGradeAssociations, isEmpty);
    expect(state.grades, isEmpty);

    source.releaseReport();
    await load;
    expect(state.gradeSubjects.single.source, GradeSource.sigaaClassic);
  });

  test(
    'logout discards a published candidate and a late REST result cannot '
    'restore it',
    () async {
      final source = _GatedReportSource()..holdNextReport();
      final state = await _loginWithRest(
        source: source,
        onGrades: () async => http.Response(
          jsonEncode([
            _productionRestRecord(
              description: 'Synthetic Course',
              media: 8,
              finalResult: null,
              units: [_unit(8)],
            ),
          ]),
          200,
        ),
      );

      final load = state.ensureGradesLoaded();
      await source.reportEntered;
      await _waitFor(
        () => state.provisionalGradeAssociations.isNotEmpty,
        reason: 'candidate-only API grade to be published',
      );

      await state.logout();
      expect(state.provisionalGradeAssociations, isEmpty);

      source.releaseReport();
      await load;
      await _flushAsync();
      expect(state.provisionalGradeAssociations, isEmpty);
      expect(state.grades, isEmpty);
    },
  );

  test(
    'classic-confirmed grade is never overwritten by a new API provisional',
    () async {
      final source = _GatedReportSource();
      var restCalls = 0;
      final secondRestRequested = Completer<void>();
      final state = await _loginWithRest(
        source: source,
        onGrades: () async {
          restCalls++;
          if (restCalls == 2 && !secondRestRequested.isCompleted) {
            secondRestRequested.complete();
          }
          return http.Response(
            jsonEncode([
              _restRecord(
                idTurma: _sectionA,
                description: 'API Subject',
                media: restCalls == 1 ? 8 : 9,
                units: [_unit(restCalls == 1 ? 8 : 9)],
              ),
            ]),
            200,
          );
        },
      );

      await state.ensureGradesLoaded();
      expect(state.gradeSubjects.single.source, GradeSource.sigaaClassic);
      expect(state.gradeSubjects.single.component!.officialAverage, 3);

      source.holdNextReport();
      final refresh = state.refreshGrades();
      await source.reportEntered;
      await secondRestRequested.future;
      await _flushAsync();

      // API provisional arrived during reload, but classic is authoritative.
      expect(state.gradeSubjects.single.source, GradeSource.sigaaClassic);
      expect(state.gradeSubjects.single.component!.officialAverage, 3);

      source.releaseReport();
      await refresh;
      expect(state.gradeSubjects.single.source, GradeSource.sigaaClassic);
      expect(state.gradeSubjects.single.component!.officialAverage, 3);
      expect(restCalls, 2);
    },
  );

  test(
    'a subject with no REST record is not treated as missing and keeps order',
    () async {
      final source = _PortalGatedTwoSectionSource(
        gradeReports: const ['grades.html', 'grades_same_name_b.html'],
      );
      final restRequested = Completer<void>();
      final state = await _loginWithRest(
        source: source,
        onRestRequested: () {
          if (!restRequested.isCompleted) restRequested.complete();
        },
        onGrades: () async => http.Response(
          jsonEncode([
            _restRecord(
              idTurma: _sectionA,
              description: 'API Course A',
              media: 8,
              units: [_unit(8)],
            ),
          ]),
          200,
        ),
      );

      final load = state.ensureGradesLoaded();
      await source.portalEntered.future;
      await restRequested.future;
      await _flushAsync();
      source.portalRelease.complete();
      await load;

      // B has no REST record; that must not be read as a missing grade.
      expect(source.openedOrder, [_sectionA, _sectionB]);
      expect(state.gradeSubjects, hasLength(2));
      expect(
        state.gradeSubjects.every((s) => s.source == GradeSource.sigaaClassic),
        isTrue,
      );
      final subjectA = state.gradeSubjects.firstWhere(
        (s) => s.courseSectionId == _sectionA,
      );
      final subjectB = state.gradeSubjects.firstWhere(
        (s) => s.courseSectionId == _sectionB,
      );
      expect(subjectA.component!.officialAverage, 3);
      expect(subjectB.component!.officialAverage, 7);
      expect(state.gradesError, isNull);
    },
  );

  test(
    'empty/null API grades make that section scrape before complete API sections',
    () async {
      final source = _PortalGatedTwoSectionSource(
        gradeReports: const ['grades_same_name_b.html', 'grades.html'],
      );
      final restRequested = Completer<void>();
      final state = await _loginWithRest(
        source: source,
        onRestRequested: () {
          if (!restRequested.isCompleted) restRequested.complete();
        },
        onGrades: () async => http.Response(
          jsonEncode([
            _restRecord(
              idTurma: _sectionA,
              description: 'API Course A',
              media: 8,
              units: [_unit(8)],
            ),
            _restRecord(
              idTurma: _sectionB,
              description: 'API Course B',
              media: null,
              units: const [],
            ),
          ]),
          200,
        ),
      );

      final load = state.ensureGradesLoaded();
      await source.portalEntered.future;
      await restRequested.future;
      await _flushAsync();
      source.portalRelease.complete();
      await load;

      expect(source.openedOrder, [_sectionB, _sectionA]);
      expect(state.gradeSubjects, hasLength(2));
      expect(
        state.gradeSubjects.every((s) => s.source == GradeSource.sigaaClassic),
        isTrue,
      );
      // Empty API values are never displayed as "no grades".
      expect(
        state.gradeSubjects.where((s) => s.source == GradeSource.apiProvisional),
        isEmpty,
      );
    },
  );

  test(
    'API failure never becomes an empty/error grade state and classic still loads',
    () async {
      final source = _GatedReportSource();
      final state = await _loginWithRest(
        source: source,
        onGrades: () async => http.Response('upstream error', 500),
      );

      await state.ensureGradesLoaded();

      expect(state.gradesError, isNull);
      expect(state.grades, isNotEmpty);
      expect(state.grades.single.officialAverage, 3);
      expect(state.gradeSubjects.single.source, GradeSource.sigaaClassic);
      expect(state.gradeSubjects.single.hasError, isFalse);
    },
  );

  test(
    'empty API list does not fabricate subjects and classic still verifies',
    () async {
      final source = _GatedReportSource();
      final state = await _loginWithRest(
        source: source,
        onGrades: () async => http.Response('[]', 200),
      );

      await state.ensureGradesLoaded();

      expect(state.gradesError, isNull);
      expect(state.gradeSubjects.single.source, GradeSource.sigaaClassic);
      expect(state.gradeSubjects.single.component!.officialAverage, 3);
    },
  );

  test(
    'name/code metadata without an explicit section id never creates a provisional course grade',
    () async {
      final source = _GatedReportSource()..holdNextReport();
      final state = await _loginWithRest(
        source: source,
        onGrades: () async => http.Response(
          jsonEncode([
            _restRecord(
              idMatriculaComponente: 501,
              description: 'Synthetic Course',
              media: 9,
              units: [_unit(9)],
            ),
          ]),
          200,
        ),
      );

      final load = state.ensureGradesLoaded();
      await source.reportEntered;
      await _waitFor(
        () => state.gradesLoading && state.gradesProgress != null,
        reason: 'classic loading to be in progress',
      );
      await _flushAsync();

      // No idTurma/courseSectionId -> fail closed; never guessed by name.
      expect(state.grades, isEmpty);
      expect(
        state.gradeSubjects.where((s) => s.source == GradeSource.apiProvisional),
        isEmpty,
      );

      source.releaseReport();
      await load;
      expect(state.gradeSubjects.single.source, GradeSource.sigaaClassic);
      expect(state.gradeSubjects.single.component!.officialAverage, 3);
    },
  );

  test(
    'unknown API section id is rejected and classic remains the only source',
    () async {
      final source = _GatedReportSource()..holdNextReport();
      final state = await _loginWithRest(
        source: source,
        onGrades: () async => http.Response(
          jsonEncode([
            _restRecord(
              idTurma: 'not-a-current-section',
              description: 'Synthetic Course',
              media: 9,
              units: [_unit(9)],
            ),
          ]),
          200,
        ),
      );

      final load = state.ensureGradesLoaded();
      await source.reportEntered;
      await _flushAsync();
      expect(
        state.gradeSubjects.where((s) => s.isProvisional),
        isEmpty,
      );

      source.releaseReport();
      await load;
      expect(state.gradeSubjects.single.courseSectionId, _sectionA);
      expect(state.gradeSubjects.single.source, GradeSource.sigaaClassic);
    },
  );

  test(
    'stale API result arriving after logout cannot publish provisional grades',
    () async {
      final source = _GatedReportSource();
      final restRequested = Completer<void>();
      final restResponse = Completer<http.Response>();
      final state = await _loginWithRest(
        source: source,
        onRestRequested: () {
          if (!restRequested.isCompleted) restRequested.complete();
        },
        onGrades: () => restResponse.future,
      );

      final load = state.ensureGradesLoaded();
      await restRequested.future;
      await state.logout();
      expect(state.grades, isEmpty);
      expect(state.gradeSubjects, isEmpty);

      restResponse.complete(
        http.Response(
          jsonEncode([
            _restRecord(
              idTurma: _sectionA,
              description: 'Late API Subject',
              media: 9,
              units: [_unit(9)],
            ),
          ]),
          200,
        ),
      );
      await load;
      await _flushAsync();

      expect(state.grades, isEmpty);
      expect(state.gradeSubjects, isEmpty);
    },
  );

  test(
    'a provisional candidate never prevents every classic section from being '
    'scraped',
    () async {
      final run = await _startGatedTwoCourseLoad(holdFirstReport: true);
      await run.completeRestAndReleasePortal(
        http.Response(
          jsonEncode([
            _productionRestRecord(
              description: 'Synthetic Course B',
              media: 8,
              finalResult: null,
              units: [_unit(8)],
            ),
          ]),
          200,
        ),
      );
      await run.source.firstReportEntered;
      await _flushAsync();

      expect(
        run.state.provisionalGradeAssociations.single.candidateSectionId,
        _sectionB,
      );
      // Complete API data does not change the normal classic order.
      expect(run.source.openedOrder, [_sectionA]);

      run.source.releaseFirstReport();
      await run.load;

      expect(run.source.openedOrder, [_sectionA, _sectionB]);
      expect(run.source.reportOrder, [_sectionA, _sectionB]);
      expect(run.state.provisionalGradeAssociations, isEmpty);
      expect(run.state.gradeSubjects, hasLength(2));
      expect(
        run.state.gradeSubjects.every(
          (subject) => subject.source == GradeSource.sigaaClassic,
        ),
        isTrue,
      );
    },
  );

  test(
    'a stale candidate REST response arriving after logout cannot publish '
    'provisional grades',
    () async {
      final source = _GatedReportSource()..holdNextReport();
      final restRequested = Completer<void>();
      final restResponse = Completer<http.Response>();
      final state = await _loginWithRest(
        source: source,
        onRestRequested: () {
          if (!restRequested.isCompleted) restRequested.complete();
        },
        onGrades: () => restResponse.future,
      );

      final load = state.ensureGradesLoaded();
      await restRequested.future;
      await state.logout();

      restResponse.complete(
        http.Response(
          jsonEncode([
            _productionRestRecord(
              description: 'Synthetic Course',
              media: 9,
              finalResult: null,
              units: [_unit(9)],
            ),
          ]),
          200,
        ),
      );
      source.releaseReport();
      await load;
      await _flushAsync();

      expect(state.provisionalGradeAssociations, isEmpty);
      expect(state.grades, isEmpty);
      expect(state.gradeSubjects, isEmpty);
    },
  );

  test(
    'production-shaped REST record without section ids prioritizes its candidate first',
    () async {
      final run = await _startGatedTwoCourseLoad(holdFirstReport: true);
      await run.completeRestAndReleasePortal(
        http.Response(
          jsonEncode([
            _productionRestRecord(
              description: 'Synthetic Course B',
              media: null,
              finalResult: null,
            ),
          ]),
          200,
        ),
      );
      await run.source.firstReportEntered;
      await _flushAsync();

      // B is the matching candidate and has missing REST grades, so it opens
      // before A in the original portal order.
      expect(run.source.openedOrder, [_sectionB]);
      expect(
        run.state.gradeSubjects.where(
          (s) => s.source == GradeSource.apiProvisional,
        ),
        isEmpty,
      );
      expect(run.state.grades, isEmpty);

      run.source.releaseFirstReport();
      await run.load;

      expect(run.source.openedOrder, [_sectionB, _sectionA]);
      expect(run.source.reportOrder, [_sectionB, _sectionA]);
      expect(run.state.gradeSubjects, hasLength(2));
      expect(
        run.state.gradeSubjects.every(
          (s) => s.source == GradeSource.sigaaClassic,
        ),
        isTrue,
      );
      final subjectA = run.state.gradeSubjects.firstWhere(
        (s) => s.courseSectionId == _sectionA,
      );
      final subjectB = run.state.gradeSubjects.firstWhere(
        (s) => s.courseSectionId == _sectionB,
      );
      expect(subjectA.component!.officialAverage, 3);
      expect(subjectB.component!.officialAverage, 7);
      expect(run.state.gradesError, isNull);
    },
  );

  test(
    'production-shaped partial REST record with null media still prioritizes candidate',
    () async {
      final run = await _startGatedTwoCourseLoad();
      await run.completeRestAndReleasePortal(
        http.Response(
          jsonEncode([
            _productionRestRecord(
              description: 'Synthetic Course B',
              media: null,
              finalResult: null,
              units: [_unit(9)],
            ),
          ]),
          200,
        ),
      );
      await run.load;

      // Individual unit grades make this partial/useful, not empty, but it is
      // still incomplete and never attached to the section for display.
      expect(run.source.openedOrder, [_sectionB, _sectionA]);
      expect(run.state.gradeSubjects, hasLength(2));
      expect(
        run.state.gradeSubjects.every(
          (s) => s.source == GradeSource.sigaaClassic,
        ),
        isTrue,
      );
      final subjectB = run.state.gradeSubjects.firstWhere(
        (s) => s.courseSectionId == _sectionB,
      );
      expect(subjectB.component!.officialAverage, 7);
      expect(run.state.gradesError, isNull);
    },
  );

  test(
    'production-shaped complete REST record does not receive missing-grade priority',
    () async {
      final run = await _startGatedTwoCourseLoad();
      await run.completeRestAndReleasePortal(
        http.Response(
          jsonEncode([
            _productionRestRecord(
              description: 'Synthetic Course B',
              media: 9,
              finalResult: null,
              units: [_unit(9)],
            ),
          ]),
          200,
        ),
      );
      await run.load;

      expect(run.source.openedOrder, [_sectionA, _sectionB]);
      expect(run.state.gradeSubjects, hasLength(2));
      expect(
        run.state.gradeSubjects.every(
          (s) => s.source == GradeSource.sigaaClassic,
        ),
        isTrue,
      );
      expect(run.state.gradesError, isNull);
    },
  );

  test(
    'ambiguous candidate match prioritizes every candidate without attaching data',
    () async {
      final source = _GatedOrderedFixtureSource(
        portalHtml: fixture(
          'portal_three_courses.html',
        ).replaceAll('Synthetic Course C', 'Synthetic Course A'),
        coursesHtml: fixture(
          'turmas_three_current.html',
        ).replaceAll('Synthetic Course C', 'Synthetic Course A'),
        responses: _threeCourseFixtureResponses(),
        holdFirstReport: true,
      );
      final restRequested = Completer<void>();
      final restResponse = Completer<http.Response>();
      final state = await _loginWithRest(
        source: source,
        onRestRequested: () {
          if (!restRequested.isCompleted) restRequested.complete();
        },
        onGrades: () => restResponse.future,
      );

      final load = state.ensureGradesLoaded();
      await source.portalEntered.future;
      await restRequested.future;
      restResponse.complete(
        http.Response(
          jsonEncode([
            _productionRestRecord(
              description: 'Synthetic Course A',
              media: null,
              finalResult: null,
            ),
          ]),
          200,
        ),
      );
      await _drainAsync();
      source.portalRelease.complete();
      await source.firstReportEntered;
      await _flushAsync();

      expect(source.openedOrder, [_sectionA]);
      expect(
        state.gradeSubjects.where(
          (s) => s.source == GradeSource.apiProvisional,
        ),
        isEmpty,
      );
      expect(state.grades, isEmpty);

      source.releaseFirstReport();
      await load;

      // Sections A and C share the description; both are candidates and both
      // move ahead of unrelated B. No provisional grade is attached to either.
      expect(source.openedOrder, [_sectionA, _sectionC, _sectionB]);
      expect(state.gradeSubjects, hasLength(3));
      expect(
        state.gradeSubjects.every(
          (s) => s.source == GradeSource.sigaaClassic,
        ),
        isTrue,
      );
      expect(state.gradesError, isNull);
    },
  );

  test(
    'unmatched REST record does not alter scraping order',
    () async {
      final run = await _startGatedTwoCourseLoad();
      await run.completeRestAndReleasePortal(
        http.Response(
          jsonEncode([
            _productionRestRecord(
              description: 'Unrelated Course',
              media: null,
              finalResult: null,
            ),
          ]),
          200,
        ),
      );
      await run.load;

      expect(run.source.openedOrder, [_sectionA, _sectionB]);
      expect(run.state.gradeSubjects, hasLength(2));
      expect(run.state.gradesError, isNull);
    },
  );

  test('REST timeout falls back to normal scraping order', () async {
    final run = await _startGatedTwoCourseLoad();
    run.restResponse.completeError(TimeoutException('synthetic timeout'));
    await _drainAsync();
    run.source.portalRelease.complete();
    await run.load;

    expect(run.source.openedOrder, [_sectionA, _sectionB]);
    expect(run.state.gradeSubjects, hasLength(2));
    expect(
      run.state.gradeSubjects.every(
        (s) => s.source == GradeSource.sigaaClassic,
      ),
      isTrue,
    );
    expect(run.state.gradesError, isNull);
  });

  test('REST HTTP failure falls back to normal scraping order', () async {
    final run = await _startGatedTwoCourseLoad();
    await run.completeRestAndReleasePortal(
      http.Response('upstream error', 500),
    );
    await run.load;

    expect(run.source.openedOrder, [_sectionA, _sectionB]);
    expect(run.state.gradeSubjects, hasLength(2));
    expect(
      run.state.gradeSubjects.every(
        (s) => s.source == GradeSource.sigaaClassic,
      ),
      isTrue,
    );
    expect(run.state.gradesError, isNull);
  });

  test('REST parsing failure falls back to normal scraping order', () async {
    final run = await _startGatedTwoCourseLoad();
    await run.completeRestAndReleasePortal(
      http.Response('not-json', 200),
    );
    await run.load;

    expect(run.source.openedOrder, [_sectionA, _sectionB]);
    expect(run.state.gradeSubjects, hasLength(2));
    expect(
      run.state.gradeSubjects.every(
        (s) => s.source == GradeSource.sigaaClassic,
      ),
      isTrue,
    );
    expect(run.state.gradesError, isNull);
  });

  test(
    'candidate description match stays outside canonical subject state',
    () async {
      final source = _GatedReportSource()..holdNextReport();
      final restRequested = Completer<void>();
      final restResponse = Completer<http.Response>();
      final state = await _loginWithRest(
        source: source,
        onRestRequested: () {
          if (!restRequested.isCompleted) restRequested.complete();
        },
        onGrades: () => restResponse.future,
      );

      final load = state.ensureGradesLoaded();
      await restRequested.future;
      restResponse.complete(
        http.Response(
          jsonEncode([
            // Unique description matches the only section, and the record
            // looks complete. Without explicit identity it can only be a
            // presentation-only candidate association, never a canonical
            // subject row or an official average.
            _productionRestRecord(
              description: 'Synthetic Course',
              media: 9,
              finalResult: null,
              units: [_unit(9)],
            ),
          ]),
          200,
        ),
      );
      await _drainAsync();
      await source.reportEntered;
      await _flushAsync();

      expect(
        state.gradeSubjects.where(
          (s) => s.source == GradeSource.apiProvisional,
        ),
        isEmpty,
      );
      expect(state.grades, isEmpty);
      expect(state.provisionalGradeAssociations, hasLength(1));
      expect(
        state.provisionalGradeAssociations.single.candidateSectionId,
        _sectionA,
      );

      source.releaseReport();
      await load;

      expect(state.provisionalGradeAssociations, isEmpty);
      expect(state.gradeSubjects.single.courseSectionId, _sectionA);
      expect(state.gradeSubjects.single.source, GradeSource.sigaaClassic);
      expect(state.gradeSubjects.single.component!.officialAverage, 3);
      expect(state.grades.single.officialAverage, 3);
      expect(state.gradesError, isNull);
    },
  );

  test(
    'partial REST record (null media, unit grade) is usable provisional only with exact id',
    () async {
      final source = _GatedReportSource()..holdNextReport();
      final state = await _loginWithRest(
        source: source,
        onGrades: () async => http.Response(
          jsonEncode([
            _restRecord(
              idTurma: _sectionA,
              description: 'Partial API Subject',
              media: null,
              units: [_unit(7)],
            ),
          ]),
          200,
        ),
      );

      final load = state.ensureGradesLoaded();
      await source.reportEntered;
      await _waitFor(
        () => state.gradeSubjects.any((s) => s.isProvisional),
        reason: 'partial API grade to be published provisionally',
      );

      final provisional = state.gradeSubjects.single;
      expect(provisional.source, GradeSource.apiProvisional);
      expect(provisional.courseSectionId, _sectionA);
      expect(provisional.component!.officialAverage, isNull);
      expect(provisional.component!.units.single.grade, 7);

      source.releaseReport();
      await load;
      expect(state.gradeSubjects.single.source, GradeSource.sigaaClassic);
      expect(state.gradeSubjects.single.component!.officialAverage, 3);
    },
  );
}

// The Grades screen shows where an average came from: official values stay
// plain, computed values are badged, and the period card
// must state its denominator (docs/grade-calculations.md).

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:spigaa/core/contracts/classic_source.dart';
import 'package:spigaa/core/models/grade_subjects.dart';
import 'package:spigaa/data/auth_service.dart';
import 'package:spigaa/data/classic/classic.dart';
import 'package:spigaa/data/session.dart';
import 'package:spigaa/data/session_record_store.dart';
import 'package:spigaa/domain/grade_provisional.dart';
import 'package:spigaa/features/grades/grades_screen.dart';
import 'package:spigaa/features/grades/period_card.dart';
import 'package:spigaa/features/grades/subject_card.dart';
import 'package:spigaa/models.dart';
import 'package:spigaa/state/app_state.dart';
import 'package:spigaa/state/classic_credentials.dart';

import 'classic_fixtures.dart';
import 'localized_app.dart';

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

http.Client _mockClient() => MockClient((request) async {
  switch (request.url.path) {
    case '/user':
      return http.Response(
        '{"usuario":"student","nome":"Test","sobrenome":"Student",'
        '"email":"student@example.invalid"}',
        200,
      );
    case '/v1/matriculas':
      return http.Response(
        '[{"matricula":1001,"idDiscente":$_syntheticStudentId,'
        '"curso":"Sample course","ano":2026,"periodo":2}]',
        200,
      );
    case '/v1/horarios/$_syntheticStudentId':
      return http.Response('[]', 200);
    default:
      return http.Response('Unexpected Meu IFSC request', 500);
  }
});

/// A logged-in state whose SIGAA transport is the in-memory fixture source.
Future<AppState> _linkedState(ClassicHtmlSource source) async {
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

FakeClassicSource _singleCourseSource() => FakeClassicSource()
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

GradeComponent _comp(
  String name,
  num? officialAverage,
  List<GradeUnit> units, {
  num? finalResult,
}) => GradeComponent(
  description: name,
  officialAverage: officialAverage,
  finalResult: finalResult,
  year: 2026,
  term: 2,
  units: units,
);

Future<void> _pump(WidgetTester tester, List<GradeComponent> grades) async {
  final state = AppState();
  state.classicLinked = true;
  state.grades = grades;
  await pumpLocalized(tester, GradesScreen(state: state));
}

/// Minimal state that exposes a candidate-only API association to the UI.
///
/// The lifecycle tests own the real publication path. This subclass keeps the
/// widget test deterministic and focused on presentation semantics.
class _ProvisionalGradesState extends AppState {
  _ProvisionalGradesState(
    this.associations, {
    this.subjectRows = const [],
  });

  final List<ProvisionalGradeAssociation> associations;
  final List<GradeSubjectState> subjectRows;

  @override
  List<ProvisionalGradeAssociation> get provisionalGradeAssociations =>
      List<ProvisionalGradeAssociation>.unmodifiable(associations);

  @override
  List<GradeSubjectState> get gradeSubjects => List<GradeSubjectState>.unmodifiable(subjectRows);
}

void main() {
  setUpAll(() {
    SessionRecordStore.fileLockEnabled = false;
  });

  testWidgets('prompts to link SIGAA before loading grades', (tester) async {
    final state = AppState();
    await pumpLocalized(tester, GradesScreen(state: state));

    expect(
      find.text('Vincule o SIGAA para carregar suas notas.'),
      findsOneWidget,
    );
    expect(find.text('Vincular'), findsOneWidget);
  });

  testWidgets('shows per-subject progress in a snackbar while loading', (
    tester,
  ) async {
    final state = AppState();
    state.classicLinked = true;
    state.homeTabIndex = 2;
    state.grades = [
      _comp('Subject A', 2, [GradeUnit(grade: 2, assessments: const [])]),
    ];
    state.gradesLoading = true;
    state.gradesProgress = const GradesLoadProgress(
      completed: 1,
      total: 3,
      currentSubject: 'Subject B',
    );

    await pumpLocalized(tester, GradesScreen(state: state));

    expect(find.byType(SnackBar), findsOneWidget);
    expect(find.text('Carregando notas'), findsOneWidget);
    expect(find.text('Carregando notas de Subject B (2 de 3)'), findsOneWidget);

    state.gradesLoading = false;
    state.gradesProgress = null;
    state.notifyListeners();
    await tester.pumpAndSettle();

    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('adds subjects to the list as their reports arrive', (
    tester,
  ) async {
    final state = AppState();
    state.classicLinked = true;
    state.homeTabIndex = 2;
    state.grades = [
      _comp('Subject A', 2, [GradeUnit(grade: 2, assessments: const [])]),
    ];
    state.gradesLoading = true;
    state.gradesProgress = const GradesLoadProgress(completed: 1, total: 2);

    await pumpLocalized(tester, GradesScreen(state: state));
    expect(find.text('Subject A'), findsOneWidget);
    expect(find.text('Subject B'), findsNothing);

    state.grades = [
      ...state.grades,
      _comp('Subject B', 6, [GradeUnit(grade: 6, assessments: const [])]),
    ];
    state.notifyListeners();
    await tester.pumpAndSettle();

    expect(find.text('Subject A'), findsOneWidget);
    expect(find.text('Subject B'), findsOneWidget);
  });

  testWidgets('shows the period average and its denominator', (tester) async {
    await _pump(tester, [
      _comp('Subject B', null, [
        GradeUnit(grade: 10, assessments: const []),
        GradeUnit(grade: null, assessments: const []),
      ]),
      _comp('Subject A', 2, [GradeUnit(grade: 2, assessments: const [])]),
      _comp('Subject C', null, const []),
    ]);

    expect(find.text('Média do período'), findsOneWidget);
    expect(find.text('6.0'), findsOneWidget); // (10 + 2) / 2
    expect(find.text('Média de 2 de 3 disciplinas com nota'), findsOneWidget);
    expect(find.text('1 disciplina calculada'), findsOneWidget);
    expect(
      find.text(
        'SIGAA não informa carga horária por disciplina, então a média é simples '
        '(disciplinas com peso igual).',
      ),
      findsNothing,
    );
  });

  testWidgets('badges computed averages, leaves official ones plain', (
    tester,
  ) async {
    await _pump(tester, [
      _comp('Subject A', 2, [GradeUnit(grade: 2, assessments: const [])]),
      _comp('Subject B', null, [
        GradeUnit(grade: null, assessments: const []),
        GradeUnit(grade: 6, assessments: const []),
      ]),
    ]);

    expect(
      find.text('parcial (1/2)'),
      findsOneWidget,
    ); // Computed average with incomplete units.
    expect(
      find.text('2.0'),
      findsOneWidget,
    ); // SIGAA's officialAverage, unbadged
    expect(find.text('6.0'), findsOneWidget);
  });

  testWidgets('marks an average over incomplete units as parcial', (
    tester,
  ) async {
    await _pump(tester, [
      _comp('Subject B', null, [
        GradeUnit(grade: 6, assessments: const []),
        GradeUnit(grade: null, assessments: const []),
        GradeUnit(grade: null, assessments: const []),
      ]),
    ]);

    expect(find.text('parcial (1/3)'), findsOneWidget);
  });

  testWidgets('provisional API grades and period average are visibly marked', (
    tester,
  ) async {
    final component = _comp('Provisional Subject', 8, [
      GradeUnit(grade: 8, assessments: const []),
    ]);
    await pumpLocalized(
      tester,
      Scaffold(
        body: Column(
          children: [
            PeriodCard(components: [component], provisionalCount: 1),
            SubjectCard(component: component, accent: Colors.green),
            SubjectCard(
              component: _comp('Provisional Subject', 8, const []),
              accent: Colors.green,
              isProvisional: true,
            ),
          ],
        ),
      ),
    );

    expect(find.text('Provisória · API'), findsOneWidget);
    expect(find.text('Não confirmada pelo SIGAA'), findsOneWidget);
    expect(find.text('inclui notas provisórias (API)'), findsOneWidget);
  });

  testWidgets('candidate-only API grades are visibly unverified', (
    tester,
  ) async {
    final component = _comp('Synthetic Course', 8, [
      GradeUnit(grade: 8, assessments: const []),
    ]);
    final state = _ProvisionalGradesState([
      ProvisionalGradeAssociation(
        restRecordId: '501',
        candidateSectionId: 'synthetic-section',
        candidateDescription: 'Synthetic Course',
        restDescription: 'Synthetic Course',
        year: 2026,
        term: 2,
        record: RestGradeRecord(
          component: component,
          enrollmentComponentId: '501',
        ),
      ),
    ])..classicLinked = true;
    addTearDown(state.dispose);

    await pumpLocalized(tester, GradesScreen(state: state));

    expect(find.text('Synthetic Course'), findsOneWidget);
    expect(find.text('Provisória · API'), findsOneWidget);
    expect(find.text('Não confirmada pelo SIGAA'), findsOneWidget);
    expect(find.text('inclui notas provisórias (API)'), findsOneWidget);
  });

  testWidgets(
    'classic failure keeps the provisional card and exposes its failure',
    (tester) async {
      final component = _comp('Synthetic Course', 8, [
        GradeUnit(grade: 8, assessments: const []),
      ]);
      const sectionId = 'synthetic-section';
      final state = _ProvisionalGradesState(
        [
          ProvisionalGradeAssociation(
            restRecordId: '501',
            candidateSectionId: sectionId,
            candidateDescription: 'Synthetic Course',
            restDescription: 'Synthetic Course',
            year: 2026,
            term: 2,
            record: RestGradeRecord(
              component: component,
              enrollmentComponentId: '501',
            ),
          ),
        ],
        subjectRows: [
          GradeSubjectState(
            courseSectionId: sectionId,
            description: 'Synthetic Course',
            error: Exception('synthetic classic failure'),
          ),
        ],
      )..classicLinked = true;
      addTearDown(state.dispose);

      await pumpLocalized(tester, GradesScreen(state: state));

      expect(find.text('Synthetic Course'), findsNWidgets(2));
      expect(find.text('Provisória · API'), findsOneWidget);
      expect(find.text('Não confirmada pelo SIGAA'), findsOneWidget);
      expect(
        find.text('Não foi possível carregar do SIGAA. Tente novamente.'),
        findsOneWidget,
      );
      expect(find.text('Tentar novamente'), findsOneWidget);
    },
  );

  testWidgets('empty subject says so instead of showing a number', (
    tester,
  ) async {
    await _pump(tester, [_comp('Subject C', null, const [])]);

    expect(find.text('Sem notas lançadas.'), findsWidgets);
    // Both the period card and the subject card show '—' (no date at all).
    expect(find.text('—'), findsNWidgets(2));
  });

  testWidgets('weight breakdown of a unit uses SIGAA pesos', (tester) async {
    await _pump(tester, [
      _comp('Subject A', null, [
        GradeUnit(
          grade: null,
          assessments: const [
            Assessment(
              abbreviation: 'A',
              name: 'Assessment A',
              grade: 4,
              weight: 5,
            ),
            Assessment(
              abbreviation: 'B',
              name: 'Assessment B',
              grade: 10,
              weight: 5,
            ),
          ],
        ),
      ]),
    ]);

    // The per-unit breakdown only exists once the card is expanded.
    await tester.tap(find.text('Subject A'));
    await tester.pumpAndSettle();

    expect(find.text('A • peso 5'), findsOneWidget);
    expect(find.text('B • peso 5'), findsOneWidget);
    // (4*5 + 10*5) / 10 = 7
    expect(
      find.text('Média calculada: 7.0 (Σ nota×peso ÷ Σ peso)'),
      findsOneWidget,
    );
  });

  testWidgets('shows the recovery greyed out and outside the unit count', (
    tester,
  ) async {
    await _pump(tester, [
      _comp('Subject A', null, [
        GradeUnit(grade: 6, assessments: const []),
        GradeUnit(grade: 8, assessments: const []),
        GradeUnit(grade: 10, assessments: const [], isRecovery: true),
      ]),
    ]);

    // (6 + 8) / 2 = 7; the recovery is not a unit, so nothing is partial.
    expect(find.text('7.0'), findsNWidgets(2)); // subject card + period card
    expect(find.text('calculada'), findsOneWidget);
    expect(find.textContaining('parcial'), findsNothing);

    await tester.tap(find.text('Subject A'));
    await tester.pumpAndSettle();

    // The recovery keeps its own label and takes no unit number.
    expect(find.text('Unidade 1 — 6.0'), findsOneWidget);
    expect(find.text('Unidade 2 — 8.0'), findsOneWidget);
    expect(find.text('Unidade 3 — 10.0'), findsNothing);
    expect(find.text('Recuperação — 10.0'), findsOneWidget);

    final recovery = find.text('Recuperação — 10.0');
    final context = tester.element(recovery);
    expect(
      tester.widget<Text>(recovery).style?.color,
      Theme.of(context).colorScheme.onSurfaceVariant,
    );
  });

  testWidgets('"Resultado Final" replaces the computed average', (
    tester,
  ) async {
    await _pump(tester, [
      _comp('Subject A', null, [
        GradeUnit(grade: 6, assessments: const []),
        GradeUnit(grade: 8, assessments: const []),
      ], finalResult: 9),
    ]);

    // The subject shows SIGAA's own result, so it is not badged as computed,
    // while the period card still averages what the app knows: 9 and 9.
    expect(find.text('9.0'), findsNWidgets(2));
    expect(find.text('calculada'), findsNothing);
  });

  // Identity regressions: a refresh must never duplicate a subject card.
  testWidgets('a refresh after the courses load keeps one card per subject', (
    tester,
  ) async {
    final source = _singleCourseSource();
    final state = await _linkedState(source);

    // Cold start (no course list yet), then the courses screen loads it and the
    // user pulls to refresh — the sequence that used to double every card.
    await state.ensureGradesLoaded();
    await state.classicContent.ensureCourses();
    await state.refreshGrades();

    await pumpLocalized(tester, GradesScreen(state: state));

    expect(find.text('Synthetic Course'), findsOneWidget);
    expect(state.gradeSubjects, hasLength(1));
  });

  testWidgets('two sections sharing a display name render as two cards, '
      'each with its own grade', (tester) async {
    final state = await _linkedState(TwoSectionGradeSource());

    await state.ensureGradesLoaded();
    await pumpLocalized(tester, GradesScreen(state: state));

    expect(find.text('Synthetic Course'), findsNWidgets(2));
    // Section A's report shows 3.0, section B's shows 7.0.
    expect(find.text('3.0'), findsOneWidget);
    expect(find.text('7.0'), findsOneWidget);
    expect(state.gradeSubjects, hasLength(2));
  });

  testWidgets(
    'ambiguous descriptions never associate a grade with an arbitrary section',
    (tester) async {
      final state = await _linkedState(TwoSectionGradeSource());
      await state.ensureGradesLoaded();
      expect(state.gradeSubjects, hasLength(2));

      // Replace the aggregated list with DISTINCT instances that only share the
      // display name, in the opposite order (a reload can legitimately deliver
      // new instances). Neither object identity nor a unique description can
      // associate them, so the UI must keep each subject's own component and
      // deterministic order instead of pairing a grade with the first
      // same-named row it finds.
      state.grades = [
        _comp('Synthetic Course', 7, const []),
        _comp('Synthetic Course', 3, const []),
      ];

      await pumpLocalized(tester, GradesScreen(state: state));

      expect(find.text('Synthetic Course'), findsNWidgets(2));
      // Each section shows its own official average, exactly once.
      expect(find.text('3.0'), findsOneWidget);
      expect(find.text('7.0'), findsOneWidget);
      // Deterministic subject order (A then B), not an arbitrary reassignment.
      expect(
        tester.getTopLeft(find.text('3.0')).dy,
        lessThan(tester.getTopLeft(find.text('7.0')).dy),
      );
    },
  );
}

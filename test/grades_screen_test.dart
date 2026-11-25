// The Grades screen shows where an average came from: official values stay
// plain, computed values are badged, and the period card
// must state its denominator (docs/grade-calculations.md).

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:student_portal/models.dart';
import 'package:student_portal/state/app_state.dart';
import 'package:student_portal/features/grades/grades_screen.dart';

import 'localized_app.dart';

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

void main() {
  testWidgets('prompts to link classic SIGAA before loading grades', (
    tester,
  ) async {
    final state = AppState();
    await pumpLocalized(tester, GradesScreen(state: state));

    expect(
      find.text('Vincule o SIGAA clássico para carregar suas notas.'),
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
}

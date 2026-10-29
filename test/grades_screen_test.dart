// The Grades screen shows where an average came from: official values stay
// plain, computed values are badged, and the period card
// must state its denominator (docs/grade-calculations.md).

import 'package:flutter_test/flutter_test.dart';

import 'package:student_portal/models.dart';
import 'package:student_portal/state/app_state.dart';
import 'package:student_portal/features/grades/grades_screen.dart';

import 'localized_app.dart';

GradeComponent _comp(
  String name,
  num? officialAverage,
  List<GradeUnit> units,
) => GradeComponent(
  description: name,
  officialAverage: officialAverage,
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
}

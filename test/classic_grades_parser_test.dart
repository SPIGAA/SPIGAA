import 'package:flutter_test/flutter_test.dart';

import 'package:spigaa/data/classic/classic.dart';
import 'package:spigaa/models.dart';

import 'classic_fixtures.dart';

GradeComponent _parseFixture(String name) => parseCourseGrades(
  parseDocument(fixture(name)),
  description: 'Synthetic Course',
  courseHeader: '2026/2',
  periodText: '2026/2',
);

String _minimalReport({
  required String groupHeaders,
  required String subHeaders,
  required String valueCells,
  String hidden = '',
}) =>
    '''
<!DOCTYPE html>
<html lang="pt_BR">
<body>
  <div id="relatorio">
    <h3>TEST999 - Synthetic Course - 2026/2</h3>
    <table class="tabelaRelatorio">
      <thead>
        <tr>
          <th rowspan="2">Matrícula</th>
          <th rowspan="2">Nome</th>
          $groupHeaders
        </tr>
        <tr>
          <th></th>
          <th></th>
          $subHeaders
        </tr>
      </thead>
      <tbody>
        <tr>
          <td>0000</td>
          <td>Estudante</td>
          $valueCells
        </tr>
      </tbody>
    </table>
    $hidden
  </div>
</body>
</html>
''';

GradeComponent _parseMinimal({
  required String groupHeaders,
  required String subHeaders,
  required String valueCells,
  String hidden = '',
}) => parseCourseGrades(
  parseDocument(
    _minimalReport(
      groupHeaders: groupHeaders,
      subHeaders: subHeaders,
      valueCells: valueCells,
      hidden: hidden,
    ),
  ),
  description: 'Synthetic Course',
  courseHeader: '2026/2',
  periodText: '2026/2',
);

void main() {
  group('classic grade report unit metadata', () {
    test(
      'parses a multi-column unit with missing tipoUnid from subheaders',
      () {
        final component = _parseFixture(
          'grades_multi_unit_missing_type.html',
        );

        expect(component.units, hasLength(3));
        final first = component.units[0];
        expect(first.grade, 8);
        expect(first.isRecovery, isFalse);
        expect(first.assessments, hasLength(2));
        expect(first.assessments[0].grade, 0);
        expect(first.assessments[0].abbreviation, 'AT1');
        expect(first.assessments[0].name, 'Avaliação teórica 1');
        expect(first.assessments[0].weight, 10);
        expect(first.assessments[1].grade, 9);
        expect(first.assessments[1].abbreviation, 'AT2');
        expect(first.assessments[1].name, 'Avaliação teórica 2');
        expect(first.assessments[1].weight, 20);

        // A second group with a different layout and explicit arithmetic type.
        final second = component.units[1];
        expect(second.grade, 7);
        expect(second.assessments.single.grade, 7);
        expect(second.assessments.single.abbreviation, 'AP1');
        expect(second.assessments.single.name, 'Atividade prática');
        expect(second.assessments.single.weight, isNull);

        expect(component.units[2].isRecovery, isTrue);
        expect(component.units[2].grade, 8);
        expect(component.officialAverage, 7);
        expect(component.finalResult, 7);
      },
    );

    test(
      'parses a multi-column unit with unrecognized tipoUnid without losing '
      'assessments or treating the first grade as the unit average',
      () {
        final component = _parseFixture(
          'grades_multi_unit_unknown_type.html',
        );

        expect(component.units, hasLength(1));
        final unit = component.units.single;
        expect(unit.grade, 8);
        expect(unit.assessments.map((a) => a.grade), [0, 9, 10, 10]);
        expect(
          unit.assessments.map((a) => a.abbreviation),
          ['AT1', 'AT2', 'Q1', 'Q2'],
        );
        expect(
          unit.assessments.map((a) => a.name),
          [
            'Avaliação teórica 1',
            'Avaliação teórica 2',
            'Questionário 1',
            'Questionário 2',
          ],
        );
        expect(unit.assessments.map((a) => a.weight), [10, 70, 10, 10]);
        expect(component.officialAverage, 8);
      },
    );

    test('preserves assessments in every later multi-column unit', () {
      final component = _parseFixture('grades_late_assessment_units.html');

      expect(
        component.units.where((u) => !u.isRecovery).map((u) => u.grade),
        [6, 10, 8, 9],
      );
      expect(
        component.units.where((u) => !u.isRecovery).map((u) => u.assessments.length),
        [1, 1, 1, 2],
      );

      final third = component.units[2];
      expect(third.assessments.single.grade, 8);
      expect(third.assessments.single.abbreviation, 'AE3');
      expect(third.assessments.single.weight, 1);

      final fourth = component.units[3];
      expect(fourth.grade, 9); // Aggregate column, not the first evaluation.
      expect(fourth.assessments.map((a) => a.grade), [8, 10]);
      expect(fourth.assessments.map((a) => a.abbreviation), ['AE4', 'AE5']);
      expect(fourth.assessments.map((a) => a.weight), [1, 1]);

      expect(component.units[4].isRecovery, isTrue);
      expect(component.units[4].grade, 7);
      expect(component.officialAverage, 8);
      expect(component.finalResult, 8);
    });

    test('keeps explicitly average-only units unchanged', () {
      final component = _parseFixture('grades_average_only.html');

      expect(component.units.map((u) => u.grade), [7, 9, 8]);
      expect(component.units.map((u) => u.isRecovery), [false, false, true]);
      expect(
        component.units.every((u) => u.assessments.isEmpty),
        isTrue,
      );
      expect(component.officialAverage, 8);
      expect(component.finalResult, 8);
    });

    test('remains compatible with existing grouped report fixtures', () {
      final grouped = _parseFixture('grades.html');
      expect(grouped.units, hasLength(1));
      expect(grouped.units.single.grade, 3);
      expect(grouped.units.single.assessments.map((a) => a.grade), [2, 4]);
      expect(grouped.units.single.assessments.map((a) => a.abbreviation), [
        'P1',
        'RL',
      ]);
      expect(grouped.units.single.assessments.map((a) => a.weight), [2, 1]);
      expect(grouped.officialAverage, 3);

      final recovery = _parseFixture('grades_recovery.html');
      expect(recovery.units.map((u) => u.grade), [4, 7, 8]);
      expect(recovery.units.map((u) => u.isRecovery), [false, false, true]);
      expect(recovery.units[0].assessments.single.grade, 3);
      expect(recovery.units[0].assessments.single.weight, 2);
      expect(recovery.units[1].assessments.single.grade, 6);
      expect(recovery.units[1].assessments.single.weight, isNull);
      expect(recovery.officialAverage, 5);
      expect(recovery.finalResult, 9);
    });

    test('average-only units still work when tipoUnid is absent', () {
      final component = _parseMinimal(
        groupHeaders:
            '<th rowspan="2">1ª Unidade</th>'
            '<th rowspan="2">Média Final</th>',
        subHeaders:
            '<th id="unid">Média da unidade</th>'
            '<th id="unid">Média Final</th>',
        valueCells: '<td>7,0</td><td>7,0</td>',
      );

      expect(component.units.single.grade, 7);
      expect(component.units.single.assessments, isEmpty);
      expect(component.officialAverage, 7);
    });
  });

  group('malformed or contradictory column metadata', () {
    Matcher throwsFormatError() => throwsA(isA<ClassicFormatException>());

    test('rejects a multi-column evaluation header with no id', () {
      expect(
        () => _parseMinimal(
          groupHeaders: '<th colspan="2">1ª Unidade</th>',
          subHeaders:
              '<th id="aval_601">Avaliação 1</th>'
              '<th>Média da unidade</th>',
          valueCells: '<td>5,0</td><td>6,0</td>',
        ),
        throwsFormatError(),
      );
    });

    test('rejects a multi-column evaluation header with an unknown id', () {
      expect(
        () => _parseMinimal(
          groupHeaders: '<th colspan="2">1ª Unidade</th>',
          subHeaders:
              '<th id="aval_601">Avaliação 1</th>'
              '<th id="not_a_valid_header">Média da unidade</th>',
          valueCells: '<td>5,0</td><td>6,0</td>',
        ),
        throwsFormatError(),
      );
    });

    test('rejects an empty evaluation id', () {
      expect(
        () => _parseMinimal(
          groupHeaders: '<th colspan="2">1ª Unidade</th>',
          subHeaders:
              '<th id="aval_">Avaliação 1</th>'
              '<th id="unid">Média da unidade</th>',
          valueCells: '<td>5,0</td><td>6,0</td>',
        ),
        throwsFormatError(),
      );
    });

    test('rejects a multi-column unit with no aggregate column', () {
      expect(
        () => _parseMinimal(
          groupHeaders: '<th colspan="2">1ª Unidade</th>',
          subHeaders:
              '<th id="aval_601">Avaliação 1</th>'
              '<th id="aval_602">Avaliação 2</th>',
          valueCells: '<td>5,0</td><td>6,0</td>',
        ),
        throwsFormatError(),
      );
    });

    test('rejects a multi-column unit with duplicate aggregate columns', () {
      expect(
        () => _parseMinimal(
          groupHeaders: '<th colspan="2">1ª Unidade</th>',
          subHeaders:
              '<th id="unid">Média 1</th>'
              '<th id="unid">Média 2</th>',
          valueCells: '<td>5,0</td><td>6,0</td>',
        ),
        throwsFormatError(),
      );
    });

    test('rejects a scalar column whose subheader is an evaluation', () {
      expect(
        () => _parseMinimal(
          groupHeaders: '<th rowspan="2">1ª Unidade</th>',
          subHeaders: '<th id="aval_701">Avaliação 1</th>',
          valueCells: '<td>6,0</td>',
        ),
        throwsFormatError(),
      );
    });

    test('rejects an invalid colspan', () {
      expect(
        () => _parseMinimal(
          groupHeaders: '<th colspan="many">1ª Unidade</th>',
          subHeaders: '<th id="unid">Média da unidade</th>',
          valueCells: '<td>6,0</td>',
        ),
        throwsFormatError(),
      );
    });

    test('rejects a row with fewer cells than headers', () {
      expect(
        () => _parseMinimal(
          groupHeaders: '<th colspan="2">1ª Unidade</th>',
          subHeaders:
              '<th id="aval_601">Avaliação 1</th>'
              '<th id="unid">Média da unidade</th>',
          valueCells: '<td>6,0</td>',
        ),
        throwsFormatError(),
      );
    });
  });
}

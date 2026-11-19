import 'package:flutter_test/flutter_test.dart';

import 'package:student_portal/domain/grades_calc.dart';
import 'package:student_portal/models.dart';

Assessment _av(String abbreviation, num? grade, num? weight) => Assessment(
  abbreviation: abbreviation,
  name: abbreviation,
  grade: grade,
  weight: weight,
);

/// Synthetic examples only; never use captured student grade data in tests.
void main() {
  group('grade rounding (.5 up, below .5 down)', () {
    test('rounds .5 and above up', () {
      expect(roundGrade(9.5), 10);
      expect(roundGrade(5.8), 6);
      expect(roundGrade(0.5), 1);
      expect(roundGrade(9.9), 10);
    });

    test('rounds below .5 down', () {
      expect(roundGrade(5.4), 5);
      expect(roundGrade(0.49), 0);
      expect(roundGrade(9.49), 9);
    });

    test('leaves whole numbers alone', () {
      expect(roundGrade(2), 2);
      expect(roundGrade(6), 6);
      expect(roundGrade(10), 10);
      expect(roundGrade(0), 0);
    });

    test('is not fooled by binary noise at the boundary', () {
      // 6.5 can arrive as 6.499999999999999 in IEEE-754; it must still round up.
      expect(roundGrade(6.5), 7);
      expect(roundGrade(19 / 3 * 0.5 + 6.5 - 19 / 3 * 0.5), 7);
    });
  });

  group('weightedUnitGrade — synthetic examples', () {
    test('weighted example: 8/10 + 8/10 + 8/5 + 8/5 + 2/70 -> 3.8 -> 4', () {
      final grade = weightedUnitGrade([
        _av('A', 8, 10),
        _av('B', 8, 10),
        _av('C', 8, 5),
        _av('D', 8, 5),
        _av('E', 2, 70),
      ]);
      expect(grade, 4); // 380/100 = 3.8
    });

    test('half rounds up: 8/1 + 9/1 -> 8.5 -> 9', () {
      final grade = weightedUnitGrade([_av('A', 8, 1), _av('B', 9, 1)]);
      expect(grade, 9); // 17/2 = 8.5
    });

    test('single evaluation: 4/5 -> 4', () {
      expect(weightedUnitGrade([_av('A', 4, 5)]), 4);
    });

    test('whole-number example: 7/1 -> 7', () {
      expect(weightedUnitGrade([_av('A', 7, 1)]), 7);
    });

    test('peso changes the result', () {
      // Unweighted mean is 6.8 -> 7; weighted mean is 3.8 -> 4.
      final unweighted = (8 + 8 + 8 + 8 + 2) / 5;
      expect(roundGrade(unweighted), 7);
      expect(
        weightedUnitGrade([
          _av('A', 8, 10),
          _av('B', 8, 10),
          _av('C', 8, 5),
          _av('D', 8, 5),
          _av('E', 2, 70),
        ]),
        4,
      );
    });
  });

  group('weightedUnitGrade — edge cases', () {
    test('skips evaluations without a grade', () {
      expect(weightedUnitGrade([_av('A1', 10, 1), _av('A2', null, 1)]), 10);
    });

    test('missing peso counts as equal weight', () {
      expect(weightedUnitGrade([_av('A1', 10, null), _av('A2', 6, null)]), 8);
    });

    test('null when nothing is graded', () {
      expect(weightedUnitGrade([_av('A1', null, 1)]), isNull);
      expect(weightedUnitGrade(const []), isNull);
    });

    test('null when every peso is zero', () {
      expect(weightedUnitGrade([_av('A1', 10, 0)]), isNull);
    });
  });

  group('subjectAverage', () {
    test('prefers SIGAA media when present', () {
      final c = GradeComponent(
        description: 'X',
        officialAverage: 7,
        finalResult: null,
        year: 2026,
        term: 2,
        units: [GradeUnit(grade: 3, assessments: const [])],
      );
      final avg = subjectAverage(c)!;
      expect(avg.value, 7);
      expect(avg.official, isTrue);
      expect(avg.partial, isFalse);
    });

    test('computes from units when media is null', () {
      final c = GradeComponent(
        description: 'X',
        officialAverage: null,
        finalResult: null,
        year: 2026,
        term: 2,
        units: [
          GradeUnit(grade: 6, assessments: const []),
          GradeUnit(grade: 8, assessments: const []),
        ],
      );
      final avg = subjectAverage(c)!;
      expect(avg.value, 7);
      expect(avg.official, isFalse);
      expect(avg.gradedUnits, 2);
      expect(avg.totalUnits, 2);
      expect(avg.partial, isFalse);
    });

    test('marks an interim figure as partial', () {
      final c = GradeComponent(
        description: 'X',
        officialAverage: null,
        finalResult: null,
        year: 2026,
        term: 2,
        units: [
          GradeUnit(grade: 10, assessments: const []),
          GradeUnit(grade: null, assessments: const []),
          GradeUnit(grade: null, assessments: const []),
          GradeUnit(grade: null, assessments: const []),
        ],
      );
      final avg = subjectAverage(c)!;
      expect(avg.value, 10);
      expect(avg.partial, isTrue);
      expect(avg.gradedUnits, 1);
      expect(avg.totalUnits, 4);
    });

    test('subject with no grades at all -> null', () {
      final c = GradeComponent(
        description: 'Synthetic subject without grades',
        officialAverage: null,
        finalResult: null,
        year: 2026,
        term: 2,
        units: const [],
      );
      expect(subjectAverage(c), isNull);
    });

    test('"Resultado Final" replaces the average the app would compute', () {
      final c = GradeComponent(
        description: 'X',
        officialAverage: null,
        finalResult: 9,
        year: 2026,
        term: 2,
        units: [
          GradeUnit(grade: 4, assessments: const []),
          GradeUnit(grade: 6, assessments: const []),
        ],
      );
      final avg = subjectAverage(c)!;
      expect(avg.value, 9);
      expect(avg.official, isTrue); // SIGAA's value, not our computation
      expect(avg.partial, isFalse);
    });

    test('"Resultado Final" wins over the official media', () {
      final c = GradeComponent(
        description: 'X',
        officialAverage: 5,
        finalResult: 9,
        year: 2026,
        term: 2,
        units: [GradeUnit(grade: 5, assessments: const [])],
      );
      expect(subjectAverage(c)!.value, 9);
    });

    test('a recovery unit is listed but never counted', () {
      final c = GradeComponent(
        description: 'X',
        officialAverage: null,
        finalResult: null,
        year: 2026,
        term: 2,
        units: [
          GradeUnit(grade: 4, assessments: const []),
          GradeUnit(grade: 6, assessments: const []),
          GradeUnit(grade: 10, assessments: const [], isRecovery: true),
        ],
      );
      final avg = subjectAverage(c)!;
      expect(avg.value, 5); // (4 + 6) / 2 — the recovery has no vote
      expect(avg.gradedUnits, 2);
      expect(avg.totalUnits, 2);
      expect(avg.partial, isFalse);
    });

    test('a recovery without a grade does not make the figure partial', () {
      final c = GradeComponent(
        description: 'X',
        officialAverage: null,
        finalResult: null,
        year: 2026,
        term: 2,
        units: [
          GradeUnit(grade: 10, assessments: const []),
          GradeUnit(grade: 10, assessments: const []),
          GradeUnit(grade: null, assessments: const [], isRecovery: true),
        ],
      );
      final avg = subjectAverage(c)!;
      expect(avg.value, 10);
      expect(avg.partial, isFalse);
      expect(avg.totalUnits, 2);
    });

    test('a subject holding only a recovery has no average', () {
      final c = GradeComponent(
        description: 'X',
        officialAverage: null,
        finalResult: null,
        year: 2026,
        term: 2,
        units: [GradeUnit(grade: 10, assessments: const [], isRecovery: true)],
      );
      expect(subjectAverage(c), isNull);
    });
  });

  group('periodAverage', () {
    GradeComponent comp(String name, num? officialAverage, List<num?> units) =>
        GradeComponent(
          description: name,
          officialAverage: officialAverage,
          finalResult: null,
          year: 2026,
          term: 2,
          units: units
              .map((u) => GradeUnit(grade: u, assessments: const []))
              .toList(),
        );

    test('excludes subjects with no grades (agreed scope)', () {
      final pa = periodAverage([
        comp('Synthetic subject A', null, [10]),
        comp('Synthetic subject B', null, const []),
        comp('Synthetic subject C', 2, [2]),
        comp('Synthetic subject D', null, const []),
      ]);
      expect(pa.mean, 6); // (10 + 2) / 2, empty subjects do not count
      expect(pa.gradedSubjects, 2);
      expect(pa.totalSubjects, 4);
    });

    test('plain mean: no credit hours are exposed to weight by', () {
      final pa = periodAverage([
        comp('A', 10, const []),
        comp('B', 4, const []),
        comp('C', 6, const []),
      ]);
      expect(pa.mean, closeTo(6.6667, 0.001));
      expect(pa.officialSubjects, 3);
    });

    test('null mean when nothing is graded', () {
      final pa = periodAverage([
        comp('A', null, const []),
        comp('B', null, const []),
      ]);
      expect(pa.mean, isNull);
      expect(pa.gradedSubjects, 0);
      expect(pa.totalSubjects, 2);
    });

    test('empty list is safe', () {
      final pa = periodAverage(const []);
      expect(pa.mean, isNull);
      expect(pa.totalSubjects, 0);
    });
  });
}

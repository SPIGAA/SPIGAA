/// Grade maths based on SIGAA's grade report and documented at
/// docs/grade-calculations.md.
///
/// Pure Dart on purpose: no Flutter imports, so `tool/` scripts can reuse it.
library;

import 'package:spigaa/models.dart';

/// SIGAA stores every grade as an integer: a fractional part >= 0.5 rounds
/// up, < 0.5 rounds down.
///
/// Verified with synthetic examples covering weighted averages and half-up
/// rounding; no captured student results are embedded here.
num roundGrade(num value) {
  // Pre-round to 6 decimals so binary noise (an exact 6.5 arriving as
  // 6.499999999999999) cannot flip a .5 boundary.
  final v = (value * 1e6).round() / 1e6;
  return (v + 0.5).floor();
}

/// Weighted mean of a unit's evaluations using SIGAA's `weight`, rounded per
/// [roundGrade].
///
/// Evaluations without a grade are skipped; a missing `weight` counts as 1
/// (equal weight) rather than silently dropping the grade. Returns null when
/// nothing has a grade or every weight is zero.
num? weightedUnitGrade(List<Assessment> assessments) {
  var weighted = 0.0;
  var totalWeight = 0.0;
  for (final a in assessments) {
    final grade = a.grade;
    if (grade == null) continue;
    final weight = a.weight ?? 1;
    weighted += grade * weight;
    totalWeight += weight;
  }
  if (totalWeight == 0) return null;
  return roundGrade(weighted / totalWeight);
}

/// The grade of one unit: SIGAA's own value when it has one, otherwise the
/// weighted mean of its evaluations.
num? unitGrade(GradeUnit unit) =>
    unit.grade ?? weightedUnitGrade(unit.assessments);

/// A subject average, tagged with where it came from.
class SubjectAverage {
  const SubjectAverage({
    required this.value,
    required this.official,
    required this.gradedUnits,
    required this.totalUnits,
  });

  /// The average itself, already rounded per [roundGrade].
  final num value;

  /// True when SIGAA supplied the value — its `finalResult` or its
  /// `officialAverage`; false when the app computed it from units.
  final bool official;

  final int gradedUnits;
  final int totalUnits;

  /// Computed before every unit has a grade — an interim figure, not a final
  /// one.
  bool get partial => !official && gradedUnits < totalUnits;
}

/// Average for one subject.
///
/// Prefers SIGAA's `finalResult` ("Resultado Final"), then its
/// `officialAverage` ("Média Final"); when neither exists (grades not
/// released) it averages the units that do have a grade. Recovery units are
/// listed but never counted, so they never reach this average. Returns null
/// when the subject has no grades at all — such subjects are excluded from
/// the period average.
SubjectAverage? subjectAverage(GradeComponent component) {
  // "Recuperação" is reference material: no slot in the count, no vote in
  // the average.
  final counted = component.units.where((u) => !u.isRecovery);
  final graded = counted.where((u) => unitGrade(u) != null).length;
  final total = counted.length;

  final finalResult = component.finalResult;
  if (finalResult != null) {
    return SubjectAverage(
      value: finalResult,
      official: true,
      gradedUnits: graded,
      totalUnits: total,
    );
  }

  final officialAverage = component.officialAverage;
  if (officialAverage != null) {
    return SubjectAverage(
      value: officialAverage,
      official: true,
      gradedUnits: graded,
      totalUnits: total,
    );
  }

  final grades = counted
      .map(unitGrade)
      .whereType<num>()
      .toList(growable: false);
  if (grades.isEmpty) return null;
  return SubjectAverage(
    value: roundGrade(grades.reduce((a, b) => a + b) / grades.length),
    official: false,
    gradedUnits: grades.length,
    totalUnits: total,
  );
}

/// The period-wide average across subjects.
class PeriodAverage {
  const PeriodAverage({
    required this.mean,
    required this.gradedSubjects,
    required this.totalSubjects,
    required this.officialSubjects,
  });

  /// Unrounded equal-weight mean of the subject averages; null when no
  /// subject has any grade.
  ///
  /// The SIGAA grade report exposes no credit hours, so subjects cannot be
  /// weighted against each other — this is a plain mean.
  final num? mean;

  /// Subjects that contribute to [mean].
  final int gradedSubjects;

  /// Every enrolled subject, including the ones with no grades yet.
  final int totalSubjects;

  /// How many of [gradedSubjects] report a SIGAA value — their `finalResult` or
  /// `officialAverage` — rather than our computation.
  final int officialSubjects;
}

/// Period average over the subjects that have at least one grade.
PeriodAverage periodAverage(List<GradeComponent> components) {
  final averages = components
      .map(subjectAverage)
      .whereType<SubjectAverage>()
      .toList();
  if (averages.isEmpty) {
    return PeriodAverage(
      mean: null,
      gradedSubjects: 0,
      totalSubjects: components.length,
      officialSubjects: 0,
    );
  }
  final mean =
      averages.fold<num>(0, (sum, a) => sum + a.value) / averages.length;
  return PeriodAverage(
    mean: mean,
    gradedSubjects: averages.length,
    totalSubjects: components.length,
    officialSubjects: averages.where((a) => a.official).length,
  );
}

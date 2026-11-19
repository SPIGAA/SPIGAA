/// Grades collected from SIGAA's classic "Ver Notas" pages.
library;

class Assessment {
  const Assessment({
    required this.abbreviation,
    required this.name,
    required this.grade,
    required this.weight,
  });

  final String abbreviation;
  final String name;
  final num? grade;
  final num? weight;

  factory Assessment.fromJson(Map<String, dynamic> json) => Assessment(
    abbreviation: json['abreviacao'] as String? ?? '',
    name: json['denominacao'] as String? ?? '',
    grade: json['nota'] as num?,
    weight: json['peso'] as num?,
  );
}

class GradeUnit {
  const GradeUnit({
    required this.grade,
    required this.assessments,
    this.isRecovery = false,
  });

  final num? grade;
  final List<Assessment> assessments;

  /// True for the classic report's "Recuperação" column: shown for reference
  /// but never counted as a unit and never included in an average.
  ///
  /// Only the classic report marks it; the `/v1/notas` JSON does not expose
  /// it, so [GradeUnit.fromJson] always produces a regular unit.
  final bool isRecovery;

  factory GradeUnit.fromJson(Map<String, dynamic> json) => GradeUnit(
    grade: json['nota'] as num?,
    assessments: (json['avaliacaoUnidades'] as List? ?? [])
        .map((e) => Assessment.fromJson(e as Map<String, dynamic>))
        .toList(),
  );
}

class GradeComponent {
  const GradeComponent({
    required this.description,
    required this.officialAverage,
    required this.finalResult,
    required this.year,
    required this.term,
    required this.units,
  });

  final String description;
  final num? officialAverage;

  /// The classic report's "Resultado Final" column, when that column exists.
  ///
  /// It replaces the average the app would otherwise show, and is never a
  /// unit of its own. The `/v1/notas` JSON does not publish it, so
  /// [GradeComponent.fromJson] leaves it null.
  final num? finalResult;

  final int year;
  final int term;
  final List<GradeUnit> units;

  factory GradeComponent.fromJson(Map<String, dynamic> json) => GradeComponent(
    description: json['componenteDescricao'] as String? ?? '',
    officialAverage: json['media'] as num?,
    finalResult: json['resultadoFinal'] as num?,
    year: json['ano'] as int? ?? 0,
    term: json['periodo'] as int? ?? 0,
    units: (json['notasUnidade'] as List? ?? [])
        .map((e) => GradeUnit.fromJson(e as Map<String, dynamic>))
        .toList(),
  );
}

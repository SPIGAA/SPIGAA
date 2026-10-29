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
  const GradeUnit({required this.grade, required this.assessments});

  final num? grade;
  final List<Assessment> assessments;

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
    required this.year,
    required this.term,
    required this.units,
  });

  final String description;
  final num? officialAverage;
  final int year;
  final int term;
  final List<GradeUnit> units;

  factory GradeComponent.fromJson(Map<String, dynamic> json) => GradeComponent(
    description: json['componenteDescricao'] as String? ?? '',
    officialAverage: json['media'] as num?,
    year: json['ano'] as int? ?? 0,
    term: json['periodo'] as int? ?? 0,
    units: (json['notasUnidade'] as List? ?? [])
        .map((e) => GradeUnit.fromJson(e as Map<String, dynamic>))
        .toList(),
  );
}

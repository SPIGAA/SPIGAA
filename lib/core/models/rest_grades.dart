/// Grade records returned by the meu IFSC REST API (`GET /v1/notas`).
///
/// The REST payload is an *accelerating* source only: the classic SIGAA Web
/// scraper stays authoritative. Records are kept together with the only
/// identifiers the payload exposes so callers can decide safely whether a
/// record can be attached to a SIGAA `courseSectionId` (`idTurma`).
///
/// Pure Dart (no Flutter imports).
library;

import 'package:spigaa/core/models/grades.dart';

/// How much grade information a REST record actually carries.
///
/// This is a completeness classification only; it never proves the record
/// belongs to a particular SIGAA section.
enum RestGradeAvailability {
  /// No summary, unit, or assessment grade value is present.
  none,

  /// Some grade values are present, but the REST payload is incomplete
  /// (for example `media` is null while individual grades exist, or an average
  /// exists without per-unit/assessment grades).
  partial,

  /// Both a summary grade (`media`/`resultadoFinal`) and at least one unit or
  /// assessment grade are present. Classic SIGAA still verifies this record.
  apparentlyComplete,
}

class RestGradeRecord {
  const RestGradeRecord({
    required this.component,
    this.enrollmentComponentId,
    this.explicitSectionId,
  });

  final GradeComponent component;

  /// REST's `idMatriculaComponente`. It identifies an enrollment component,
  /// not a SIGAA class section; never treat it as `courseSectionId`.
  final String? enrollmentComponentId;

  /// Exact SIGAA section id when the payload explicitly publishes one
  /// (`idTurma` or `courseSectionId`). Null when the payload has no section
  /// identity, in which case the record stays unmapped.
  final String? explicitSectionId;

  factory RestGradeRecord.fromJson(Map<String, dynamic> json) {
    return RestGradeRecord(
      component: GradeComponent.fromJson(json),
      enrollmentComponentId: _stringId(json['idMatriculaComponente']),
      explicitSectionId: _stringId(json['idTurma']) ?? _stringId(json['courseSectionId']),
    );
  }

  bool get _hasUnitOrAssessmentGrade {
    for (final unit in component.units) {
      if (unit.grade != null) return true;
      for (final assessment in unit.assessments) {
        if (assessment.grade != null) return true;
      }
    }
    return false;
  }

  bool get _hasSummaryGrade => component.officialAverage != null || component.finalResult != null;

  /// Completeness of this record's grade values. Individual unit/assessment
  /// grades count as useful even when `media` is null; they are partial data,
  /// not an empty record.
  RestGradeAvailability get availability {
    final hasSummary = _hasSummaryGrade;
    final hasUnitGrades = _hasUnitOrAssessmentGrade;
    if (!hasSummary && !hasUnitGrades) return RestGradeAvailability.none;
    if (hasSummary && hasUnitGrades) {
      return RestGradeAvailability.apparentlyComplete;
    }
    return RestGradeAvailability.partial;
  }

  /// Whether any grade value (average, final result, unit or assessment) is
  /// present. An empty REST record must never be shown as "no grades".
  bool get hasUsableGrades => availability != RestGradeAvailability.none;

  /// Whether grade data is missing/incomplete and matching sections should be
  /// scraped earlier. Null/empty API values are incomplete, never proof that
  /// the student has no grades.
  bool get needsClassicPriority => availability != RestGradeAvailability.apparentlyComplete;

  /// Builds the component used for a provisional presentation.
  ///
  /// A new instance is created so classic results can replace it without
  /// mutating the parsed REST record. This method carries no section identity:
  /// exact and candidate-only callers keep their identity/provenance in their
  /// respective state models.
  GradeComponent toProvisionalComponent({
    required String fallbackDescription,
  }) {
    final c = component;
    final description = c.description.trim().isEmpty ? fallbackDescription : c.description;
    return GradeComponent(
      description: description,
      officialAverage: c.officialAverage,
      finalResult: c.finalResult,
      year: c.year,
      term: c.term,
      units: List<GradeUnit>.unmodifiable(c.units),
    );
  }

  static String? _stringId(Object? value) {
    if (value == null) return null;
    final text = value is String ? value.trim() : '$value';
    return text.isEmpty ? null : text;
  }
}

/// Models for scheduling classic SIGAA grade scraping from REST metadata.
///
/// The section metadata is also reused by the separate candidate-only
/// provisional presentation. It never establishes course identity or
/// authorizes attaching REST grades to a verified subject. Exact display
/// mapping stays in `lib/domain/grade_identity.dart`.
///
/// Pure Dart (no Flutter imports).
library;

import 'package:spigaa/core/models/rest_grades.dart';

/// Metadata available for one current SIGAA section during scheduling.
class GradeScrapeSection {
  const GradeScrapeSection({
    required this.courseSectionId,
    required this.description,
    this.courseCode,
    this.year,
    this.term,
  });

  final String courseSectionId;

  /// SIGAA listing description; matching input only, never subject identity.
  final String description;

  /// SIGAA listing course code when present. The REST grades payload does not
  /// publish a course code today, so matching does not rely on this field.
  final String? courseCode;

  /// Academic year/term parsed from the SIGAA listing's period row when
  /// available.
  final int? year;
  final int? term;
}

/// Candidate sections suggested by a REST record's descriptive metadata.
///
/// [candidateSectionIds] is deliberately not a verified identity mapping:
/// every matching candidate is included, even when the match is ambiguous.
class GradeScrapePriorityHint {
  const GradeScrapePriorityHint({
    required this.record,
    required this.candidateSectionIds,
  });

  final RestGradeRecord record;
  final List<String> candidateSectionIds;

  /// True when the API record has missing or incomplete grade values.
  bool get needsPriority => record.needsClassicPriority;
}

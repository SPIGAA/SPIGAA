/// Candidate-based ordering for classic SIGAA grade scraping.
///
/// This is intentionally weaker than [mapRestGradesToSections]: descriptive
/// metadata only orders work. It never claims course identity, never creates a
/// provisional grade row, and never attaches REST grades to a section.
///
/// Pure Dart (no Flutter imports).
library;

import 'package:spigaa/core/models/grade_scrape_priority.dart';
import 'package:spigaa/core/models/rest_grades.dart';
import 'package:spigaa/domain/grade_identity.dart';
import 'package:spigaa/domain/grade_subject_name.dart';

/// Normalizes a course description for candidate matching only.
///
/// Uses the shared subject-name normalization (case folding, accent folding,
/// punctuation and whitespace), so scrape scheduling and the provisional
/// display agree on what "the same name" means.
String normalizeGradeDescription(String value) =>
    normalizeGradeSubjectName(value);

bool _periodCompatible(RestGradeRecord record, GradeScrapeSection section) {
  final recordYear = record.component.year;
  final recordTerm = record.component.term;
  final sectionYear = section.year;
  final sectionTerm = section.term;
  if (recordYear <= 0 || recordTerm <= 0 || sectionYear == null || sectionTerm == null) {
    // Missing period metadata on either side cannot exclude a description
    // candidate; it only weakens the scheduling signal, never identity.
    return true;
  }
  return recordYear == sectionYear && recordTerm == sectionTerm;
}

/// Finds every SIGAA section candidate for each REST record using normalized
/// description and, when present on both sides, academic year/term.
///
/// Every matching section is returned. Ambiguous matches are never narrowed
/// to one arbitrary course. Unmatched records (and empty descriptions) produce
/// a hint with no candidate ids.
List<GradeScrapePriorityHint> matchRestGradesToScrapeCandidates({
  required List<RestGradeRecord> records,
  required List<GradeScrapeSection> sections,
}) {
  return [
    for (final record in records)
      GradeScrapePriorityHint(
        record: record,
        candidateSectionIds: List<String>.unmodifiable([
          for (final section in sections)
            if (normalizeGradeDescription(section.description) ==
                    normalizeGradeDescription(record.component.description) &&
                _periodCompatible(record, section))
              section.courseSectionId,
        ]),
      ),
  ];
}

/// Orders current sections so classic scraping opens sections associated with
/// incomplete/missing REST grade data first, then all remaining sections.
///
/// Priority comes from:
/// - an exact-mapped REST record that is incomplete/missing grade values;
/// - candidate hints from incomplete/missing REST records (all candidates).
///
/// A subject with no REST record at all is not assumed to be missing a grade,
/// so it stays in its normal position. Sections with apparently complete REST
/// grades are still scraped later by classic SIGAA to verify/reconcile them.
List<String> prioritizeClassicSections({
  required List<GradeScrapeSection> sections,
  required MappedApiGrades mapped,
  required List<GradeScrapePriorityHint> hints,
}) {
  final orderedIds = <String>[];
  final knownIds = <String>{};
  for (final section in sections) {
    if (knownIds.add(section.courseSectionId)) {
      orderedIds.add(section.courseSectionId);
    }
  }

  final priorityIds = <String>{};
  for (final sectionId in orderedIds) {
    final record = mapped.bySectionId[sectionId];
    if (record != null && record.needsClassicPriority) {
      priorityIds.add(sectionId);
    }
  }
  for (final hint in hints) {
    if (!hint.needsPriority) continue;
    for (final candidateId in hint.candidateSectionIds) {
      if (knownIds.contains(candidateId)) priorityIds.add(candidateId);
    }
  }

  final prioritized = <String>[];
  final deferred = <String>[];
  for (final sectionId in orderedIds) {
    if (priorityIds.contains(sectionId)) {
      prioritized.add(sectionId);
    } else {
      deferred.add(sectionId);
    }
  }
  return [...prioritized, ...deferred];
}

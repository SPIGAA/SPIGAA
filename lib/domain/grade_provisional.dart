/// Conservative, presentation-only association between a Meu IFSC REST grade
/// record and a classic SIGAA section.
///
/// This is **not** an identity mapping. The REST payload publishes no SIGAA
/// section id (`docs/research/api-grade-section-identity-investigation.md`),
/// so a record can only be *provisionally* placed under a section whose
/// display name matches uniquely on both sides. Such an association is never
/// verified, never persisted, and never used to attach grades to a verified
/// subject: the classic SIGAA scrape stays authoritative and replaces it as
/// soon as the real report arrives.
///
/// Pure Dart (no Flutter imports).
library;

import 'package:spigaa/core/models/grade_scrape_priority.dart';
import 'package:spigaa/core/models/rest_grades.dart';
import 'package:spigaa/domain/grade_subject_name.dart';

/// Provenance of a provisional association.
///
/// There is exactly one status today: the value came from the Meu IFSC REST
/// API and has not been confirmed by classic SIGAA.
enum ProvisionalGradeStatus {
  /// REST API value awaiting classic SIGAA verification.
  apiUnverified,
}

/// One provisional placement of a REST grade record under a SIGAA section.
///
/// The REST record identifier and the candidate section reference are kept
/// apart on purpose: [restRecordId] is REST's `idMatriculaComponente` (never a
/// section id) and [candidateSectionId] is only the section the record is
/// *provisionally* shown under.
class ProvisionalGradeAssociation {
  const ProvisionalGradeAssociation({
    required this.restRecordId,
    required this.candidateSectionId,
    required this.candidateDescription,
    required this.restDescription,
    required this.year,
    required this.term,
    required this.record,
  });

  /// REST's `idMatriculaComponente`, kept for provenance only.
  ///
  /// It is an opaque enrollment-component identifier and is never equal to,
  /// or interchangeable with, a SIGAA `idTurma`.
  final String? restRecordId;

  /// The SIGAA section this record is provisionally shown under.
  ///
  /// This is a **candidate** reference produced by name matching. It never
  /// passes through the exact identity resolver
  /// (`lib/domain/grade_identity.dart`).
  final String candidateSectionId;

  /// The classic listing description of [candidateSectionId].
  final String candidateDescription;

  /// The REST description exactly as the API returned it.
  final String restDescription;

  /// Academic year of the REST record (0 when the API did not publish one).
  final int year;

  /// Academic term of the REST record (0 when the API did not publish one).
  final int term;

  /// The REST record itself, with its grade data.
  final RestGradeRecord record;

  /// Always [ProvisionalGradeStatus.apiUnverified].
  ProvisionalGradeStatus get status => ProvisionalGradeStatus.apiUnverified;
}

/// Matches REST grade records to classic sections for provisional display.
///
/// Acceptance rules (all must hold):
/// - the display names are equal after normalization (Unicode, case, accents,
///   punctuation and whitespace);
/// - the normalized name is unique among the REST records *and* among the
///   classic sections, so no record is associated with several sections and no
///   section is associated with several records;
/// - the academic year and term are compatible whenever both sides publish
///   them.
///
/// Grades, assessment values, course codes, identifier resemblance and list
/// order never influence the result: only the name and the period do.
/// Anything ambiguous, duplicated or unmatched stays unmatched.
List<ProvisionalGradeAssociation> matchRestGradesToProvisionalCandidates({
  required List<RestGradeRecord> records,
  required List<GradeScrapeSection> sections,
}) {
  final eligibleRecords = _uniqueRestRecords(records);
  final claimedSections = _sectionsClaimedByExplicitId(records);
  final eligibleSections = _uniqueClassicSections(
    sections,
  ).where((section) => !claimedSections.contains(section.courseSectionId)).toList();

  final restByName = <String, List<RestGradeRecord>>{};
  for (final record in eligibleRecords) {
    final name = normalizeGradeSubjectName(record.component.description);
    if (name.isEmpty) continue;
    restByName.putIfAbsent(name, () => []).add(record);
  }

  final sectionsByName = <String, List<GradeScrapeSection>>{};
  for (final section in eligibleSections) {
    final name = normalizeGradeSubjectName(section.description);
    if (name.isEmpty) continue;
    sectionsByName.putIfAbsent(name, () => []).add(section);
  }

  final usedRecords = <RestGradeRecord>{};
  final usedSections = <String>{};
  final associations = <ProvisionalGradeAssociation>[];
  // Iterate classic sections so the provisional cards follow the complete
  // classic subject order. This affects presentation only; matching itself
  // never uses order to break a tie.
  for (final entry in sectionsByName.entries) {
    final sectionCandidates = entry.value;
    // Several classic sections share the description: no unique subject.
    if (sectionCandidates.length != 1) continue;
    final recordCandidates = restByName[entry.key];
    // No candidate, or several REST records share the description.
    if (recordCandidates == null || recordCandidates.length != 1) continue;

    final record = recordCandidates.single;
    final section = sectionCandidates.single;
    if (usedRecords.contains(record)) continue;
    if (usedSections.contains(section.courseSectionId)) continue;
    if (!provisionalPeriodCompatible(record, section)) continue;

    usedRecords.add(record);
    usedSections.add(section.courseSectionId);
    associations.add(
      ProvisionalGradeAssociation(
        restRecordId: record.enrollmentComponentId,
        candidateSectionId: section.courseSectionId,
        candidateDescription: section.description,
        restDescription: record.component.description,
        year: record.component.year,
        term: record.component.term,
        record: record,
      ),
    );
  }
  return List<ProvisionalGradeAssociation>.unmodifiable(associations);
}

/// Keeps only REST records eligible for candidate-only association.
///
/// - Records that explicitly publish a section id belong to the strict
///   identity gate (`lib/domain/grade_identity.dart`); they never fall back to
///   a name candidate, even when that id is unknown or ambiguous.
/// - A duplicate opaque enrollment-component id is ambiguous provenance, so
///   every record carrying it stays unmatched even when its display name would
///   otherwise be unique.
/// - Records with no usable grade value are never presented as provisional
///   grades (they must not look like confirmed "no grades").
List<RestGradeRecord> _uniqueRestRecords(List<RestGradeRecord> records) {
  final counts = <String, int>{};
  for (final record in records) {
    final id = record.enrollmentComponentId;
    if (id == null) continue;
    counts[id] = (counts[id] ?? 0) + 1;
  }
  return [
    for (final record in records)
      if (record.explicitSectionId == null &&
          record.hasUsableGrades &&
          (record.enrollmentComponentId == null || counts[record.enrollmentComponentId] == 1))
        record,
  ];
}

/// Classic section ids explicitly claimed by REST records.
///
/// Even when such a record has no usable grades (or is ambiguous), its exact
/// section identity owns that section; a name candidate from another record
/// must not attach provisional grades there.
Set<String> _sectionsClaimedByExplicitId(List<RestGradeRecord> records) {
  final claimed = <String>{};
  for (final record in records) {
    final id = record.explicitSectionId?.trim();
    if (id != null && id.isNotEmpty) claimed.add(id);
  }
  return claimed;
}

/// Keeps only classic sections whose `courseSectionId` is unique.
///
/// The classic list is expected to contain one row per section. If it does
/// not, no candidate may be inferred from that broken identity list.
List<GradeScrapeSection> _uniqueClassicSections(
  List<GradeScrapeSection> sections,
) {
  final counts = <String, int>{};
  for (final section in sections) {
    counts[section.courseSectionId] = (counts[section.courseSectionId] ?? 0) + 1;
  }
  return [
    for (final section in sections)
      if (counts[section.courseSectionId] == 1) section,
  ];
}

/// Whether the REST record and the classic section can belong to the same
/// academic period.
///
/// A missing year or term on either side cannot exclude a candidate; it only
/// weakens the check. Two different known periods never match.
bool provisionalPeriodCompatible(
  RestGradeRecord record,
  GradeScrapeSection section,
) {
  final recordYear = record.component.year;
  final recordTerm = record.component.term;
  final sectionYear = section.year;
  final sectionTerm = section.term;
  if (recordYear > 0 && sectionYear != null && recordYear != sectionYear) {
    return false;
  }
  if (recordTerm > 0 && sectionTerm != null && recordTerm != sectionTerm) {
    return false;
  }
  return true;
}

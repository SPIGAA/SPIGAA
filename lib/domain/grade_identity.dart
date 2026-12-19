/// Safe association between REST grade records and SIGAA course sections.
///
/// A REST `idMatriculaComponente` is not a SIGAA `idTurma` (`courseSectionId`).
/// Association is only made from explicit section identity evidence; display
/// names, course codes, year and term are never used to guess a section.
///
/// Pure Dart (no Flutter imports).
library;

import 'package:spigaa/core/models/classic.dart';
import 'package:spigaa/core/models/rest_grades.dart';

/// Resolves a REST record to an exact SIGAA `courseSectionId`, or null when
/// no exact identity evidence is available.
typedef GradeSectionIdResolver = String? Function(RestGradeRecord record);

/// Production resolver: only the explicit SIGAA section id published on the
/// record (`idTurma`/`courseSectionId`) is accepted.
String? defaultGradeSectionIdResolver(RestGradeRecord record) {
  final id = record.explicitSectionId;
  if (id == null) return null;
  final trimmed = id.trim();
  return trimmed.isEmpty ? null : trimmed;
}

/// Mapping outcome for one API grades fetch.
class MappedApiGrades {
  const MappedApiGrades({required this.bySectionId, required this.unmapped});

  /// Verified section id -> REST record. Only ids present in the current
  /// SIGAA section list with a single unambiguous record are included.
  final Map<String, RestGradeRecord> bySectionId;

  /// Records that could not be safely attached to a section.
  final List<RestGradeRecord> unmapped;
}

/// Maps [records] onto the current SIGAA [sections] using [resolver].
///
/// Safety rules:
/// - a resolved id must exist in the current section list;
/// - two records claiming the same section are ambiguous and stay unmapped;
/// - a record with no exact id stays unmapped (never matched by name).
MappedApiGrades mapRestGradesToSections({
  required List<RestGradeRecord> records,
  required List<CourseSection> sections,
  GradeSectionIdResolver? resolver,
}) {
  final resolve = resolver ?? defaultGradeSectionIdResolver;
  final uniqueSectionIds = <String>{};
  final sectionCounts = <String, int>{};
  for (final section in sections) {
    sectionCounts[section.courseSectionId] =
        (sectionCounts[section.courseSectionId] ?? 0) + 1;
  }
  for (final entry in sectionCounts.entries) {
    if (entry.value == 1) uniqueSectionIds.add(entry.key);
  }

  final candidates = <String, List<RestGradeRecord>>{};
  final unmapped = <RestGradeRecord>[];
  for (final record in records) {
    final resolved = resolve(record)?.trim();
    if (resolved == null ||
        resolved.isEmpty ||
        !uniqueSectionIds.contains(resolved)) {
      unmapped.add(record);
      continue;
    }
    candidates.putIfAbsent(resolved, () => []).add(record);
  }

  final bySectionId = <String, RestGradeRecord>{};
  for (final entry in candidates.entries) {
    if (entry.value.length != 1) {
      unmapped.addAll(entry.value);
      continue;
    }
    bySectionId[entry.key] = entry.value.single;
  }
  return MappedApiGrades(
    bySectionId: Map<String, RestGradeRecord>.unmodifiable(bySectionId),
    unmapped: List<RestGradeRecord>.unmodifiable(unmapped),
  );
}

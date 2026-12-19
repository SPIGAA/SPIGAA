/// Per-subject grade state for the recovery & retry UI.
///
/// Pure Dart (no Flutter imports) so it can be unit tested without a widget tree.
library;

import 'package:spigaa/core/models/grades.dart';

/// Where a subject's currently displayed grade came from.
enum GradeSource {
  /// Authoritative grade parsed from SIGAA's classic "Ver Notas" report.
  sigaaClassic,

  /// Preliminary grade from the meu IFSC REST API attached through an
  /// explicitly published, exact section id. Never presented as a verified
  /// SIGAA grade.
  ///
  /// Name-matched candidate associations do not use this enum: they remain in
  /// the separate provisional-association state and never enter a canonical
  /// [GradeSubjectState].
  apiProvisional,
}

/// Sentinel meaning "keep the current value" in [GradeSubjectState.copyWith]
/// and in `AppState`'s subject-state updates: omitting the argument keeps the
/// current value, passing `null` removes it.
const Object keepGradeSubjectValue = Object();

/// State of a single subject's grade load.
class GradeSubjectState {
  const GradeSubjectState({
    required this.courseSectionId,
    required this.description,
    this.component,
    this.error,
    this.source,
    this.retrying = false,
    this.retryAttempt = 0,
  });

  /// Unique id for this course section (SIGAA's `idTurma`).
  final String courseSectionId;

  /// Human-readable subject name.
  final String description;

  /// Successful grade component, if loaded.
  final GradeComponent? component;

  /// Failure cause, if the subject failed to load.
  final Object? error;

  /// Provenance of [component]: classic SIGAA or provisional REST API.
  final GradeSource? source;

  /// Whether a per-subject retry is currently in flight.
  final bool retrying;

  /// Attempt number of the in-flight retry, when [retrying] is true.
  final int retryAttempt;

  /// Whether the visible grade is provisional REST data awaiting verification.
  bool get isProvisional => source == GradeSource.apiProvisional && component != null;

  /// Whether this subject has a successful grade.
  bool get hasGrade => component != null;

  /// Whether this subject has a failure.
  bool get hasError => error != null;

  /// Creates a copy with the given fields replaced.
  ///
  /// `component`, `error`, and `source` use a sentinel so a caller can CLEAR
  /// them: omitting the argument keeps the current value, passing `null`
  /// removes it.
  GradeSubjectState copyWith({
    Object? component = keepGradeSubjectValue,
    Object? error = keepGradeSubjectValue,
    Object? source = keepGradeSubjectValue,
    bool? retrying,
    int? retryAttempt,
    String? description,
  }) {
    return GradeSubjectState(
      courseSectionId: courseSectionId,
      description: description ?? this.description,
      component: identical(component, keepGradeSubjectValue)
          ? this.component
          : component as GradeComponent?,
      error: identical(error, keepGradeSubjectValue) ? this.error : error,
      source: identical(source, keepGradeSubjectValue) ? this.source : source as GradeSource?,
      retrying: retrying ?? this.retrying,
      retryAttempt: retryAttempt ?? this.retryAttempt,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is GradeSubjectState &&
          runtimeType == other.runtimeType &&
          courseSectionId == other.courseSectionId &&
          description == other.description &&
          component == other.component &&
          error == other.error &&
          source == other.source &&
          retrying == other.retrying &&
          retryAttempt == other.retryAttempt;

  @override
  int get hashCode => Object.hash(
    courseSectionId,
    description,
    component,
    error,
    source,
    retrying,
    retryAttempt,
  );

  @override
  String toString() =>
      'GradeSubjectState(courseSectionId: $courseSectionId, '
      'description: $description, source: ${source?.name}, '
      'hasGrade: $hasGrade, hasError: $hasError, '
      'retrying: $retrying, retryAttempt: $retryAttempt)';
}

/// Collapses [rows] to exactly one entry per `courseSectionId`.
///
/// `courseSectionId` is the only identity: `description` is presentation data
/// and is never used as a key, so two sections that legitimately share a name
/// stay two independent rows.
///
/// [activeRetries] is the authoritative set of subjects with a retry actually
/// in flight. A row keeps `retrying` true only while its id is in that set, so
/// a finished operation never leaves a stale spinner behind, and an id that
/// belongs to another active operation keeps its retry state. When no retry is
/// active, `retryAttempt` is reset to 0 (the existing lifecycle semantics).
///
/// Merging two rows of the same subject keeps everything a user could see:
/// the component and the error are independent fields, so a grade is never
/// replaced by an error and an error is never dropped while it is meaningful.
/// Rows with no component, no error and no active retry are pure status residue
/// (they were never rendered) and are discarded.
List<GradeSubjectState> reconcileGradeSubjectRows(
  Iterable<GradeSubjectState> rows, {
  required Set<String> activeRetries,
}) {
  final order = <String>[];
  final byId = <String, GradeSubjectState>{};
  for (final row in rows) {
    final existing = byId[row.courseSectionId];
    if (existing == null) {
      byId[row.courseSectionId] = row;
      order.add(row.courseSectionId);
    } else {
      byId[row.courseSectionId] = _mergeGradeSubjectRows(existing, row);
    }
  }

  final reconciled = <GradeSubjectState>[];
  for (final id in order) {
    final row = byId[id]!;
    final retrying = activeRetries.contains(id);
    final normalized = row.copyWith(
      retrying: retrying,
      retryAttempt: retrying ? row.retryAttempt : 0,
    );
    if (normalized.component == null && normalized.error == null && !normalized.retrying) {
      continue;
    }
    reconciled.add(normalized);
  }
  return reconciled;
}

/// Merges two rows of the same subject (same `courseSectionId`).
///
/// `retrying` here is provisional; [reconcileGradeSubjectRows] normalizes it
/// against the authoritative in-flight set.
GradeSubjectState _mergeGradeSubjectRows(
  GradeSubjectState a,
  GradeSubjectState b,
) {
  final retryAttempt = a.retryAttempt > b.retryAttempt ? a.retryAttempt : b.retryAttempt;
  final component = a.component ?? b.component;
  final source = a.component != null ? a.source : b.source;
  return a.copyWith(
    description: _displayDescription(a, b),
    component: component,
    error: a.error ?? b.error,
    source: source,
    retrying: a.retrying || b.retrying,
    retryAttempt: retryAttempt,
  );
}

/// Picks the display name to keep when merging rows: prefer a real subject name
/// over a placeholder that only repeats the id. Presentation only.
String _displayDescription(GradeSubjectState a, GradeSubjectState b) {
  final aIsPlaceholder = a.description.isEmpty || a.description == a.courseSectionId;
  final bIsPlaceholder = b.description.isEmpty || b.description == b.courseSectionId;
  if (aIsPlaceholder && !bIsPlaceholder) return b.description;
  return a.description;
}

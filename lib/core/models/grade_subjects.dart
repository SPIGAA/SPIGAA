/// Per-subject grade state for the recovery & retry UI.
///
/// Pure Dart (no Flutter imports) so it can be unit tested without a widget tree.
library;

import 'grades.dart';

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

  /// Whether a retry for this subject is currently in flight.
  final bool retrying;

  /// Current retry attempt number (0 = not retrying, 1 = first retry, etc.).
  final int retryAttempt;

  /// Creates a copy with the given fields replaced.
  ///
  /// `component` and `error` use a sentinel so a caller can CLEAR them:
  /// omitting the argument keeps the current value, passing `null` removes it.
  /// (A plain `??` would make "clear the error" impossible.)
  GradeSubjectState copyWith({
    Object? component = keepGradeSubjectValue,
    Object? error = keepGradeSubjectValue,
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
      retrying: retrying ?? this.retrying,
      retryAttempt: retryAttempt ?? this.retryAttempt,
    );
  }

  /// Whether this subject has a successful grade.
  bool get hasGrade => component != null;

  /// Whether this subject has a failure.
  bool get hasError => error != null;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is GradeSubjectState &&
          runtimeType == other.runtimeType &&
          courseSectionId == other.courseSectionId &&
          description == other.description &&
          component == other.component &&
          error == other.error &&
          retrying == other.retrying &&
          retryAttempt == other.retryAttempt;

  @override
  int get hashCode => Object.hash(
    courseSectionId,
    description,
    component,
    error,
    retrying,
    retryAttempt,
  );

  @override
  String toString() =>
      'GradeSubjectState(courseSectionId: $courseSectionId, '
      'description: $description, hasGrade: $hasGrade, hasError: $hasError, '
      'retrying: $retrying, retryAttempt: $retryAttempt)';
}

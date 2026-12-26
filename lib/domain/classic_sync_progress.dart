/// Typed progress of a classic SIGAA cache refresh.
///
/// The same progress sequence feeds the Flutter UI and the Android
/// foreground-service notification; there is no separate notification-only
/// stage tracker. Progress never carries credentials, course names, grades or
/// student identifiers.
library;

enum ClassicSyncProgressStage {
  /// Opening the transport/session and validating the linked account.
  preparing,

  /// Loading the current course sections from SIGAA.
  loadingCourses,

  /// Loading per-subject grades.
  loadingGrades,

  /// Loading the academic summary.
  loadingSummary,

  /// Loading the student portal news.
  loadingNews,

  /// Loading portal activities.
  loadingActivities,

  /// Recording the sync summary and finishing the cached snapshot.
  finalizing,
}

class ClassicSyncProgress {
  const ClassicSyncProgress({
    required this.stage,
    this.completed,
    this.total,
  });

  const ClassicSyncProgress.preparing()
    : stage = ClassicSyncProgressStage.preparing,
      completed = null,
      total = null;

  const ClassicSyncProgress.stage(this.stage)
    : completed = null,
      total = null;

  final ClassicSyncProgressStage stage;

  /// Completed units of work for stages that can report a reliable total.
  final int? completed;

  /// Total units of work when a reliable total is known.
  final int? total;

  /// Whether a reliable total exists for a determinate progress bar.
  bool get isDeterminate {
    final total = this.total;
    final completed = this.completed;
    return total != null && total > 0 && completed != null;
  }

  /// Progress fraction in `0..1`, or null when progress is indeterminate.
  double? get fraction {
    if (!isDeterminate) return null;
    final total = this.total!;
    return (completed! / total).clamp(0.0, 1.0).toDouble();
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ClassicSyncProgress &&
          other.stage == stage &&
          other.completed == completed &&
          other.total == total;

  @override
  int get hashCode => Object.hash(stage, completed, total);

  @override
  String toString() => 'ClassicSyncProgress(${stage.name}, $completed/$total)';
}

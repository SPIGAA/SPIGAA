/// Grade failure classification and retry policy for SIGAA grade loading.
///
/// Pure Dart (no Flutter imports) so it can be unit tested without a WebView.
library;

import 'dart:async';

import 'package:spigaa/core/contracts/classic_exceptions.dart';

/// Kind of failure when loading a single subject's grades.
enum ClassicGradeFailureKind {
  /// Transient transport hiccup (timeout, network blip) -> bounded retry.
  transient,

  /// Session expired ([ClassicNeedsRelinkException]) -> session recovery, no retry.
  sessionExpired,

  /// Wrong course ([ClassicWrongCourseException]) -> existing fresh-listing
  /// recovery inside [_gradeReportForTarget] only; no additional retry here.
  wrongCourse,

  /// Parse/format error ([ClassicFormatException] and subtypes except the two
  /// above) -> permanent, no retry.
  format,

  /// JSF/ViewState rejected the request — recoverable by refreshing the JSF state.
  /// The retry uses a refreshed class-listing form (same mechanism as wrong-course
  /// recovery). Bounded by the same retry policy as [transient].
  jsfState,

  /// Anything else -> permanent, no retry.
  unknown,
}

/// Failure record for a single subject's grade load.
class ClassicGradeFailure {
  const ClassicGradeFailure({
    required this.kind,
    required this.error,
    required this.courseSectionId,
    required this.description,
    required this.attempts,
    this.cancelled = false,
  });

  final ClassicGradeFailureKind kind;
  final Object error;
  final String courseSectionId;
  final String description;
  final int attempts;
  final bool cancelled; // stopped because the session was invalidated
}

/// Stage of a per-subject retry attempt.
enum GradeRetryStage {
  /// Attempt is about to start (transient/jsfState failure, retry will follow).
  scheduled,

  /// Attempt has started (no failure yet).
  started,

  /// Attempt completed successfully.
  succeeded,

  /// Attempt failed permanently (no more retries allowed by policy/classification).
  failed,

  /// Retry budget exhausted — the subject failed transiently/jsfState but all retries were used.
  exhausted,

  /// Batch cancelled because the operation was superseded (stale).
  cancelled,
}

/// Event emitted during a subject's retry lifecycle.
class GradeSubjectRetryEvent {
  const GradeSubjectRetryEvent({
    required this.stage,
    required this.courseSectionId,
    required this.description,
    required this.attempt,
    this.kind, // null for started/succeeded/cancelled; set for scheduled/failed/exhausted
  });

  final GradeRetryStage stage;

  /// SIGAA's `idTurma` — the only identity of the subject.
  final String courseSectionId;

  /// Human-readable subject name. Presentation only, never an identity.
  final String description;

  final int attempt;
  final ClassicGradeFailureKind? kind;
}

/// Retry policy for transient grade load failures.
class ClassicGradeRetryPolicy {
  const ClassicGradeRetryPolicy({
    this.maxRetries = 2,
    this.backoff = const [Duration(seconds: 2), Duration(seconds: 8)],
    this.delay,
  });

  /// Extra attempts per subject (beyond the first attempt).
  /// e.g. maxRetries = 2 means up to 3 total attempts (1 initial + 2 retries).
  final int maxRetries;

  /// Wait before retry n (1-based for retries, so retry #1 uses backoff[0]).
  /// If fewer entries than maxRetries, the last entry is reused.
  final List<Duration> backoff;

  /// Injectable delay for tests. When null, uses [Future.delayed].
  final Future<void> Function(Duration)? delay;

  /// Whether the given attempt number (1-based, where 1 is the FIRST attempt)
  /// may be retried. Returns true if attempt <= maxRetries + 1.
  /// So with maxRetries = 2, attempts 1, 2, 3 are allowed (3 total).
  bool allowsRetry(int attempt) => attempt <= maxRetries + 1;

  /// Backoff duration to wait BEFORE the given attempt number (1-based).
  /// attempt = 1 -> no wait (initial attempt)
  /// attempt = 2 -> wait backoff[0] (first retry)
  /// attempt = 3 -> wait backoff[1] (second retry), etc.
  Duration backoffFor(int attempt) {
    if (attempt <= 1) return Duration.zero;
    final retryIndex = attempt - 2; // 0-based index into backoff
    if (backoff.isEmpty) return Duration.zero;
    return backoff[retryIndex.clamp(0, backoff.length - 1)];
  }

  /// Waits the appropriate backoff before the given attempt.
  /// Uses [delay] if provided (for tests), otherwise [Future.delayed].
  Future<void> waitBefore(
    int attempt, {
    Future<void> Function(Duration)? delay,
  }) async {
    final backoff = backoffFor(attempt);
    if (backoff > Duration.zero) {
      if (delay != null) {
        await delay(backoff);
      } else if (this.delay != null) {
        await this.delay!(backoff);
      } else {
        await Future<void>.delayed(backoff);
      }
    }
  }
}

/// Exception thrown when a grade operation is stale (superseded by a newer one).
/// This is NOT a session expiry — it means the caller should discard this result.
class ClassicStaleGradeOperationException extends ClassicException {
  const ClassicStaleGradeOperationException()
    : super('Grade operation superseded by newer load');
}

/// Classifies a failure into a [ClassicGradeFailureKind].
///
/// Never logs the error payload.
///
/// Classification rules:
/// - [ClassicNeedsRelinkException] -> sessionExpired (session recovery, no retry)
/// - [ClassicWrongCourseException] -> wrongCourse (existing fresh-listing retry only)
/// - [ClassicFormatException] mentioning JSF ViewState (case-insensitive:
///   'viewstate', 'view state', 'javax.faces') -> jsfState (retryable, refresh target)
/// - [ClassicFormatException] (other) -> format (permanent)
/// - [ClassicTimeoutException] -> transient (bounded retry)
/// - [ClassicException] -> transient (in-page transport failure), EXCEPT when the
///   message mentions captcha/challenge/turnstile -> unknown (permanent, human required)
/// - [ClassicStaleGradeOperationException] -> unknown (permanent, operation superseded)
/// - Anything else -> unknown (permanent)
ClassicGradeFailureKind classifyClassicGradeFailure(Object error) {
  if (error is ClassicNeedsRelinkException) {
    return ClassicGradeFailureKind.sessionExpired;
  }
  if (error is ClassicWrongCourseException) {
    return ClassicGradeFailureKind.wrongCourse;
  }
  if (error is ClassicFormatException) {
    // ClassicSubmenuAbsentException is a ClassicFormatException but is handled
    // separately (returns null from _gradeReportForTarget, not thrown).
    // Check for JSF/ViewState related errors first.
    final message = error.message.toLowerCase();
    if (message.contains('viewstate') ||
        message.contains('view state') ||
        message.contains('javax.faces')) {
      return ClassicGradeFailureKind.jsfState;
    }
    return ClassicGradeFailureKind.format;
  }
  if (error is ClassicTimeoutException) {
    return ClassicGradeFailureKind.transient;
  }
  if (error is ClassicStaleGradeOperationException) {
    return ClassicGradeFailureKind.unknown;
  }
  if (error is ClassicException) {
    // In-page transport failures are transient and deserve a retry.
    // Captcha/challenge/Turnstile requires human intervention — permanent.
    final message = error.message.toLowerCase();
    if (message.contains('captcha') ||
        message.contains('challenge') ||
        message.contains('turnstile')) {
      return ClassicGradeFailureKind.unknown;
    }
    return ClassicGradeFailureKind.transient;
  }
  // Anything else (dart:core Exception, String, etc.) -> permanent.
  return ClassicGradeFailureKind.unknown;
}

/// Checks if a failure kind is retryable (transient or jsfState).
bool isRetryableFailureKind(ClassicGradeFailureKind kind) =>
    kind == ClassicGradeFailureKind.transient ||
    kind == ClassicGradeFailureKind.jsfState;

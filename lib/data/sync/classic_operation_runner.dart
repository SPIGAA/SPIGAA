/// Narrow, widget-facing wrapper around [ClassicOperationQueue].
///
/// The queue decides *who* may run; this wrapper adapts it to what a screen
/// needs:
///
/// - a refused operation (session transition, poisoned transport) never
///   throws and never publishes — the screen keeps whatever it showed;
/// - a stale operation (a disposed screen, a changed session) never
///   publishes either, and a screen disposed while its operation was still
///   queued does not issue its request at all.
///
/// The wrapper owns no serialization of its own: it always runs through the
/// queue it was built with, so there is exactly one serializer per SIGAA
/// WebView.
library;

import '../logging.dart';
import 'classic_operation_queue.dart';

/// Outcome of one logical operation.
class ClassicOperationOutcome<T> {
  /// The operation ran and produced [value].
  const ClassicOperationOutcome.value(this.value) : skipped = false;

  /// The operation did not run and must not publish anything.
  const ClassicOperationOutcome.skipped()
      : value = null,
        skipped = true;

  /// The value the operation produced; null when it was skipped.
  final T? value;

  /// Whether the operation was refused or became stale.
  final bool skipped;
}

/// Runs logical SIGAA operations under one shared [ClassicOperationQueue].
class ClassicOperationRunner {
  /// Creates a runner for [queue].
  const ClassicOperationRunner(this.queue);

  /// The queue that serializes the logical operations.
  final ClassicOperationQueue queue;

  /// Runs [body] as one logical operation.
  ///
  /// The operation starts as soon as the permit is free. `isStale` is the
  /// caller's own guard (a disposed screen, a changed session); the queue
  /// adds its own cancellation on top of it.
  ///
  /// The result is [ClassicOperationOutcome.skipped] when the operation was
  /// refused (session transition, poisoned transport) or when it became stale
  /// before it could publish. A refused operation never throws; a failing
  /// operation still propagates its error to the caller.
  Future<ClassicOperationOutcome<T>> run<T>({
    required String label,
    ClassicOperationPriority priority = ClassicOperationPriority.user,
    bool Function()? isStale,
    required Future<T> Function(ClassicOperationToken token) body,
  }) async {
    try {
      final result = await queue.run<_Outcome<T>>(
        label: label,
        priority: priority,
        isStale: isStale,
        body: (token) async {
          // A screen disposed while its operation was still queued must not
          // issue the request at all.
          if (token.isStale) return _Skipped<T>();
          final value = await body(token);
          // The queue (or the caller) may have invalidated the operation while
          // it was running: its result must not be published.
          if (token.isStale) return _Skipped<T>();
          return _Value<T>(value);
        },
      );
      if (result is _Skipped<T>) {
        return ClassicOperationOutcome<T>.skipped();
      }
      return ClassicOperationOutcome<T>.value((result as _Value<T>).value);
    } on ClassicOperationRejected catch (error) {
      appLog('classic operation "$label" refused (${error.runtimeType})');
      return ClassicOperationOutcome<T>.skipped();
    } on ClassicOperationUnhealthy {
      appLog('classic operation "$label" skipped, transport unhealthy');
      return ClassicOperationOutcome<T>.skipped();
    }
  }

  /// Runs [body] and returns its value, or null when it was skipped.
  ///
  /// Use it when the caller can live without the result (a detail sheet, a
  /// preview) and does not need to tell "skipped" from "no data".
  Future<T?> valueOrNull<T>({
    required String label,
    ClassicOperationPriority priority = ClassicOperationPriority.user,
    bool Function()? isStale,
    required Future<T> Function(ClassicOperationToken token) body,
  }) async {
    final outcome = await run<T>(
      label: label,
      priority: priority,
      isStale: isStale,
      body: body,
    );
    return outcome.value;
  }
}

/// What the queued body produced.
sealed class _Outcome<T> {
  const _Outcome();
}

/// The body ran and produced a value.
final class _Value<T> extends _Outcome<T> {
  const _Value(this.value);

  /// The produced value.
  final T value;
}

/// The body did not run, or its result must not be published.
final class _Skipped<T> extends _Outcome<T> {
  const _Skipped();
}

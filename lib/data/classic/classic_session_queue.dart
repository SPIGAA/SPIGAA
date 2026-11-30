/// Session-wide coordinator for stateful classic-SIGAA scraping.
///
/// The WebView transport already serializes *individual* requests. That is not
/// enough: SIGAA keeps a mutable "current class" in its server-side session,
/// so two logical workflows can corrupt each other between their requests.
/// This coordinator serializes whole workflows instead, with explicit
/// ownership tokens so nested calls reuse the owner without re-locking.
///
/// Pure Dart: no Flutter or WebView imports, so it can be unit tested directly.
library;

import 'dart:async';

import '../logging.dart';

/// Importance of one session operation.
///
/// Higher priority jobs run first; FIFO is preserved inside a priority. Jobs
/// that wait longer than the coordinator's aging window are promoted one
/// level so a stream of interactive work cannot starve background refresh.
enum ClassicOperationPriority {
  /// Quiz interactions, submissions, other user-critical actions.
  high,

  /// User navigation and requested content loading.
  normal,

  /// Automatic grade refresh and other background content fetching.
  low,
}

/// What happened to a queued operation. Exposed for diagnostics and tests.
enum ClassicSessionEventKind {
  queued,
  deferred,
  acquired,
  released,
  failed,
  canceled,
}

/// A single coordinator event. Never contains response bodies or credentials.
final class ClassicSessionEvent {
  const ClassicSessionEvent({
    required this.kind,
    required this.label,
    required this.priority,
    this.duration,
    this.errorType,
  });

  final ClassicSessionEventKind kind;
  final String label;
  final ClassicOperationPriority priority;
  final Duration? duration;
  final String? errorType;

  @override
  String toString() => 'ClassicSessionEvent(${kind.name}, $label, '
      '${priority.name}${errorType == null ? '' : ', $errorType'})';
}

/// Proof that a callback runs inside a specific exclusive operation.
///
/// The token is private and identity-checked: a lease from a finished or
/// different operation is rejected instead of silently nesting into it.
final class ClassicSessionLease {
  ClassicSessionLease._(this.label, this.priority, this._token);

  final String label;
  final ClassicOperationPriority priority;
  final Object _token;

  bool _ownedBy(Object token) => identical(_token, token);

  @override
  String toString() => 'ClassicSessionLease($label)';
}

/// A scheduled operation that can still be canceled before it acquires the
/// session. Canceling an operation that already started has no effect.
final class ClassicOperationHandle<T> {
  ClassicOperationHandle._(this._coordinator, this._operation);

  final ClassicSessionCoordinator _coordinator;
  final _QueuedOperation<T> _operation;

  /// Completes with the operation result, or an error if it failed or was
  /// canceled before starting.
  Future<T> get future => _operation.completer.future;

  bool get isPending => !_operation.started && !_operation.canceled;

  /// Returns true only when a pending operation was actually canceled.
  bool cancel() => _coordinator._cancel(_operation);
}

/// A source that shares one [ClassicSessionCoordinator] with its consumers.
///
/// Implemented by the production WebView controller and by the test sources,
/// so every `ClassicApi` built from the same source shares one session queue.
abstract interface class ClassicSessionHost {
  ClassicSessionCoordinator get sessionCoordinator;
}

/// Serializes complete stateful operations over one classic session.
class ClassicSessionCoordinator {
  ClassicSessionCoordinator({
    this.onEvent,
    this.aging = const Duration(seconds: 5),
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  /// Optional diagnostic sink. Tests use it to assert operation boundaries
  /// without scraping any live page.
  final void Function(ClassicSessionEvent event)? onEvent;

  /// How long a low/normal job waits before being promoted one priority.
  final Duration aging;

  final DateTime Function() _now;

  final List<_QueuedOperation<Object?>> _queue = <_QueuedOperation<Object?>>[];
  ClassicSessionLease? _current;
  int _sequence = 0;
  int _generation = 0;
  int _suppressionCount = 0;

  /// While an active quiz/delivery context is mounted, only user-critical
  /// (`high`) work may acquire the session. Unlike plain background
  /// suppression, this also blocks queued tab loads and class reopens.
  /// Transport lifecycle work that must run to restore a dead session (attach
  /// and saved-credential relink) stays high by design; the normal-priority
  /// re-warm is deliberately blocked while a live form is mounted.
  int _sensitiveContextCount = 0;
  bool _pumping = false;
  final _deferredReported = <int>{};

  bool get isBusy => _current != null;
  int get pendingCount =>
      _queue.where((op) => !op.started && !op.canceled).length;

  /// Incremented whenever the underlying SIGAA session is discarded. Caches
  /// of authenticated responses must include this generation so bytes from a
  /// previous login cannot survive a relink.
  int get sessionGeneration => _generation;
  bool get backgroundSuppressed => _suppressionCount > 0;
  bool get sensitiveContextActive => _sensitiveContextCount > 0;
  ClassicSessionLease? get currentLease => _current;

  /// Runs one complete operation exclusively.
  Future<T> run<T>(
    String label,
    Future<T> Function(ClassicSessionLease lease) body, {
    ClassicOperationPriority priority = ClassicOperationPriority.normal,
    ClassicSessionLease? parentLease,
  }) =>
      schedule(
        label,
        body,
        priority: priority,
        parentLease: parentLease,
      ).future;

  /// Schedules one complete operation and returns a handle that can cancel it
  /// before it starts. Prefer [run] when cancellation is not needed.
  ClassicOperationHandle<T> schedule<T>(
    String label,
    Future<T> Function(ClassicSessionLease lease) body, {
    ClassicOperationPriority priority = ClassicOperationPriority.normal,
    ClassicSessionLease? parentLease,
  }) {
    final parentToken = parentLease?._token;
    if (parentToken != null) {
      return _scheduleNested(label, body, priority, parentToken);
    }

    final operation = _QueuedOperation<T>(
      label: label,
      priority: priority,
      sequence: ++_sequence,
      enqueuedAt: _now(),
      body: body,
      completer: Completer<T>(),
    );
    _queue.add(operation);
    _emit(
      ClassicSessionEventKind.queued,
      label,
      priority,
    );
    appLog(
      'classicSession: queued "$label" priority=${priority.name} '
      'pending=$pendingCount',
    );
    _pump();
    return ClassicOperationHandle<T>._(this, operation);
  }

  ClassicOperationHandle<T> _scheduleNested<T>(
    String label,
    Future<T> Function(ClassicSessionLease lease) body,
    ClassicOperationPriority priority,
    Object parentToken,
  ) {
    final current = _current;
    if (current == null || !current._ownedBy(parentToken)) {
      final operation = _QueuedOperation<T>(
        label: label,
        priority: priority,
        sequence: ++_sequence,
        enqueuedAt: _now(),
        body: (_) async => throw const ClassicLeaseViolationException(),
        completer: Completer<T>(),
      );
      operation.started = true;
      operation.completer.completeError(const ClassicLeaseViolationException());
      _emit(
        ClassicSessionEventKind.failed,
        label,
        priority,
        errorType: 'ClassicLeaseViolationException',
      );
      appLog(
        'classicSession: rejected "$label" with a foreign or expired lease',
      );
      return ClassicOperationHandle<T>._(this, operation);
    }

    final operation = _QueuedOperation<T>(
      label: label,
      priority: priority,
      sequence: ++_sequence,
      enqueuedAt: _now(),
      body: body,
      completer: Completer<T>(),
    );
    operation.started = true;
    // Nested work reuses the owner's lease; it never queues or re-locks.
    try {
      final future = body(current);
      future.then<void>(
        (_) {},
        onError: (Object error, StackTrace stackTrace) {
          _emit(
            ClassicSessionEventKind.failed,
            label,
            priority,
            errorType: error.runtimeType.toString(),
          );
          appLog(
            'classicSession: nested "$label" failed (${error.runtimeType})',
          );
        },
      );
      operation.completer.complete(future);
    } catch (error, stackTrace) {
      operation.completer.completeError(error, stackTrace);
      _emit(
        ClassicSessionEventKind.failed,
        label,
        priority,
        errorType: error.runtimeType.toString(),
      );
      appLog(
        'classicSession: nested "$label" failed (${error.runtimeType})',
      );
    }
    return ClassicOperationHandle<T>._(this, operation);
  }

  /// Blocks low-priority (background) jobs while the returned guard is alive.
  ///
  /// With [blockNormal], queued normal work (tab loads, class reopens) is also
  /// blocked; only `high` quiz/submission work can run. Screens with a live
  /// server-side context use that stronger mode. Interactive jobs are always
  /// unaffected. Always call [ClassicBackgroundGuard.release], normally from a
  /// screen's `dispose`. Guards are reference counted and idempotent, so
  /// nested screens cannot unbalance each other.
  ClassicBackgroundGuard suppressBackground(
    String label, {
    bool blockNormal = false,
  }) {
    _suppressionCount++;
    if (blockNormal) _sensitiveContextCount++;
    appLog(
      'classicSession: background suppressed by "$label" '
      '(guards=$_suppressionCount, sensitive=$_sensitiveContextCount)',
    );
    return ClassicBackgroundGuard._(this, label, blockNormal);
  }

  void _releaseSuppression(String label, bool blockNormal) {
    if (_suppressionCount > 0) _suppressionCount--;
    if (blockNormal && _sensitiveContextCount > 0) _sensitiveContextCount--;
    appLog(
      'classicSession: background suppression released by "$label" '
      '(guards=$_suppressionCount, sensitive=$_sensitiveContextCount)',
    );
    _pump();
  }

  /// Cancels queued work before it acquires the session.
  ///
  /// Passing no priorities cancels every pending job (used when the session is
  /// invalidated). Interactive flows cancel only background/normal work when
  /// entering a sensitive screen. Jobs that already started are left alone;
  /// they own a lease and will release it normally. A canceled job never
  /// releases another operation's lease.
  int cancelPending([Set<ClassicOperationPriority>? priorities]) {
    final pending = _queue
        .where(
          (op) =>
              !op.started &&
              !op.canceled &&
              (priorities == null || priorities.contains(op.priority)),
        )
        .toList(growable: false);
    for (final operation in pending) {
      _cancel(operation);
    }
    return pending.length;
  }

  /// Cancels queued automatic (low-priority) work.
  int cancelPendingBackground() =>
      cancelPending(const {ClassicOperationPriority.low});

  /// Cancels queued work that is not user-critical (low and normal).
  int cancelPendingNonInteractive() => cancelPending(const {
        ClassicOperationPriority.low,
        ClassicOperationPriority.normal,
      });

  /// Discards the current SIGAA session: cancels queued work and bumps the
  /// generation used by session-scoped caches. Unlike [cancelPending], this is
  /// only for true session death, not for ordinary screen transitions.
  int invalidateSession() {
    _generation++;
    return cancelPending();
  }

  void _pump() {
    if (_pumping || _current != null) return;
    _pumping = true;
    try {
      final next = _nextRunnable();
      if (next != null) _start(next);
    } finally {
      _pumping = false;
    }
  }

  _QueuedOperation<Object?>? _nextRunnable() {
    final pending = _queue.where((op) => !op.started && !op.canceled).toList();
    if (pending.isEmpty) return null;
    final now = _now();

    ClassicOperationPriority effectivePriority(_QueuedOperation<Object?> op) {
      if (now.difference(op.enqueuedAt) < aging) return op.priority;
      return switch (op.priority) {
        ClassicOperationPriority.low => ClassicOperationPriority.normal,
        ClassicOperationPriority.normal || ClassicOperationPriority.high =>
          ClassicOperationPriority.high,
      };
    }

    final allowed = pending.where((op) {
      if (_sensitiveContextCount > 0) {
        return op.priority == ClassicOperationPriority.high;
      }
      if (_suppressionCount > 0) {
        return op.priority != ClassicOperationPriority.low;
      }
      return true;
    }).toList();
    if (allowed.isEmpty) {
      for (final op in pending) {
        if (_deferredReported.add(op.sequence)) {
          _emit(
            ClassicSessionEventKind.deferred,
            op.label,
            op.priority,
          );
          appLog(
            'classicSession: deferred "${op.label}" '
            '(background suppressed, guards=$_suppressionCount)',
          );
        }
      }
      return null;
    }

    allowed.sort((a, b) {
      // Aging must not promote ordinary work into the quiz-critical lane.
      final aPriority = _sensitiveContextCount > 0 ? a.priority : effectivePriority(a);
      final bPriority = _sensitiveContextCount > 0 ? b.priority : effectivePriority(b);
      final byPriority = aPriority.index.compareTo(bPriority.index);
      return byPriority != 0 ? byPriority : a.sequence.compareTo(b.sequence);
    });
    return allowed.first;
  }

  void _start(_QueuedOperation<Object?> operation) {
    operation.started = true;
    _queue.remove(operation);
    final token = Object();
    final lease = ClassicSessionLease._(
      operation.label,
      operation.priority,
      token,
    );
    _current = lease;
    final stopwatch = Stopwatch()..start();
    _emit(
      ClassicSessionEventKind.acquired,
      operation.label,
      operation.priority,
    );
    appLog(
      'classicSession: acquired "${operation.label}" '
      'priority=${operation.priority.name} pending=$pendingCount',
    );

    Future<void>.sync(() async {
      try {
        final value = await operation.body(lease);
        if (!operation.completer.isCompleted) {
          operation.completer.complete(value);
        }
        _emit(
          ClassicSessionEventKind.released,
          operation.label,
          operation.priority,
          duration: stopwatch.elapsed,
        );
        appLog(
          'classicSession: released "${operation.label}" in '
          '${stopwatch.elapsedMilliseconds}ms',
        );
      } catch (error, stackTrace) {
        if (!operation.completer.isCompleted) {
          operation.completer.completeError(error, stackTrace);
        }
        _emit(
          ClassicSessionEventKind.failed,
          operation.label,
          operation.priority,
          duration: stopwatch.elapsed,
          errorType: error.runtimeType.toString(),
        );
        appLog(
          'classicSession: failed "${operation.label}" after '
          '${stopwatch.elapsedMilliseconds}ms (${error.runtimeType})',
        );
      } finally {
        if (_current != null && _current!._ownedBy(token)) _current = null;
        _pump();
      }
    });
  }

  bool _cancel<T>(_QueuedOperation<T> operation) {
    if (operation.started || operation.canceled) return false;
    operation.canceled = true;
    _queue.remove(operation);
    if (!operation.completer.isCompleted) {
      operation.completer.completeError(const ClassicOperationCanceledException());
    }
    _emit(
      ClassicSessionEventKind.canceled,
      operation.label,
      operation.priority,
    );
    appLog('classicSession: canceled "${operation.label}" before acquisition');
    _pump();
    return true;
  }

  void _emit(
    ClassicSessionEventKind kind,
    String label,
    ClassicOperationPriority priority, {
    Duration? duration,
    String? errorType,
  }) {
    final callback = onEvent;
    if (callback == null) return;
    // Diagnostics are best-effort. A throwing listener must never strand the
    // lease after `acquired` or prevent the `released`/`canceled` pump.
    try {
      callback(
        ClassicSessionEvent(
          kind: kind,
          label: label,
          priority: priority,
          duration: duration,
          errorType: errorType,
        ),
      );
    } catch (error) {
      appLog(
        'classicSession: diagnostic listener failed on ${kind.name} '
        '"$label" (${error.runtimeType})',
      );
    }
  }
}

/// Reusing a lease outside the operation that owns it is a programming error.
class ClassicLeaseViolationException implements Exception {
  const ClassicLeaseViolationException();

  @override
  String toString() => 'ClassicLeaseViolationException';
}

/// A queued job was canceled before it could acquire the session.
class ClassicOperationCanceledException implements Exception {
  const ClassicOperationCanceledException();

  @override
  String toString() => 'ClassicOperationCanceledException';
}

/// Releases one [ClassicSessionCoordinator.suppressBackground] guard.
final class ClassicBackgroundGuard {
  ClassicBackgroundGuard._(this._coordinator, this._label, this._blockNormal);

  final ClassicSessionCoordinator _coordinator;
  final String _label;
  final bool _blockNormal;
  bool _released = false;

  void release() {
    if (_released) return;
    _released = true;
    _coordinator._releaseSuppression(_label, _blockNormal);
  }
}

class _QueuedOperation<T> {
  _QueuedOperation({
    required this.label,
    required this.priority,
    required this.sequence,
    required this.enqueuedAt,
    required this.body,
    required this.completer,
  });

  final String label;
  final ClassicOperationPriority priority;
  final int sequence;
  final DateTime enqueuedAt;
  final Future<T> Function(ClassicSessionLease lease) body;
  final Completer<T> completer;
  bool started = false;
  bool canceled = false;
}

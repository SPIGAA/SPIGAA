/// Logical-operation queue for the shared SIGAA (JSF) WebView.
///
/// The transport serializes individual requests, but a *logical* operation
/// spans several of them (grades = 2 + N calls, attendance = 1 + N). Two
/// logical operations interleaving at a call boundary hand SIGAA a ViewState
/// from a different flow, which is exactly what the wrong-course guard
/// cannot catch. This queue guarantees that only one logical operation runs
/// at a time.
///
/// The queue owns no transport: it only decides who may run, and it can stop
/// a running operation from publishing (cooperative cancellation). The
/// transport fence in `classic_transport_fence.dart` proves that the issued
/// WebView calls have settled.
library;

import 'dart:async';

import '../logging.dart';

/// Priority of a logical operation.
///
/// Higher priority runs first; equal priorities keep their arrival order.
enum ClassicOperationPriority {
  /// Started by an explicit user action.
  user,

  /// Started because the app is showing the data now.
  foreground,

  /// Started speculatively, to warm data nobody asked for yet.
  prefetch,
}

/// Lifecycle state of the queue.
enum ClassicOperationQueueState {
  /// No operation is running and none is queued.
  idle,

  /// One operation holds the permit.
  running,

  /// New operations are refused while the current one finishes; the current
  /// one is *not* cancelled (used by an exclusive transport handover).
  draining,

  /// New operations are refused and the running one is asked to stop
  /// (used by a session transition).
  rejecting,

  /// The transport is poisoned: nothing may run until a fresh attach.
  fenced,
}

/// Thrown when an operation is refused because the queue is transitioning.
class ClassicOperationRejected implements Exception {
  /// Creates a rejection for [label].
  const ClassicOperationRejected(this.label);

  /// Label of the refused operation.
  final String label;

  @override
  String toString() => 'ClassicOperationRejected: $label';
}

/// Thrown when an operation is refused because the transport is unhealthy.
class ClassicOperationUnhealthy implements Exception {
  /// Creates an unhealthy-transport error for [label].
  const ClassicOperationUnhealthy(this.label);

  /// Label of the refused operation.
  final String label;

  @override
  String toString() => 'ClassicOperationUnhealthy: $label';
}

/// Handle to the running operation.
///
/// The token is how a running operation learns that it must stop: it never
/// interrupts a WebView call, it only tells the operation to stop at its next
/// safe point and to discard its result.
class ClassicOperationToken {
  ClassicOperationToken._(this.label, this.priority, this._isStale);

  /// Label of the operation, for diagnostics.
  final String label;

  /// Priority the operation was admitted with.
  final ClassicOperationPriority priority;

  /// Caller-supplied staleness check (epoch/generation guards).
  final bool Function()? _isStale;

  bool _cancelled = false;

  /// Whether the queue asked this operation to stop.
  bool get isCancelled => _cancelled;

  /// Asks the operation to stop at its next safe point.
  void cancel() => _cancelled = true;

  /// Whether the operation must stop and discard its result.
  ///
  /// True when the queue cancelled it, or when the caller's own guard says
  /// the operation is stale (a newer session, a newer generation).
  bool get isStale => _cancelled || (_isStale?.call() ?? false);
}

/// Common shape of a queued operation.
abstract class _QueuedOperation {
  /// Label of the operation, for diagnostics.
  String get label;

  /// Priority the operation was admitted with.
  ClassicOperationPriority get priority;

  /// Caller-supplied staleness check.
  bool Function()? get isStale;

  /// Arrival order, used to break priority ties.
  int get sequence;

  /// Handle the running operation uses to learn that it must stop.
  ClassicOperationToken get token;

  /// Completes when the operation has finished (successfully or not).
  Future<void> get completion;

  /// Runs the operation body.
  Future<void> start();

  /// Asks the operation to stop at its next safe point.
  void cancel();

  /// Refuses the operation without running it.
  void reject();
}

/// One queued operation.
class _Operation<T> implements _QueuedOperation {
  _Operation({
    required this.label,
    required this.priority,
    required this.isStale,
    required this.body,
    required this.sequence,
  }) : token = ClassicOperationToken._(label, priority, isStale);

  @override
  final String label;

  @override
  final ClassicOperationPriority priority;

  @override
  final bool Function()? isStale;

  @override
  final int sequence;

  @override
  final ClassicOperationToken token;

  final Future<T> Function(ClassicOperationToken token) body;
  final Completer<T> _completer = Completer<T>();

  @override
  Future<void> get completion => _completer.future.then<void>(
    (_) {},
    // The error is reported to the caller through `result`; the completion
    // signal must never surface it a second time (unhandled isolate error).
    onError: (Object _, StackTrace _) {},
  );

  /// The operation's result, completed with its value or error.
  Future<T> get result => _completer.future;

  @override
  void cancel() => token.cancel();

  @override
  Future<void> start() async {
    try {
      final result = await body(token);
      _completer.complete(result);
    } catch (error, stack) {
      _completer.completeError(error, stack);
    }
  }

  @override
  void reject() {
    // Mark the error as handled: a caller that stopped awaiting must not
    // turn a session transition into an unhandled isolate error.
    _completer.future.ignore();
    _completer.completeError(ClassicOperationRejected(label));
  }
}

/// Runs one logical SIGAA operation at a time.
class ClassicOperationQueue {
  /// Zone key used to detect a nested acquisition.
  static final Object _zoneKey = Object();

  final List<_QueuedOperation> _pending = <_QueuedOperation>[];

  _QueuedOperation? _active;
  ClassicOperationQueueState _state = ClassicOperationQueueState.idle;
  int _sequence = 0;
  Completer<void>? _idleSignal;

  /// Completes when the running exclusive operation releases the transport.
  Completer<void>? _exclusiveRelease;

  /// Current lifecycle state.
  ClassicOperationQueueState get state => _state;

  /// Whether an operation is running right now.
  bool get isRunning => _active != null;

  /// Whether operations are queued but not started.
  bool get hasPending => _pending.isNotEmpty;

  /// Whether nothing is running and nothing is queued.
  bool get isIdle => _active == null && _pending.isEmpty;

  /// Whether the transport is fenced (poisoned).
  bool get isFenced => _state == ClassicOperationQueueState.fenced;

  /// Whether new operations are currently refused.
  bool get isRefusing =>
      _state == ClassicOperationQueueState.rejecting ||
      _state == ClassicOperationQueueState.draining ||
      _state == ClassicOperationQueueState.fenced;

  /// Runs [body] as the next logical operation.
  ///
  /// The operation starts as soon as the permit is free. `isStale` is the
  /// caller's own guard (epoch or generation); the queue adds its own
  /// cancellation on top of it.
  ///
  /// Throws [ClassicOperationRejected] while the queue is transitioning and
  /// [ClassicOperationUnhealthy] while the transport is fenced.
  ///
  /// A nested call (an operation started from inside another operation) never
  /// re-acquires the permit: it runs inline, because re-acquiring would
  /// deadlock on the operation that started it. Use [runDetached] for work
  /// that must wait for the current operation instead of running inside it.
  Future<T> run<T>({
    required String label,
    required ClassicOperationPriority priority,
    bool Function()? isStale,
    required Future<T> Function(ClassicOperationToken token) body,
  }) {
    if (_state == ClassicOperationQueueState.fenced) {
      return Future<T>.error(ClassicOperationUnhealthy(label));
    }
    if (_state == ClassicOperationQueueState.rejecting ||
        _state == ClassicOperationQueueState.draining) {
      return Future<T>.error(ClassicOperationRejected(label));
    }
    if (Zone.current[_zoneKey] != null) {
      // Nested acquisition: run inline instead of deadlocking on ourselves.
      appLog('classic queue: nested acquisition "$label" runs inline');
      return Future<T>.sync(
        () => body(ClassicOperationToken._(label, priority, isStale)),
      );
    }
    final operation = _Operation<T>(
      label: label,
      priority: priority,
      isStale: isStale,
      body: body,
      sequence: _sequence++,
    );
    _pending.add(operation);
    _startNext();
    return operation.result;
  }

  /// Runs [body] outside the current operation's zone.
  ///
  /// Work started from inside a logical operation (a session recovery, for
  /// example) inherits that operation's zone and would otherwise be treated
  /// as a nested acquisition and run inline — interleaving with the very
  /// operation that started it. Detaching it makes the work wait for the
  /// current operation to finish, like any other operation.
  Future<void> runDetached(Future<void> Function() body) {
    final completer = Completer<void>();
    final zone = Zone.current.fork(
      zoneValues: <Object?, Object?>{_zoneKey: null},
    );
    zone.run(() {
      unawaited(() async {
        try {
          await body();
          completer.complete();
        } catch (error, stack) {
          completer.completeError(error, stack);
        }
      }());
    });
    return completer.future;
  }

  /// Refuses new operations and asks the running one to stop.
  ///
  /// Queued operations are dropped: their futures complete with
  /// [ClassicOperationRejected].
  void beginRejecting() {
    if (_state == ClassicOperationQueueState.fenced) return;
    _state = ClassicOperationQueueState.rejecting;
    cancelActive();
    _dropPending();
  }

  /// Refuses new operations but lets the running one finish normally.
  ///
  /// Used when the transport is handed over (a relink): the current operation
  /// keeps its result, and no new operation may start until the handover is
  /// done.
  void beginBlocking() {
    if (_state == ClassicOperationQueueState.fenced) return;
    if (_state == ClassicOperationQueueState.rejecting) return;
    _state = ClassicOperationQueueState.draining;
  }

  /// Accepts operations again.
  void endBlocking() {
    if (_state == ClassicOperationQueueState.draining) {
      _state = ClassicOperationQueueState.idle;
      _startNext();
    }
  }

  /// Asks the running operation to stop at its next safe point.
  void cancelActive() => _active?.cancel();

  /// Marks the transport as poisoned: nothing may run until a fresh attach.
  void fence() {
    _state = ClassicOperationQueueState.fenced;
    cancelActive();
    _dropPending();
  }

  /// Restores availability after a fresh attach.
  ///
  /// A fenced queue becomes usable again, because a new WebView is a new
  /// transport; the poisoned one is gone. A queue that is merely rejecting
  /// (a session transition in progress) stays rejecting: only [resume] can
  /// reopen it.
  void resetAfterAttach() {
    if (_state == ClassicOperationQueueState.fenced) {
      _state = ClassicOperationQueueState.idle;
    }
    _startNext();
  }

  /// Accepts operations again after a session transition ended.
  void resume() {
    if (_state == ClassicOperationQueueState.rejecting) {
      _state = ClassicOperationQueueState.idle;
    }
    _startNext();
  }

  /// Waits until the running operation has finished.
  ///
  /// Returns false when [timeout] expires first. A timeout means the
  /// transport may still be busy, so the caller must treat the transport as
  /// poisoned.
  Future<bool> awaitActive(Duration timeout) {
    final active = _active;
    if (active == null) return Future<bool>.value(true);
    final completer = Completer<bool>();
    final timer = Timer(timeout, () {
      if (!completer.isCompleted) completer.complete(false);
    });
    active.completion.then((_) {
      timer.cancel();
      if (!completer.isCompleted) completer.complete(true);
    });
    return completer.future;
  }

  /// Waits until nothing is running and nothing is queued.
  ///
  /// Returns false when [timeout] expires first.
  Future<bool> drain(Duration timeout) {
    if (isIdle) return Future<bool>.value(true);
    final signal = _idleSignal ??= Completer<void>();
    final completer = Completer<bool>();
    final timer = Timer(timeout, () {
      if (!completer.isCompleted) completer.complete(false);
    });
    signal.future.then((_) {
      timer.cancel();
      if (!completer.isCompleted) completer.complete(true);
    });
    return completer.future;
  }

  /// Runs [body] with exclusive access to the transport.
  ///
  /// New operations are refused first, then the running operation is awaited
  /// (not cancelled: it keeps its result), then [body] runs alone. The queue
  /// is usable again afterwards unless the transport was fenced meanwhile.
  ///
  /// Unlike [run], this never runs inline: an exclusive handover must wait
  /// for the current operation to settle, because it navigates the shared
  /// WebView.
  ///
  /// Throws [ClassicOperationUnhealthy] when the running operation does not
  /// finish within [waitTimeout]: the transport cannot be navigated safely.
  Future<T> runExclusive<T>({
    required String label,
    required Duration waitTimeout,
    required Future<T> Function(ClassicOperationToken token) body,
  }) async {
    if (_state == ClassicOperationQueueState.fenced ||
        _state == ClassicOperationQueueState.rejecting) {
      throw ClassicOperationUnhealthy(label);
    }
    // Only one exclusive operation at a time.
    final pendingRelease = _exclusiveRelease;
    if (pendingRelease != null) {
      await pendingRelease.future.timeout(
        waitTimeout,
        onTimeout: () => throw ClassicOperationUnhealthy(label),
      );
    }
    final release = Completer<void>();
    _exclusiveRelease = release;
    beginBlocking();
    try {
      final ready = await awaitActive(waitTimeout);
      if (!ready) {
        throw ClassicOperationUnhealthy(label);
      }
      final token = ClassicOperationToken._(
        label,
        ClassicOperationPriority.user,
        null,
      );
      return await body(token);
    } finally {
      endBlocking();
      if (identical(_exclusiveRelease, release)) _exclusiveRelease = null;
      if (!release.isCompleted) release.complete();
    }
  }

  /// Starts the next queued operation, if the permit is free.
  void _startNext() {
    if (_active != null) return;
    if (_pending.isEmpty) {
      if (_state == ClassicOperationQueueState.running) {
        _state = ClassicOperationQueueState.idle;
      }
      // The queue is empty even while it refuses new operations: a drain
      // waiting for that must be released.
      _signalIdle();
      return;
    }
    if (_state == ClassicOperationQueueState.rejecting ||
        _state == ClassicOperationQueueState.draining ||
        _state == ClassicOperationQueueState.fenced) {
      return;
    }
    _pending.sort(_compareOperations);
    final next = _pending.removeAt(0);
    _active = next;
    _state = ClassicOperationQueueState.running;
    final token = next.token;
    unawaited(() async {
      try {
        await runZoned(
          () => next.start(),
          zoneValues: <Object?, Object?>{_zoneKey: token},
        );
      } finally {
        _active = null;
        _startNext();
      }
    }());
  }

  /// Orders operations by priority, then by arrival.
  int _compareOperations(_QueuedOperation a, _QueuedOperation b) {
    final byPriority = a.priority.index.compareTo(b.priority.index);
    if (byPriority != 0) return byPriority;
    return a.sequence.compareTo(b.sequence);
  }

  /// Drops every queued operation with a rejection.
  void _dropPending() {
    if (_pending.isEmpty) return;
    final dropped = List<_QueuedOperation>.of(_pending);
    _pending.clear();
    for (final operation in dropped) {
      operation.reject();
    }
  }

  /// Completes the idle signal when the queue has nothing left to do.
  void _signalIdle() {
    if (!isIdle) return;
    final signal = _idleSignal;
    _idleSignal = null;
    if (signal != null && !signal.isCompleted) signal.complete();
  }
}

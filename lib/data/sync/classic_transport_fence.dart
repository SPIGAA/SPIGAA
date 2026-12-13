/// Transport fence for session transitions.
///
/// The logical queue proves that no *operation* is running. It does not prove
/// that the WebView is idle: an operation may have returned while one of its
/// issued fetch calls is still polling in the page. The fence closes that gap
/// by waiting for the transport itself to settle before the session is reset.
library;

import 'dart:async';

import '../logging.dart';
import 'classic_operation_queue.dart';

/// Outcome of a fence attempt.
enum ClassicFenceOutcome {
  /// The transport is quiet: the session may be reset safely.
  clean,

  /// The transport did not settle in time and was poisoned.
  poisoned,
}

/// Establishes that the shared WebView is quiet.
class ClassicTransportFence {
  /// Creates a fence.
  ///
  /// [transportIdle] must complete when every request issued so far has
  /// settled, and throw a [TimeoutException] when it cannot. [poisonTransport]
  /// detaches the WebView and clears its cookies; it is called when the fence
  /// cannot be established.
  ClassicTransportFence({
    required this.queue,
    required this.transportIdle,
    required this.poisonTransport,
  });

  /// Queue that owns the logical operations.
  final ClassicOperationQueue queue;

  /// Completes when every issued transport call has settled.
  final Future<void> Function(Duration timeout) transportIdle;

  /// Detaches the transport and clears its cookies.
  final Future<void> Function() poisonTransport;

  /// Refuses new operations, stops the running one, and waits for the
  /// transport to settle.
  ///
  /// Returns [ClassicFenceOutcome.clean] when both the queue and the
  /// transport settled in time, and [ClassicFenceOutcome.poisoned] otherwise.
  /// A poisoned transport is fenced: nothing may run against it until a fresh
  /// attach replaces it.
  Future<ClassicFenceOutcome> fence({
    required Duration drainTimeout,
    required Duration idleTimeout,
  }) async {
    queue.beginRejecting();
    queue.cancelActive();

    final drained = await queue.drain(drainTimeout);
    if (!drained) {
      appLog('classic fence: queue drain timed out; poisoning the transport');
      await _poison();
      return ClassicFenceOutcome.poisoned;
    }

    try {
      await transportIdle(idleTimeout);
    } on TimeoutException {
      appLog(
        'classic fence: transport idle timed out; poisoning the transport',
      );
      await _poison();
      return ClassicFenceOutcome.poisoned;
    }
    return ClassicFenceOutcome.clean;
  }

  /// Detaches the transport and marks it unusable.
  Future<void> _poison() async {
    queue.fence();
    try {
      await poisonTransport();
    } catch (error) {
      appLog('classic fence: poison failed (${error.runtimeType})');
    }
  }
}

/// Centralized SIGAA session recovery orchestration.
///
/// This replaces the per-widget recovery logic that previously lived in
/// `ClassicDataHost`. It owns the `idle → recovering → requiresAuthentication/failed`
/// state machine and the bounded-retry policy for transient failures.
///
/// The recovery cycle is:
/// 1. Read stored credentials from `ClassicCredentialsStore`.
/// 2. Call the injected `relink(username, password)` (the WebView login flow).
/// 3. Call the injected `validateSession()` (an authenticated probe fetch).
/// 4. Classify the outcome and either succeed, retry with backoff, or
///    surface `requiresAuthentication` so the user can complete the Turnstile
///    challenge in the link screen.
///
/// Concurrency: `recover()` deduplicates concurrent callers — they all join
/// the same in-flight future. `cancel()` aborts a pending recovery and
/// resolves its future with `cancelled`.
///
/// Logging: only sanitized fields (state, outcome, attempt number) via
/// `appLog`. No credentials, cookies, session ids or personal data.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../data/logging.dart';
import '../../state/classic_credentials.dart';

/// High-level recovery lifecycle visible to the UI (AppState, link screen).
enum ClassicRecoveryState {
  /// No recovery in progress and the session is usable (or unlinked).
  idle,

  /// A recovery cycle (relink + validate) is in flight.
  recovering,

  /// Recovery stopped because user interaction is required:
  /// missing credentials, rejected credentials, or Turnstile challenge.
  requiresAuthentication,

  /// Recovery exhausted its retry budget for transient failures.
  failed,
}

/// Final result of a recovery operation (returned by `recover()`).
enum ClassicRecoveryOutcome {
  /// Session is validated and usable.
  success,

  /// No credentials stored — the user must link SIGAA manually.
  credentialsMissing,

  /// Stored credentials were rejected by SIGAA (wrong password).
  credentialsRejected,

  /// Turnstile captcha needs human interaction — the link screen
  /// shows the WebView so the user can complete it.
  humanVerificationRequired,

  /// Transient failures (timeouts, transport hiccups) exhausted the
  /// retry budget.
  transientFailure,

  /// `cancel()` was called while a recovery was in flight.
  cancelled,
}

/// Result of a single relink attempt (WebView login flow).
enum ClassicRelinkOutcome {
  /// Portal reached — credentials accepted (session still needs validation).
  success,

  /// Login form came back after submit — stored password refused.
  credentialsRejected,

  /// Login page submit button stays disabled — Turnstile token never arrived.
  humanVerificationRequired,

  /// The relink flow timed out waiting for the portal or login response.
  timedOut,

  /// Any other error (network, JS exception, unexpected page).
  failed,
}

/// Policy for bounded retries with backoff (injectable delay for tests).
///
/// `maxRetries` is the number of EXTRA attempts after the first one.
/// The default `maxRetries: 2` allows at most 3 total relink+validate cycles:
/// attempt 1 (initial), attempt 2 (first retry), attempt 3 (second retry).
class ClassicRecoveryPolicy {
  const ClassicRecoveryPolicy({
    this.maxRetries = 2,
    this.backoff = const [Duration(seconds: 2), Duration(seconds: 8)],
    this.delay,
  });

  /// Extra relink+validate attempts after the first one fails transiently.
  /// Total attempts = 1 + maxRetries.
  final int maxRetries;

  /// Wait before retry n (1-based). `backoff[0]` before attempt 2, etc.
  final List<Duration> backoff;

  /// Override for tests (e.g. `delay: (d) => completer.complete()`).
  final Future<void> Function(Duration)? delay;

  /// Whether attempt `attempt` (1-based) is allowed.
  bool allowsRetry(int attempt) => attempt <= maxRetries + 1;

  /// Backoff duration before the given attempt (1-based).
  Duration backoffFor(int attempt) {
    if (attempt <= 1) return Duration.zero;
    final index = (attempt - 2).clamp(0, backoff.length - 1);
    return backoff[index];
  }

  /// Sleeps for the backoff before `attempt` (1-based). Uses injected
  /// `delay` if provided, otherwise `Future.delayed`.
  Future<void> waitBefore(int attempt) async {
    final d = backoffFor(attempt);
    if (d == Duration.zero) return;
    if (delay != null) {
      await delay!(d);
    } else {
      await Future<void>.delayed(d);
    }
  }
}

/// Centralized session recovery owner.
///
/// Injected into `AppState` (Agent C). The `relink` and `validateSession`
/// callbacks are provided by `ClassicDataController`.
class ClassicSessionRecovery extends ChangeNotifier {
  ClassicSessionRecovery({
    required this.credentials,
    required this.relink,
    required this.validateSession,
    ClassicRecoveryPolicy? policy,
  }) : policy = policy ?? const ClassicRecoveryPolicy();

  final ClassicCredentialsStore credentials;
  final Future<ClassicRelinkOutcome> Function(String username, String password)
  relink;
  final Future<bool> Function() validateSession;
  final ClassicRecoveryPolicy policy;

  ClassicRecoveryState _state = ClassicRecoveryState.idle;
  ClassicRecoveryOutcome? _lastOutcome;
  Future<ClassicRecoveryOutcome>? _inFlightRecovery;
  Completer<ClassicRecoveryOutcome>? _recoveryCompleter;
  bool _cancelRequested = false;

  /// Current recovery lifecycle state.
  ClassicRecoveryState get state => _state;

  /// Outcome of the last completed `recover()` call.
  ClassicRecoveryOutcome? get lastOutcome => _lastOutcome;

  /// Whether a recovery operation is currently in flight.
  bool get isRecovering => _inFlightRecovery != null;

  /// Starts or joins a recovery operation.
  ///
  /// Concurrent callers receive the same future. The operation reads
  /// credentials, runs the relink+validate cycle with bounded retries,
  /// and updates `state`/`lastOutcome` along the way.
  Future<ClassicRecoveryOutcome> recover() {
    // Deduplicate: if a recovery is already in flight, join it.
    if (_inFlightRecovery != null) {
      appLog('classicRecovery: joining in-flight recovery');
      return _inFlightRecovery!;
    }

    _cancelRequested = false;
    _recoveryCompleter = Completer<ClassicRecoveryOutcome>();
    _inFlightRecovery = _recoveryCompleter!.future;

    _setState(ClassicRecoveryState.recovering);

    // Run the recovery in the background; the returned future completes
    // when the completer is completed (either by success/failure or by cancel()).
    unawaited(_runRecoveryAndComplete());

    return _recoveryCompleter!.future;
  }

  Future<void> _runRecoveryAndComplete() async {
    // Capture the completer for this recovery cycle to avoid race
    // conditions with a subsequent recovery started after cancel().
    final completer = _recoveryCompleter;
    if (completer == null) return;

    try {
      final outcome = await _runRecovery();
      // If cancel() was called, the completer is already completed
      // and state is idle — don't overwrite.
      if (completer.isCompleted) {
        return;
      }
      _lastOutcome = outcome;
      _setState(_stateForOutcome(outcome));
      completer.complete(outcome);
    } catch (e) {
      // Should not happen — _runRecovery catches everything — but be safe.
      final outcome = ClassicRecoveryOutcome.transientFailure;
      if (!completer.isCompleted) {
        _lastOutcome = outcome;
        _setState(ClassicRecoveryState.failed);
        completer.complete(outcome);
      }
    } finally {
      // Only clear fields if they still reference this cycle's completer.
      if (identical(_recoveryCompleter, completer)) {
        _inFlightRecovery = null;
        _recoveryCompleter = null;
      }
    }
  }

  /// Aborts a pending recovery.
  ///
  /// The in-flight `recover()` future resolves with `cancelled`
  /// immediately. The state becomes `idle` — a cancelled recovery
  /// is not a failure. Further `recover()` calls start fresh.
  /// A late completion of the relink/validate callbacks cannot
  /// change the state after cancellation.
  void cancel() {
    if (_inFlightRecovery == null) return;
    _cancelRequested = true;
    appLog('classicRecovery: cancellation requested');
    // Complete the future immediately so callers (e.g. logout)
    // don't wait for the relink timeout. Record lastOutcome for
    /// observability (defect 3).
    if (!_recoveryCompleter!.isCompleted) {
      _lastOutcome = ClassicRecoveryOutcome.cancelled;
      _recoveryCompleter!.complete(ClassicRecoveryOutcome.cancelled);
    }
    // Clear in-flight state so isRecovering returns false and
    // new recoveries don't join the cancelled one.
    _inFlightRecovery = null;
    _setState(ClassicRecoveryState.idle);
  }

  /// Runs the relink+validate cycle with bounded retries.
  Future<ClassicRecoveryOutcome> _runRecovery() async {
    // 1. Read credentials.
    final creds = await credentials.read();
    if (creds == null) {
      appLog('classicRecovery: credentials missing');
      return ClassicRecoveryOutcome.credentialsMissing;
    }
    if (_cancelRequested) {
      appLog('classicRecovery: cancelled after reading credentials');
      return ClassicRecoveryOutcome.cancelled;
    }

    // 2. Relink + validate with retry loop.
    for (int attempt = 1; policy.allowsRetry(attempt); attempt++) {
      if (_cancelRequested) {
        appLog('classicRecovery: cancelled before attempt $attempt');
        return ClassicRecoveryOutcome.cancelled;
      }

      appLog('classicRecovery: attempt $attempt relink');
      final relinkOutcome = await relink(creds.username, creds.password);
      if (_cancelRequested) {
        appLog('classicRecovery: cancelled after relink attempt $attempt');
        return ClassicRecoveryOutcome.cancelled;
      }

      switch (relinkOutcome) {
        case ClassicRelinkOutcome.success:
          // Relink reached the portal — now validate the session.
          appLog('classicRecovery: attempt $attempt validating session');
          final valid = await validateSession();
          if (_cancelRequested) {
            appLog(
              'classicRecovery: cancelled after validation attempt $attempt',
            );
            return ClassicRecoveryOutcome.cancelled;
          }
          if (valid) {
            appLog('classicRecovery: attempt $attempt success');
            return ClassicRecoveryOutcome.success;
          }
          // Validation failed — treat as transient and retry.
          appLog('classicRecovery: attempt $attempt validation failed');
          break;

        case ClassicRelinkOutcome.credentialsRejected:
          appLog('classicRecovery: attempt $attempt credentials rejected');
          return ClassicRecoveryOutcome.credentialsRejected;

        case ClassicRelinkOutcome.humanVerificationRequired:
          appLog(
            'classicRecovery: attempt $attempt human verification required',
          );
          return ClassicRecoveryOutcome.humanVerificationRequired;

        case ClassicRelinkOutcome.timedOut:
        case ClassicRelinkOutcome.failed:
          appLog(
            'classicRecovery: attempt $attempt transient (${relinkOutcome.name})',
          );
          // Transient — fall through to retry logic.
          break;
      }

      // If this was the last allowed attempt, stop.
      if (!policy.allowsRetry(attempt + 1)) {
        break;
      }

      // Wait before next attempt.
      await policy.waitBefore(attempt + 1);
      if (_cancelRequested) {
        appLog(
          'classicRecovery: cancelled during backoff after attempt $attempt',
        );
        return ClassicRecoveryOutcome.cancelled;
      }
    }

    // Retries exhausted.
    appLog('classicRecovery: retries exhausted');
    return ClassicRecoveryOutcome.transientFailure;
  }

  void _setState(ClassicRecoveryState newState) {
    if (_state != newState) {
      _state = newState;
      notifyListeners();
    }
  }

  static ClassicRecoveryState _stateForOutcome(ClassicRecoveryOutcome outcome) {
    switch (outcome) {
      case ClassicRecoveryOutcome.success:
        return ClassicRecoveryState.idle;
      case ClassicRecoveryOutcome.credentialsMissing:
      case ClassicRecoveryOutcome.credentialsRejected:
      case ClassicRecoveryOutcome.humanVerificationRequired:
        return ClassicRecoveryState.requiresAuthentication;
      case ClassicRecoveryOutcome.transientFailure:
        return ClassicRecoveryState.failed;
      case ClassicRecoveryOutcome.cancelled:
        return ClassicRecoveryState.idle; // cancel() sets state to idle immediately; this is for completeness
    }
  }
}

/// Shared SIGAA session status and recovery outcome enums.
///
/// Pure Dart — no Flutter dependencies. Used by the integration layer
/// ([ClassicDataController], [ClassicSessionRecovery]), application state
/// ([AppState]), and UI widgets ([ClassicLinkPrompt]).
library;

/// Lifecycle of the SIGAA session WebView.
enum ClassicDataStatus {
  /// Not attached (unlinked or host not built yet).
  idle,

  /// Portal is loading / Radware JS running.
  warming,

  /// Portal reached → fetches allowed.
  ready,

  /// Session dead or login wall → run the link flow again.
  needsRelink,
}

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

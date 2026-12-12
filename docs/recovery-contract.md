# SIGAA Grade Recovery & Automatic Relink — Implementation Contract

This document describes the committed grade-recovery and automatic-relink behavior.
The implementation at HEAD is authoritative; where this document and the code differ,
the code wins.

---

## Current State (Verified by Committed Code at HEAD 6a558dc)

### Grade Pipeline

- `ClassicApi.gradeComponents()` (`lib/data/classic/classic_api.dart`) runs `courseSections()` (portal GET) → `_gradeTargetsFromListing()` (coursesPath GET) → sequential loop over current-semester subjects. Each subject goes through `_gradeReportForTarget()` → `parseCourseGrades()`.
- **Per-subject isolation**: Each subject is loaded inside its own `try/catch`. A failure never stops the remaining subjects.
- **Wrong-course protection**: `_post(validateCourseSection: true, expectedCourseCode:)` throws `ClassicWrongCourseException`; `_gradeReportForTarget()` catches it **once**, invalidates the `coursesPath` cache (`source.invalidateCache(coursesPath)`), rebuilds the target list from a fresh listing and retries that subject once (`retryWrongCourse: false`). A second failure propagates. This protection must not be weakened.
- `AppState._runGradesLoad()` writes `grades` incrementally through `onGradeLoaded` and sets `gradesError` on any throw. `ensureGradesLoaded()` joins an in-flight load; `refreshGrades()` forces a new one. `_gradesRequest` / `_gradesEpoch` block stale writes.

### Session Pipeline

- `ClassicDataController` owns the hidden WebView and the `idle → warming → ready → needsRelink` status machine.
- `relinkWithCredentials()` logs in through the WebView and returns `ClassicRelinkOutcome`.
- During relink the controller stays in `warming` and does **NOT** publish `ready` when the portal URL is reached. The caller must call `validateSession()` and then `confirmSessionReady()` to complete the transition.
- `validateSession()` performs one authenticated in-page fetch of the portal page (bypassing the readiness gate) and returns whether the response is an authenticated portal page (not login page, not `expirada.jsp`, not captcha wall).
- Credentials live in `ClassicCredentialsStore` (flutter_secure_storage). The login page is protected by a Turnstile captcha; the existing JS helpers never bypass it (`submitReadyJs` waits for the page's own token, `clickSubmitJs` refuses to click a disabled button).
- `AppState.classicDataStateChanged()` watches the status and invalidates the academic caches on the next `ready` after an expiry was seen.

---

## Per-Subject Grade Recovery

**File**: `lib/data/classic/classic_grade_recovery.dart`

### Failure Taxonomy

```dart
enum ClassicGradeFailureKind {
  transient,      // timeout / transport hiccup -> bounded retry
  sessionExpired, // ClassicNeedsRelinkException -> session recovery, no retry
  wrongCourse,    // ClassicWrongCourseException -> existing fresh-listing recovery only
  format,         // ClassicFormatException (parse / unsupported markup) -> permanent
  jsfState,       // JSF/ViewState rejected -> retryable, refresh target (same as transient)
  unknown,        // anything else -> permanent
}
```

**Note**: `jsfState` is part of the committed enum and classification logic (verified at HEAD). The design doc's "transient only" claim is outdated.

### Failure Record

```dart
class ClassicGradeFailure {
  const ClassicGradeFailure({
    required this.kind,
    required this.error,
    required this.courseSectionId,
    required this.description,
    required this.attempts,
    this.cancelled = false, // stopped because the session was invalidated
  });
  final ClassicGradeFailureKind kind;
  final Object error;
  final String courseSectionId;
  final String description;
  final int attempts;
  final bool cancelled;
}
```

### Retry Stages

```dart
enum GradeRetryStage {
  scheduled,  // attempt is about to start (transient/jsfState failure, retry will follow)
  started,    // attempt has started (no failure yet)
  succeeded,  // attempt completed successfully
  failed,     // attempt failed permanently (no more retries allowed)
  exhausted,  // retry budget exhausted — subject failed transiently/jsfState but all retries used
  cancelled,  // batch cancelled because operation was superseded (stale)
}

class GradeSubjectRetryEvent {
  const GradeSubjectRetryEvent({
    required this.stage,
    required this.courseSectionId, // SIGAA's idTurma — the only identity
    required this.description,     // display name, presentation only
    required this.attempt,
    this.kind,                     // null for started/succeeded/cancelled
  });
}
```

### Retry Policy

```dart
class ClassicGradeRetryPolicy {
  const ClassicGradeRetryPolicy({
    this.maxRetries = 2,                    // extra attempts per subject (total = 1 + maxRetries)
    this.backoff = const [Duration(seconds: 2), Duration(seconds: 8)],
    this.delay,                             // injectable for tests
  });
  final int maxRetries;
  final List<Duration> backoff;
  final Future<void> Function(Duration)? delay;

  bool allowsRetry(int attempt) => attempt <= maxRetries + 1;
  Duration backoffFor(int attempt) => ...;  // attempt 1 = no wait; attempt 2 = backoff[0], etc.
  Future<void> waitBefore(int attempt, {Future<void> Function(Duration)? delay}) async { ... }
}
```

**Defaults**: `maxRetries = 2` → up to 3 total attempts (1 initial + 2 retries); backoff 2s, 8s.

### Classification Rules (Implemented in `classifyClassicGradeFailure`)

| Error Type | Kind | Retry? |
|------------|------|--------|
| `ClassicNeedsRelinkException` | `sessionExpired` | No — session recovery handles it |
| `ClassicWrongCourseException` | `wrongCourse` | No — internal fresh-listing retry already attempted once |
| `ClassicFormatException` mentioning "viewstate"/"view state"/"javax.faces" | `jsfState` | **Yes** — bounded by policy, refreshes target |
| Other `ClassicFormatException` | `format` | No |
| `ClassicTimeoutException` | `transient` | **Yes** — bounded by policy |
| `ClassicException` (transport) | `transient` | **Yes** — unless message mentions captcha/challenge/turnstile → `unknown` |
| `ClassicStaleGradeOperationException` | `unknown` | No — operation superseded |
| Anything else | `unknown` | No |

**Retries apply to**: `transient` and `jsfState` failures only. Verified by `isRetryableFailureKind`.

### `ClassicApi` Changes

```dart
Future<List<GradeComponent>> gradeComponents({
  void Function(GradesLoadProgress progress)? onProgress,
  // Subject identity travels with the grade: SIGAA's idTurma, never the name.
  void Function(String courseSectionId, GradeComponent grade)? onGradeLoaded,
  void Function(ClassicGradeFailure failure)? onSubjectFailed,
  void Function(GradeSubjectRetryEvent event)? onRetryEvent,
  ClassicGradeRetryPolicy? retryPolicy,
  bool Function()? isStale,           // true => session invalidated, stop
});

/// Loads exactly one subject's grades (used to resume only failed subjects).
Future<GradeComponent> gradeComponentFor(
  CourseSection section, {
  ClassicGradeRetryPolicy? retryPolicy,
  bool Function()? isStale,
  void Function(GradeSubjectRetryEvent event)? onRetryEvent,
});
```

**Semantics (implemented):**

1. The listing phase (portal GET + coursesPath GET) still fails the whole operation — without a subject list there is nothing to isolate.
2. Every subject is loaded inside its own `try/catch`. A failure never stops the remaining subjects.
3. Classification decides the recovery:
   - `transient` / `jsfState` → retry **only that subject**, bounded by `policy.maxRetries`, waiting `policy.backoffFor(attempt)` before each retry. Emit `scheduled` + `started` events, then `succeeded` or `exhausted`.
   - `sessionExpired` → **no retry**. Report the failure immediately and stop the batch (the session is dead; more requests would only add noise). The app reacts by recovering the session and resuming.
   - `wrongCourse` → **no additional retry**: the existing fresh-listing recovery inside `_gradeReportForTarget` already had its one attempt. If it still fails, the subject is reported as `wrongCourse` (permanent).
   - `format` / `unknown` → no retry, report immediately.
4. `isStale()` is checked before every attempt. When it returns true the remaining subjects are skipped and the pending failure is reported with `cancelled: true` plus a `GradeRetryStage.cancelled` event.
5. `onGradeLoaded` fires as today for every successful subject (the UI keeps showing them while other subjects fail), delivering that subject's `idTurma` together with the grade so callers never have to map a display name back to an id. `onSubjectFailed` fires once per failed subject, after retries are exhausted (or immediately for permanent and session failures).
6. `gradeComponents()` returns only the successful components. The returned list must never contain a partially parsed / invalid subject.
7. `gradeComponentFor(section)` reuses the listing to find that subject's open form and loads just that subject. It throws the underlying error so the caller can classify it.

---

## Automatic Relink

**File**: `lib/features/classic/classic_session_recovery.dart`

### Recovery State Machine

```dart
enum ClassicRecoveryState {
  idle,                    // no recovery in progress, session usable (or unlinked)
  recovering,              // a recovery cycle (relink + validate) is in flight
  requiresAuthentication,  // recovery stopped: user interaction required (missing/rejected creds, Turnstile)
  failed,                  // recovery exhausted retry budget for transient failures
}
```

### Recovery Outcome

```dart
enum ClassicRecoveryOutcome {
  success,                  // session validated and usable
  credentialsMissing,       // no credentials stored — user must link manually
  credentialsRejected,      // stored password refused by SIGAA
  humanVerificationRequired,// Turnstile captcha needs human interaction
  transientFailure,         // transient failures (timeouts, transport) exhausted budget
  cancelled,                // cancel() called while recovery in flight
}
```

### Relink Outcome (WebView Login Flow Result)

```dart
enum ClassicRelinkOutcome {
  success,                  // portal reached (session still needs validation)
  credentialsRejected,      // login form returned after submit
  humanVerificationRequired,// submit button stayed disabled (Turnstile token never arrived)
  timedOut,                 // relink flow timed out
  failed,                   // any other error
}
```

### Recovery Policy

```dart
class ClassicRecoveryPolicy {
  const ClassicRecoveryPolicy({
    this.maxRetries = 2,                    // extra relink+validate cycles (total = 1 + maxRetries)
    this.backoff = const [Duration(seconds: 2), Duration(seconds: 8)],
    this.delay,                             // injectable for tests
  });
  final int maxRetries;
  final List<Duration> backoff;
  final Future<void> Function(Duration)? delay;

  bool allowsRetry(int attempt) => attempt <= maxRetries + 1;
  Duration backoffFor(int attempt) => ...;
  Future<void> waitBefore(int attempt) async { ... }
}
```

**Defaults**: `maxRetries = 2` → up to 3 total relink+validate cycles; backoff 2s, 8s.

### `ClassicSessionRecovery` API

```dart
class ClassicSessionRecovery extends ChangeNotifier {
  ClassicSessionRecovery({
    required ClassicCredentialsStore credentials,
    required Future<ClassicRelinkOutcome> Function(String username, String password) relink,
    required Future<bool> Function() validateSession,
    ClassicRecoveryPolicy? policy,
  });

  ClassicRecoveryState get state;
  ClassicRecoveryOutcome? get lastOutcome;
  bool get isRecovering;

  /// One recovery operation at a time: concurrent callers join the same future.
  Future<ClassicRecoveryOutcome> recover();

  /// Aborts a pending recovery (logout, session replaced).
  void cancel();
}
```

### Recovery Rules (Implemented)

1. **Missing credentials** → `credentialsMissing` → state `requiresAuthentication` (user must use the link screen). Stored credentials are never deleted by a failed recovery.
2. **Rejected credentials** → `credentialsRejected` → `requiresAuthentication`.
3. **Human verification** → `humanVerificationRequired` → `requiresAuthentication` (the link screen shows the WebView so the user can complete the challenge).
4. **Transient failure** (`timedOut`, `failed` from relink, or `validateSession` returns false) → bounded retry of the whole relink+validate cycle (policy: 2 extra attempts, 2s then 8s backoff), then state `failed`, outcome `transientFailure`.
5. **Success** (`relink` = `success` AND `validateSession` = true) → state `idle`, outcome `success`. The orchestrator then invalidates the stale academic data and reloads it.
6. `recover()` never leaves the controller stuck in `warming`: every exit path ends in `ready`, `needsRelink`, or an explicit failure state.
7. `cancel()` aborts the in-flight recovery; the future resolves with `cancelled` immediately; state becomes `idle`.

---

## AppState and UI Integration

### AppState Ownership

- Owns a `ClassicSessionRecovery` instance (injectable for tests) and exposes `recoveryState`, `recoveryOutcome` and `Future<ClassicRecoveryOutcome> requestSessionRecovery()`.
- `classicDataStateChanged()` starts recovery when the session expires instead of relying on a widget to do it. Concurrent detections join the same operation.
- On recovery success: invalidate grades + `classicContent`, then reload grades (resuming the subjects that failed).
- Logout cancels the pending recovery and invalidates pending retries.

### Grade Subject State

```dart
class GradeSubjectState {
  const GradeSubjectState({
    required this.courseSectionId,
    required this.description,
    this.component,       // successful grade, if any
    this.error,           // failure cause
    this.retrying = false,
    this.retryAttempt = 0,
  });
  final String courseSectionId;
  final String description;
  final GradeComponent? component;
  final Object? error;
  final bool retrying;
  final int retryAttempt;
}
```

**AppState exposes:**
- `List<GradeSubjectState> gradeSubjects` — one entry per known subject, successful or failed
- `Set<String> gradesRetrying` — subjects with a retry in flight
- `Future<void> retryGradeSubject(String courseSectionId)` — retries exactly one subject, deduplicated per subject, never merging two subjects, and refusing to write into a newer session (epoch/generation guarded like the rest of the grades lifecycle)

**Canonical identity invariant**: a grade subject is identified **only** by
`courseSectionId` (SIGAA's `idTurma`) throughout loading, retries, recovery and
rendering. `description` is presentation data: nothing guarantees distinct display
names (two sections of one course share its name), so records are never matched,
merged, deduplicated or dropped by description. `_reconcileGradeSubjects()` runs at
the end of every current, non-disposed load operation and collapses `gradeSubjects`
to one row per `courseSectionId`, merging component, error and retry state and
dropping only rows with no component, no error and no retry in flight. Status-only
updates for an unknown id (no description, component or error) never create a row.

**Retry flags are derived, never inherited**: reconciliation normalizes `retrying`
against the set of retries actually in flight for the finishing operation (minus the
ids owned by a still-running `retryGradeSubject`), so a duplicate row's stale
`retrying = true` cannot survive the operation that produced it. `retryAttempt` is
kept from the highest merged attempt while a retry is active and reset to 0 once it
is not, matching the existing lifecycle semantics.

**Grades screen association**: subject cards are ordered by the subject's own
`courseSectionId` order. A grade is paired with a row by component identity
(`identical`) first; the display name is used only when exactly one remaining row
has it, so two sections sharing a name never get an arbitrary cross-assignment. Each
`courseSectionId` is emitted at most once.

**Valid cached grades are never replaced by an empty or invalid list**: a failed reload keeps the previously loaded subjects visible.

---

## Integration Decisions (Binding)

### Retry Budget Semantics

- `maxRetries` always means **EXTRA attempts**: total attempts = `1 + maxRetries`.
- Grade policy default: 2 extra attempts per subject (3 total) with 2s / 8s backoff.
- Recovery policy default: 2 extra relink+validate cycles (3 total) with the same backoff.
- Both policies take an injectable `delay` so tests never wait.

### Recovery Ownership and Triggering (AppState)

- `AppState` owns one `ClassicSessionRecovery` instance (injectable for tests) and is the **ONLY** owner of recovery. `ClassicDataHost` must not run its own relink flow.
- Recovery is requested when:
  1. `classicData.status` transitions INTO `needsRelink`, or
  2. A grade subject failure is classified `sessionExpired`.
- Concurrent detections join the same operation (`ClassicSessionRecovery` already deduplicates); `AppState` must additionally keep an **episode budget**: at most 3 automatic recovery cycles per expiry episode. After the budget is exhausted the app must stop retrying automatically and surface the manual link action — an automatic loop is forbidden.
- Before relinking, ensure the transport is attached (`classicData.ensureAttached()`), otherwise the relink cannot run.
- `cancel()` on logout: the pending recovery resolves with `cancelled`, the state returns to `idle`, and the controller must not publish `ready` afterwards.

### Post-Recovery Sequence (Exact Order)

1. `classicData.confirmSessionReady()` (only after a successful validation).
2. Invalidate the academic caches of the dead session (`classicContent.invalidateAll()`, `_invalidateGrades()`).
3. `markClassicLinked(photoUrl: <refreshed>, rewarm: false)` — do NOT clear the visible grades here, and do NOT invalidate twice.
4. Reload: `ensureGradesLoaded()`; if specific subjects failed before the recovery, resume ONLY those subjects (`retryGradeSubject`) instead of reloading the whole batch. The `CourseSection` for a subject comes from `classicContent.courses` (match by `courseSectionId`); if the courses list is not loaded yet, fall back to a full `ensureGradesLoaded()`.
5. Notify listeners so the screens rebuild.

### UI Mapping (No New Localization Strings)

| Situation | What the User Sees |
|-----------|-------------------|
| SIGAA never linked | `ClassicLinkPrompt` with the existing "link" CTA (unchanged) |
| Session expired, recovery running | `classicRelinkProgress` text, no manual CTA (or a disabled link button) |
| Recovery needs the user (missing/rejected credentials, human verification) | `classicRelinkNeeded` + the existing link CTA (the link screen shows the WebView for the Turnstile) |
| Recovery failed (transient, budget exhausted) | `classicRelinkFailed` + a "try again" button wired to `requestSessionRecovery()` — **NEVER** "unlink and link again" |
| A single subject failed | an error row for that subject with a retry button (`retryGradeSubject`); the other subjects stay visible |
| A subject is retrying | a spinner on that subject's row |

---

## Same-courseCode Limitation (Where Relevant)

- **Grade recovery**: If a subject fails with `wrongCourse` and the fresh-listing retry still returns a different section of the same `courseCode`, the failure is reported as `wrongCourse` (permanent). No further retry is attempted because the validation cannot distinguish same-course sections.
- **Session recovery**: Unaffected — session validation checks authentication, not course identity.
- **UI**: The error row shows the subject's `description` (from the listing, correct for the requested section) but the underlying data belongs to another section of the same course. This is a known, documented limitation.

---

## Safety Constraints

- Wrong-course validation must not be weakened. `expectedCourseCode`/`expectedGradeCourseCode` checks and the one-shot fresh-listing retry are the protection against cross-course leakage.
- Never log credentials, cookies, raw ViewState, session identifiers, grades, or personal data.
- Reuse the existing localization strings (`classicRelinkNeeded`, `classicRelinkFailed`, `classicRelinkProgress`, `classicLinkButton`, `retryButton`, …). Do not add localization keys for this work.

---

## Source Document Claims Corrected by Committed Code

| Original Claim (docs/sigaa-recovery-contract.md) | Committed Code Reality |
|--------------------------------------------------|------------------------|
| "transient only" for retries | **False** — Retries apply to `transient` AND `jsfState` (see `isRetryableFailureKind`) |
| `ClassicGradeFailureKind` has 4 values (transient, sessionExpired, wrongCourse, format) | **False** — Has 6 values: adds `jsfState` and `unknown` |
| Wrong-course recovery = "fresh-listing retry only" (no mention of bounds) | **Refined** — Exactly one retry, bounded by `retryWrongCourse: false`; cache invalidated before retry |
| "Per-subject failure isolation and retry behavior" without `jsfState` | **Incomplete** — `jsfState` is retryable with same policy as `transient` |
| "Automatic session recovery, session validation, cancellation, and user interaction" without Turnstile specifics | **Refined** — `ClassicRelinkOutcome.humanVerificationRequired` explicitly modeled; validation probe detects `cf-turnstile` |
| "Stale-operation / session epoch protections" without `ClassicStaleGradeOperationException` | **Implemented** — `isStale` callback + `ClassicStaleGradeOperationException` in grade recovery |
| No mention of `ClassicSessionRecovery.cancel()` | **Implemented** — Aborts in-flight recovery, resolves with `cancelled`, state → `idle` |
| No mention of `validateSession` probe bypassing readiness gate | **Implemented** — `validateSession` uses `_requestWithoutReady` to probe during `warming` |
| No mention of `confirmSessionReady` | **Implemented** — Publishes `ready` only after successful validation |
| Episode budget (3 automatic cycles per expiry) | **Implemented** — `AppState` caps automatic recovery cycles at 3 per expiry episode; user-initiated retries bypass the cap |
| "sessionExpired → no retry" without "stops the batch" | **Implemented** — `gradeComponents` breaks the loop on `sessionExpired` |
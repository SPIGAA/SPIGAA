# Service Health & Failure Observation Map

**Branch:** `api-first-polling` | **Date:** 2026-12-18
**Scope:** Where API/SIGAA request outcomes and failures are produced and surfaced, cleanest seams for service health observation per backend, and existing auth failure classifications — **without introducing a global sync coordinator**.

---

## 1. Service Boundaries & Request Origination Points

| Service | Transport | Request Origination | Failure Production Site |
|---------|-----------|---------------------|------------------------|
| **REST API (Meu IFSC)** | `http.Client` via `ApiClient` | `AppState._loadAll()` → `ApiClient.getUserProfile()`, `getEnrollments()`, `getSchedule()` | `ApiClient._getRaw()` (lines 55-90) |
| **SIGAA Classic Web** | Hidden `WebViewController` via `ClassicDataController` implementing `ClassicHtmlSource` | `ClassicApi` methods (e.g., `gradeComponents()`, `courseSections()`, `activities()`) | `ClassicDataController._requestUnlocked()` (lines 545-603), `ClassicApi._post()` (lines 1034-1073), `ClassicApi._guard()` (line 1077) |
| **Updater (GitHub Releases)** | `http.Client` via `UpdateService` → `GithubReleaseClient` | `UpdateController.check()` | `UpdateService.checkForUpdate()` (lines 123-198), `_downloadApk()` (lines 284-383) |

---

## 2. Auth Failure Classifications (REST API & OAuth)

**File:** `lib/data/auth_failures.dart` (lines 11-41)

```dart
enum AuthFailure {
  network,           // No network / DNS failure
  unreachable,       // Host resolved but connection refused/reset
  timeout,           // Request sent but no answer in time
  tls,               // TLS/handshake/certificate problem
  badCredentials,    // Auth server rejected username/password
  session,           // Spring session/CSRF problems (login page shape changed, expired session)
  oauth,             // OAuth hop problems: no `code`, bad `state`, token endpoint refused
  server,            // Server answered with HTTP error (5xx, unexpected 200, etc.)
  api,               // Authenticated data API returned an error
  sessionExpired,    // Token refresh returned 401/403
  unknown,           // Anything else
}
```

**Classification logic:** `classifyTransport(Object e)` (lines 70-108) — inspects exception `toString()` for `SocketException`, `TimeoutException`, `HandshakeException`, etc. Works on web (no `dart:io`).

**User-facing messages:** `friendlyMessage(AuthFailure kind, {String? hop})` (lines 115-142) — diagnostic English; actual UI uses `AppLocalizations.messageFor(AuthFailure)` extension (`lib/app/failure_message.dart:9-21`).

**AuthException payload** (`lib/data/auth_failures.dart:43-66`):
```dart
class AuthException implements Exception {
  final String message;        // Diagnostic (for logs/tool output)
  final AuthFailure kind;      // Machine-readable for UI
  final String? hop;           // Which step failed (sanitized)
  final String? cause;         // Sanitized technical category (never raw URLs/tokens)
}
```

**Where thrown:**
- `AuthService.login()` → lines 110-235: badCredentials, session, oauth, server
- `AuthService.refresh()` → lines 274-308: sessionExpired
- `ApiClient._getRaw()` → lines 55-90: network/unreachable/timeout/tls (via `timedSend`), server (5xx), api (4xx), sessionExpired (401/403 after refresh)

---

## 3. SIGAA Classic Web Failure Classifications

### 3.1 Transport/Session Exceptions (`lib/core/contracts/classic_exceptions.dart`)

```dart
ClassicException              // Base
  ├─ ClassicFormatException    // HTML didn't match parsers (site changed, wrong page)
  │    ├─ ClassicWrongCourseException   // JSF command answered with different class's page
  │    └─ ClassicSubmenuAbsentException // Menu entry absent (e.g., no "Tarefas") — treated as empty, not failure
  ├─ ClassicNeedsRelinkException       // Session dead (expirada.jsp, login page) → trigger relink
  └─ ClassicTimeoutException           // Request/WebView warm-up timeout
```

### 3.2 Grade-Load Failure Kinds (`lib/core/contracts/grade_recovery.dart:11-33`)

```dart
enum ClassicGradeFailureKind {
  transient,       // Transport hiccup (timeout, network blip) → bounded retry
  sessionExpired,  // ClassicNeedsRelinkException → session recovery, no retry
  wrongCourse,     // ClassicWrongCourseException → fresh-listing recovery inside _gradeReportForTarget only
  format,          // Parse/format error (other ClassicFormatException) → permanent
  jsfState,        // JSF/ViewState rejected → retryable by refreshing class-listing form
  unknown,         // Anything else → permanent
}
```

**Classification:** `classifyClassicGradeFailure(Object error)` (lines 173-211) — checks exception type + message for `viewstate`/`javax.faces`, captcha/turnstile keywords.

**Retry policy:** `ClassicGradeRetryPolicy` (lines 98-149) — default `maxRetries=2` (3 total attempts), backoff `[2s, 8s]`.

**Per-subject failure record:** `ClassicGradeFailure` (lines 36-52) — carries `kind`, `error`, `courseSectionId` (SIGAA's `idTurma`), `description`, `attempts`, `cancelled`.

**Retry lifecycle events:** `GradeSubjectRetryEvent` (lines 76-95) — `stage` ∈ {scheduled, started, succeeded, failed, exhausted, cancelled}.

---

## 4. Session Recovery State Machine (SIGAA Classic)

**File:** `lib/core/contracts/classic_status.dart`

```dart
// WebView lifecycle
enum ClassicDataStatus { idle, warming, ready, needsRelink }

// Recovery lifecycle (UI-visible)
enum ClassicRecoveryState { idle, recovering, requiresAuthentication, failed }

// Single relink attempt outcome
enum ClassicRelinkOutcome {
  success,                    // Portal reached (needs validateSession)
  credentialsRejected,        // Login form returned after submit
  humanVerificationRequired,  // Turnstile token never arrived
  timedOut,                   // Relink flow timed out
  failed                      // Any other error
}

// Recovery operation final outcome
enum ClassicRecoveryOutcome {
  success,
  credentialsMissing,
  credentialsRejected,
  humanVerificationRequired,
  transientFailure,           // Retries exhausted
  cancelled
}
```

**Recovery orchestrator:** `ClassicSessionRecovery` (`lib/integration/classic/classic_session_recovery.dart`)
- Deduplicates concurrent callers (join same in-flight future)
- Bounded retries: `ClassicRecoveryPolicy` (default 3 total attempts, backoff 2s/8s)
- Cycle: read credentials → `relink()` → `validateSession()` → classify outcome
- On `credentialsMissing`, `credentialsRejected`, `humanVerificationRequired` → sets `ClassicRecoveryState.requiresAuthentication` (user must act)
- On `transientFailure` (retries exhausted) → `ClassicRecoveryState.failed`
- `cancel()` aborts immediately, resolves with `cancelled`

**WebView relink implementation:** `ClassicDataController.relinkWithCredentials()` (lines 218-273) — returns `ClassicRelinkOutcome`.

**Validation probe:** `ClassicDataController.validateSession()` (lines 302-332) — authenticated fetch of portal page; returns `true` iff not a login page.

**AppState integration:** `AppState.classicDataStateChanged()` (lines 162-198) — on `idle/warming → needsRelink` transition, calls `requestSessionRecovery()` automatically (up to 3 cycles per expiry episode). On `needsRelink → ready`, invalidates caches and resumes failed subjects.

---

## 5. Updater Failure Classification

**File:** `lib/data/updates/update_service.dart:17-26`

```dart
enum UpdateServiceError {
  network,          // Timeout, SocketException, ClientException
  invalidManifest,  // FormatException, schema mismatch, ABI mismatch
  unsupported,      // Platform not supported (non-Android)
  checksum,         // Size or SHA-256 mismatch
  storage,          // FileSystemException
  installPermission,// Unknown-sources not granted
  installFailed,    // PlatformException from installer
  unknown,          // Anything else
}
```

**UpdateController status:** `UpdateStatus` (`lib/state/update_controller.dart:10-21`) — `unsupported`, `idle`, `checking`, `upToDate`, `available`, `downloading`, `downloaded`, `installing`, `installPermissionRequired`, `error`.

**Error detail:** `UpdateController.error` (enum) + `errorDetail` (string).

---

## 6. Cleanest Existing Seams for Service Health Observation

### 6.1 REST API (Meu IFSC) — **No global coordinator needed**

| Seam | Location | What It Exposes |
|------|----------|-----------------|
| **`ApiClient._getRaw()`** | `lib/data/api_client.dart:55-90` | Every HTTP call: status code, hop label, latency (via `timedSend` log), `AuthException` with `kind`=`server`/`api`/`sessionExpired`/`network`/etc. |
| **`AuthService._send()`** | `lib/data/auth_service.dart:43-59` | Login flow steps (1-5), each with hop label; `_requireRedirect()` classifies non-3xx as `server` (5xx) or `session` (captive portal). |
| **`timedSend()`** | `lib/data/transport.dart:15-39` | Universal wrapper: logs `hop → HTTP {status} ({ms} ms)` or `hop → FAILED [AuthFailure] ({exceptionType})`. **Best single observability point for all REST traffic.** |
| **`AppState._loadAll()`** | `lib/state/app_state.dart:847-922` | High-level load sequence: `getUserProfile` → `getEnrollments` → `getSchedule`. Catches `AuthException` and maps to `AppState.failure: AuthFailure` + `detail`. |
| **`AppState.status`** | `lib/state/app_state.dart:25-34` | `AppStatus` enum: `restoring`, `restoreError`, `loggedOut`, `loading`, `refreshing`, `ready`, `error`, `logoutCleanupFailed`. |

**Observation strategy:** Subscribe to `AppState` (it's a `ChangeNotifier`) and read `status`, `failure`, `detail`. For per-request telemetry, wrap `ApiClient` or observe `timedSend` logs (already structured).

---

### 6.2 SIGAA Classic Web — **No global coordinator needed**

| Seam | Location | What It Exposes |
|------|----------|-----------------|
| **`ClassicDataController.status`** | `lib/integration/classic/classic_data_controller.dart:58` | `ClassicDataStatus` enum: `idle`, `warming`, `ready`, `needsRelink`. Notifies on every change. |
| **`ClassicDataController._requestUnlocked()`** | `lines 545-603` | Every in-page fetch: label, readiness wait time, total elapsed ms, response length, or error (`ClassicException` subtypes). |
| **`ClassicApi._post()`** | `lines 1034-1073` | Validates course-section identity on every JSF response (`expectedCourseCode` / `expectedGradeCourseCode`). Throws `ClassicWrongCourseException` on mismatch — **key correctness seam**. |
| **`ClassicApi.gradeComponents()` callbacks** | `lines 79-125` | `onProgress`, `onGradeLoaded`, `onSubjectFailed`, `onRetryEvent` — per-subject lifecycle with `courseSectionId` (true identity). |
| **`ClassicSessionRecovery`** | `lib/integration/classic/classic_session_recovery.dart` | `state` (`ClassicRecoveryState`), `lastOutcome` (`ClassicRecoveryOutcome`), `isRecovering`. Notifies on state change. |
| **`AppState.recoveryState` / `recoveryOutcome` / `isRecovering`** | `lib/state/app_state.dart:220-227` | Delegates to `ClassicSessionRecovery`; UI already binds to these via `ClassicLinkPrompt`. |
| **`AppState.gradeSubjects`** | `lib/state/app_state.dart:498-499` | `List<GradeSubjectState>` — per-subject `hasGrade`, `hasError`, `retrying`, `retryAttempt`, `error` (raw exception). |
| **`AppState.gradesRetrying`** | `lib/state/app_state.dart:502` | `Set<String>` of `courseSectionId` currently being retried. |

**Observation strategy:**
- **Session health:** Listen to `ClassicDataController.status` (or `AppState.classicData` proxy) — transitions `warming→ready` = healthy, `→needsRelink` = session dead.
- **Per-request health:** `ClassicApi` callbacks (`onRetryEvent`, `onSubjectFailed`) give granular subject-level outcomes with retry stage and failure kind.
- **Recovery health:** `ClassicSessionRecovery.state` / `lastOutcome` — `requiresAuthentication` = user action needed, `failed` = auto-recovery exhausted.

---

### 6.3 Updater (GitHub Releases) — **Independent, no coordinator**

| Seam | Location | What It Exposes |
|------|----------|-----------------|
| **`UpdateController.status`** | `lib/state/update_controller.dart:36` | `UpdateStatus` enum with full lifecycle. |
| **`UpdateController.error` + `errorDetail`** | `lines 43-44` | `UpdateServiceError` enum + diagnostic string. |
| **`UpdateService.checkForUpdate()`** | `lib/data/updates/update_service.dart:123-198` | Throws `UpdateServiceException(error, detail)` on network/manifest/ABI failures. |
| **`UpdateService._downloadApk()`** | `lines 284-383` | Progress callback `(received, total)`; verifies SHA-256 + size; classifies `network`/`checksum`/`storage`/`invalidManifest`. |

**Observation strategy:** `UpdateController` is a `ChangeNotifier`; listen to `status`, `error`, `downloadProgress`. No coordination with other services.

---

## 7. UI Status / Error Models (What Screens Already Consume)

### 7.1 App-Level (Auth/REST)
- **`AppState.status: AppStatus`** — drives top-level UI (login screen, restore error, main shell).
- **`AppState.failure: AuthFailure?`** + **`detail: String`** — expandable error disclosure on login/restore error screens (`lib/app/l10n.dart` via `messageFor`).
- **`AppState.credentialCleanupStatus / widgetCleanupStatus`** — `CredentialCleanupStatus` / `WidgetCleanupStatus` (`idle`, `pending`, `failed`) with `credentialCleanupError` / `widgetCleanupError` for post-logout cleanup failures.

### 7.2 SIGAA Classic Link / Session
- **`ClassicDataController.status: ClassicDataStatus`** — `ClassicLinkPrompt` and `ClassicLinkScreen` react to `needsRelink`.
- **`ClassicSessionRecovery.state: ClassicRecoveryState`** — `ClassicLinkPrompt` (lines 37-56) shows:
  - `recovering` → progress spinner, no CTA
  - `requiresAuthentication` → "relink needed" + link button
  - `failed` → "relink failed" + retry button (calls `requestSessionRecovery()`)
  - `idle` (but session expired) → same as `requiresAuthentication`
- **`ClassicLinkScreen._phase: ClassicPhase`** — `opening`, `waiting`, `manual` (Turnstile), `missingCredentials`, `error` — drives WebView overlay + status banner.

### 7.3 Grades (Per-Subject)
- **`AppState.gradeSubjects: List<GradeSubjectState>`** — each has:
  - `courseSectionId` (true identity), `description` (display)
  - `component: GradeComponent?` (success)
  - `error: Object?` (failure — raw exception for classification)
  - `retrying: bool`, `retryAttempt: int`
- **`GradeFailureCard`** (`lib/features/grades/grade_failure_card.dart`) — shows `classicErrorText(error, l10n)` (maps `ClassicNeedsRelinkException` → "relink needed", else "fetch error") + retry button calling `state.retryGradeSubject(courseSectionId)`.
- **`GradesScreen._loadingOrError()`** (lines 282-351) — full-screen error only when **no subjects at all** (neither success nor failed). Otherwise shows list with per-row failures.

### 7.4 Courses / Attendance / News / Activities
- All use `ClassicLinkPrompt` (unlinked/expired) + `classicErrorText`/`classicNeedsRelink` for fetch errors.
- `GradesScreen` pattern: per-subject failure rows + optional full-screen fallback.

### 7.5 Updater
- `UpdateScreen` (not read but implied) consumes `UpdateController.status`, `error`, `downloadProgress`, `awaitingInstallPermission`, `permissionIssue`.

---

## 8. Summary: How to Observe Service Health Without a Global Coordinator

| Service | Primary Health Signal | Failure Detail Source | Per-Request Telemetry |
|---------|----------------------|----------------------|----------------------|
| **REST API** | `AppState.status` + `failure` | `AuthException.kind` + `hop` | `timedSend` logs (structured) |
| **SIGAA Classic** | `ClassicDataController.status` | `ClassicException` subtypes + `ClassicGradeFailureKind` | `ClassicApi` callbacks (`onRetryEvent`, `onSubjectFailed`) |
| **SIGAA Session** | `ClassicSessionRecovery.state` / `lastOutcome` | `ClassicRecoveryOutcome` enum | `ClassicDataController.relinkWithCredentials()` → `ClassicRelinkOutcome` |
| **Updater** | `UpdateController.status` | `UpdateController.error` + `errorDetail` | `UpdateService` progress callback + exception classification |

**All are `ChangeNotifier` or expose streams/callbacks — no new coordinator needed.**
**Auth failure taxonomy is stable (`AuthFailure` enum) and used consistently across login, restore, refresh, and API calls.**
**SIGAA Classic has two complementary taxonomies: transport exceptions (`ClassicException` subtypes) and grade-load kinds (`ClassicGradeFailureKind`) — both pure Dart, testable, and already surfaced to UI via `GradeSubjectState` and `ClassicLinkPrompt`.**

---

## 9. Key Files Reference (Line Numbers)

| Area | File | Key Lines |
|------|------|-----------|
| AuthFailure enum + classification | `lib/data/auth_failures.dart` | 11-41, 70-108, 115-142 |
| AuthException | `lib/data/auth_failures.dart` | 43-66 |
| AuthService login/refresh | `lib/data/auth_service.dart` | 110-235, 274-308 |
| ApiClient GET + 401 retry | `lib/data/api_client.dart` | 55-90 |
| timedSend (universal REST wrapper) | `lib/data/transport.dart` | 15-39 |
| AppState status/failure | `lib/state/app_state.dart` | 25-34, 418-422 |
| AppState _loadAll (REST sequence) | `lib/state/app_state.dart` | 847-922 |
| ClassicException hierarchy | `lib/core/contracts/classic_exceptions.dart` | 7-45 |
| ClassicGradeFailureKind + classify | `lib/core/contracts/grade_recovery.dart` | 11-33, 173-211 |
| ClassicGradeRetryPolicy | `lib/core/contracts/grade_recovery.dart` | 98-149 |
| ClassicDataStatus / RecoveryState | `lib/core/contracts/classic_status.dart` | 9-60 |
| ClassicDataController status + requests | `lib/integration/classic/classic_data_controller.dart` | 58, 545-603 |
| ClassicApi _post (wrong-course guard) | `lib/data/classic/classic_api.dart` | 1034-1073 |
| ClassicApi gradeComponents callbacks | `lib/data/classic/classic_api.dart` | 79-125 |
| ClassicSessionRecovery | `lib/integration/classic/classic_session_recovery.dart` | 80-297 |
| AppState recovery delegation | `lib/state/app_state.dart` | 220-227, 229-244 |
| AppState gradeSubjects + retry | `lib/state/app_state.dart` | 498-502, 1280-1378 |
| ClassicLinkPrompt (UI) | `lib/widgets/classic_link_prompt.dart` | 37-56 |
| GradeFailureCard (UI) | `lib/features/grades/grade_failure_card.dart` | 27-49 |
| UpdateServiceError enum | `lib/data/updates/update_service.dart` | 17-26 |
| UpdateController status/error | `lib/state/update_controller.dart` | 10-21, 36-44 |
| classicErrorText helper | `lib/features/classic/classic_error_text.dart` | 13-16 |
| AuthFailureL10n extension | `lib/app/failure_message.dart` | 9-21 |

---

## 10. What's NOT Present (Gaps for Future Enhancement)

| Missing | Context |
|---------|---------|
| **No centralized health endpoint / actuator** | Each service exposes its own notifier; no `/health` aggregation. |
| **No structured metrics export** | Logs are debug-only (`appLog`/`authLog`); no Prometheus/OpenTelemetry. |
| **No cross-service correlation ID** | Requests across REST + SIGAA + Updater share no trace ID. |
| **No "backend actuator" concept** | The term "backend actuator" doesn't exist in this codebase — the closest is `UpdateController` checking GitHub Releases, but it's client-side only. |
| **No automatic health reporting to user** | UI only surfaces failures when user visits a screen that triggers a load. |

---

*Report generated from code inspection only — no live network calls or credentials used.*

# Cross-Isolate Session and Widget Synchronization Proposal (Revised)

**Status:** Design Review — Round 2 (Investigation & Proposal Only)  
**Scope:** Foreground session lifecycle (`AppState`), Android background launcher worker (`today_widget_sync.dart`), `ApiClient` token refresh, Android `ScheduleAppFunctionService`, and launcher widget publication (`HomeWidget`).

> **Revision Note (Round 2):** This revision supersedes the earlier split `acquire`/`release` `MethodChannel` lock and `Future.timeout()` design in Round 1. It addresses: (1) overlapping `login()`, `restore()`, `_loadAll()`, and `_runRecoveryCycle()` races via an in-memory `_authOperationTicket` paired with persistent `session_generation`; (2) stale result ordering and rotating refresh-token races across overlapping workers via a durable `widget_attempt_seq` and single-flight refresh gating; (3) lock-leak and timeout hazards by moving the critical section into a single atomic native Kotlin `mutex.withLock` command on Android; and (4) `SharedPreferences.Editor.commit()` durability vs `.apply()`.

---

## 1. Current Implementation and All Session Writers

### 1.1 Readers, Writers, and Removers of `session_json`

All session persistence uses `SharedPreferences` under key `'session_json'` (Android `FlutterSharedPreferences` key `'flutter.session_json'`):

1. **Foreground app (`lib/state/app_state.dart`):**
   - `restore()`: reads `_kToken` (`'session_json'`); removes it if malformed; calls `logout()` on `AuthFailure.sessionExpired` or `clearTodayWidget()` when missing/malformed.
   - `login()`: calls `_auth.login()`, `_persist()`, `_saveClassicCredentials()`, and `_loadAll()`. Has no concurrency guard or epoch check.
   - `_loadAll()`: awaits `getUserProfile()`, `getEnrollments()`, and `getSchedule()`; copies `api.session` (which `ApiClient._getRaw` may refresh on HTTP 401); calls `_persist()`; fires `unawaited(pushTodayWidget(...))` and `unawaited(synchronizeTodayWidgetBackgroundRefresh())`. Does not check `_sessionEpoch`.
   - `_persist()`: captures `_session` and awaits `SharedPreferences.getInstance()` before writing `_kToken`.
   - `logout()`: increments `_sessionEpoch++`, cancels `_classicRecovery`, removes `_kToken`, `_kClassicLinked`, `_kClassicPhoto`, clears `ClassicCredentialsStore` (`classic_username` and `classic_password` via two sequential `FlutterSecureStorage.write` calls), clears in-memory state, and fires `unawaited(clearTodayWidget())` and `unawaited(synchronizeTodayWidgetBackgroundRefresh())`.
   - `_runRecoveryCycle()` / `_onRecoverySuccess()`: `_runRecoveryCycle()` checks `epoch != _sessionEpoch` after `ensureAttached()` but **not** after `_classicRecovery.recover()`; `_onRecoverySuccess()` re-captures `_sessionEpoch` anew, allowing a post-logout recovery to re-publish `classicLinked = true`.
2. **Background launcher worker (`lib/integration/launcher/today_widget_sync.dart`):**
   - `initializeTodayWidgetBackgroundRefresh()` (called `unawaited` from `main()`) registers `todayWidgetCallbackDispatcher` on Android only.
   - `synchronizeTodayWidgetBackgroundRefresh()` cancels or registers periodic task `_uniqueWorkName` (`'studentPortalHourlyWidgetRefresh'`, 30-minute frequency, `ExistingPeriodicWorkPolicy.update`, `BackoffPolicy.exponential` with 10-minute delay).
   - `runTodayWidgetBackgroundRefresh()` runs in a separate headless `FlutterEngine` / Dart isolate inside the same Android OS process. It uses `prefs.reload()` + `isSessionStillCurrent()` / `persistRefreshedSessionIfAuthorized()` check-then-write guards before writing `session_json` or publishing widgets.
   - `clearTodayWidget()` removes `_sessionKey` (`'session_json'`) and calls best-effort `pushTodayWidget()`.
3. **Native Android AppFunction service (`android/app/src/main/kotlin/com/SPIGAA/SPIGAA/ScheduleAppFunctionService.kt`):**
   - Runs in the same Android OS process (`AndroidManifest.xml` specifies no `android:process`) on `Dispatchers.IO`.
   - Reads `"flutter.session_json"` from `"FlutterSharedPreferences"` and, on HTTP 401, `refreshSession()` POSTs `/oauth/token` and writes `"flutter.session_json"` via `.putString(...).apply()` with **no lock and no generation/logout check**.

### 1.2 Widget Publication Paths

- **Dart (`today_widget_sync.dart`):** `_pushTodayWidgetStrict()` writes `today_widget_json` via `HomeWidget.saveWidgetData`, calls `HomeWidget.updateWidget`, and invokes `_pushNextClassWidgetStrict()`, which writes `next_class_widget_cache` (`SharedPreferences`) and `next_class_widget_json` (`HomeWidget`). `markNextClassWidgetOffline()` reads/updates `next_class_widget_cache` and `next_class_widget_json`.
- **Android (`HomeWidgetPlugin.kt`, `TodayWidgetProvider.kt`, `NextClassWidgetProvider.kt`):** `HomeWidget.saveWidgetData` writes to `HomeWidgetPreferences` (separate from `FlutterSharedPreferences`) using `.apply()` and returns immediately; `HomeWidget.updateWidget` sends an asynchronous `ACTION_APPWIDGET_UPDATE` broadcast. Neither is cancellable once called.
- **iOS (`ios/TodayWidget/TodayWidget.swift`):** `TodayWidget.appex` runs in a separate OS process and reads `today_widget_json` and `next_class_widget_json` from App Group `UserDefaults` (`group.spigaa.spigaa*`). It has no `session_json` access and no background worker.

---

## 2. Verified Race Scenarios

1. **Overlapping `login(A)` -> `logout()` -> `login(B)`:** `login(A)` has no ticket/epoch guard; when `_auth.login(A)` resolves late, it overwrites `_session`, `_kToken`, `ClassicCredentialsStore`, and `_api`, resurrecting A or clobbering B. Overlapping `login(A)` and `login(B)` also interleave `ClassicCredentialsStore.save()`'s two sequential writes.
2. **Stale `_loadAll()` / `restore()` vs `logout()` or `login(B)`:** `_loadAll()` does not check `_sessionEpoch` after network calls; a slow `_loadAll()` overwrites `AppStatus.loggedOut` with `AppStatus.ready` and re-persists `_kToken`. A slow `restore()` that hits `AuthFailure.sessionExpired` calls `logout()` and wipes a newer `login(B)`.
3. **Stale `_runRecoveryCycle()`:** Because `_onRecoverySuccess()` re-captures `_sessionEpoch` instead of receiving the pre-recovery epoch, a `logout()` during `_classicRecovery.recover()` does not stop `_onRecoverySuccess()` from marking `classicLinked = true`.
4. **TOCTOU between `isSessionStillCurrent()` and `HomeWidget` / `session_json` writes:** `prefs.reload()` + check-then-write is non-atomic; `logout()` or `login(B)` can run between the check and the write. Additionally, `AppState.logout()` fires `unawaited(clearTodayWidget())`, which can race with an immediate `login(B)`.
5. **Overlapping workers / stale result ordering:** If Worker A (slow) and Worker B (fast) run in the same `session_generation`, B can publish newer data first and A can overwrite it with older data.
6. **Concurrent rotating refresh-token race:** Worker A, Worker B, `AppState`, or `ScheduleAppFunctionService.kt` can independently send `/oauth/token` with the same rotating refresh token and overwrite each other's newer tokens.
7. **Old worker failure after account switch:** An old worker catches an error and calls `markNextClassWidgetOffline()` after `login(B)`, marking B's widget offline.

---

## 3. Corrected Operation-Ticket and Session-Generation Model

Replace the disconnected `_sessionEpoch` with two clearly separated counters:

1. **`session_generation` (persistent `int` in `SharedPreferences` / `FlutterSharedPreferences`):**
   - Identifies the committed session/logged-out state on disk across all Dart isolates and Kotlin.
   - Incremented atomically inside the critical section on **every** committed boundary: `login()` commit, `logout()`, and malformed-session removal in `restore()`.
2. **`_authOperationTicket` (in-memory `int` in `AppState`, replacing `_sessionEpoch`):**
   - Synchronously incremented (`final ticket = ++_authOperationTicket;`) at the start of every foreground lifecycle operation: `login()`, `logout()`, `restore()`, `signInInstead()`, and `refresh()`.
   - Invalidates **uncommitted in-flight foreground operations** without holding any lock during network I/O.

### Foreground Lifecycle Rules
- **`login(username, password)`:**
  1. Synchronously capture `final ticket = ++_authOperationTicket;` and set `status = AppStatus.loading`.
  2. Run `await _auth.login(username, password)` **outside** the lock.
  3. On return (or error): if `ticket != _authOperationTicket`, **discard immediately** (do not mutate `_session`, `_api`, `ClassicCredentialsStore`, or `status`).
  4. Acquire the critical-section lock: re-check `ticket == _authOperationTicket`. If valid, atomically increment `session_generation` (`newGen = currentGen + 1`), write `session_json` + `session_generation`, and release lock.
  5. Acquire an in-memory credential gate (`_credentialsLock`) in `AppState`, re-check `ticket == _authOperationTicket`, and only then call `ClassicCredentialsStore.save(username, password)` (so an older `login(A)` save can never execute after a newer `logout()` cleanup), then invoke `_loadAll(expectedTicket: ticket, expectedGen: newGen)`.
- **`logout()`:**
  1. Synchronously bump `++_authOperationTicket` (immediately invalidating any pending `login()`, `restore()`, `_loadAll()`, or `_runRecoveryCycle()`), cancel `_classicRecovery`, clear in-memory state, and set `status = AppStatus.loggedOut`.
  2. **First**, acquire the critical-section lock (awaiting it—no network I/O is inside the lock): atomically increment `session_generation`, remove `session_json`, `_kClassicLinked`, `_kClassicPhoto`, and publish the logged-out widget snapshot. Persistent session invalidation completes *before* waiting on `ClassicCredentialsStore.clear()`.
  3. **Then**, under `_credentialsLock`, call `await _classicCredentials.clear()` so credential removal is serialized with any `login()` credential save.
- **`restore()` & `_loadAll(expectedTicket, expectedGen)`:**
  - `restore()` captures `ticket = ++_authOperationTicket`, reads `(gen, raw)` under the lock, and passes `(ticket, gen)` to `_loadAll()`. On error, `restore()` only calls `logout()` or `_restoreFailed()` if `ticket == _authOperationTicket`.
  - `_loadAll()` runs network calls **outside** the lock, checks `expectedTicket == _authOperationTicket` before mutating `AppState` fields, and acquires the lock to verify `expectedTicket == _authOperationTicket && currentGen == expectedGen` before persisting refreshed `api.session` and publishing widgets. Only after that succeeds does it set `status = AppStatus.ready` (if `expectedTicket == _authOperationTicket`).
- **`_runRecoveryCycle()` & `_onRecoverySuccess()`:**
  - Capture `ticket = _authOperationTicket` before `_classicRecovery.recover()` and pass `ticket` into `_onRecoverySuccess(expectedTicket: ticket)` (do not re-capture inside `_onRecoverySuccess`).

---

## 4. Strategy for Overlapping Workers and Token Refresh

### 4.1 Monotonic `widget_attempt_seq` for Publication Ordering
- Store a persistent monotonic integer `'widget_attempt_seq'` alongside `'session_generation'`.
- **Every** account-sensitive publication path participates in the same `(session_generation, widget_attempt_seq)` validation:
  - `runTodayWidgetBackgroundRefresh()` (`_pushTodayWidgetStrict` / `_pushNextClassWidgetStrict` / `markNextClassWidgetOffline`)
  - `AppState._loadAll()` (`pushTodayWidget`)
  - `AppState._onRecoverySuccess()` (`pushTodayWidget`, also gated on `expectedTicket == _authOperationTicket`)
  - `logout()` / `clearTodayWidget()` (`invalidateSessionAndClearWidgets` increments `session_generation`, superseding all in-flight attempts).
- At the start of any schedule-refresh flow (`runTodayWidgetBackgroundRefresh()` or `AppState._loadAll()`), inside the initial lock read, increment and persist `myAttemptSeq = currentAttemptSeq + 1`.
- Before publishing widget data (or marking offline on error) inside the final lock commit, verify **both**:
  1. `currentGen == capturedGen` (no logout or account switch occurred), **and**
  2. `currentAttemptSeq == myAttemptSeq` (no newer worker or foreground `_loadAll()` has started since this attempt began).
- **Latest-started-wins semantics (including when a newer attempt fails):**
  - If slow attempt `N` and newer attempt `N+1` both run in `session_generation = G`, `widget_attempt_seq` is `N+1`.
  - If attempt `N+1` succeeds, it publishes with `N+1`; when attempt `N` finishes later, it sees `currentAttemptSeq (N+1) != N` and discards its older result.
  - If attempt `N+1` **fails**, `widget_attempt_seq` remains `N+1`: attempt `N+1`'s failure handler calls `markNextClassWidgetOffline()` (since `currentGen == G && currentAttemptSeq == N+1`), marking the last good cached schedule offline, while older attempt `N` still sees `currentAttemptSeq != N` and is rejected rather than overwriting with stale data.

### 4.2 Single-Flight Token Refresh Gating
- All app refresh callers—`ApiClient` (used by both foreground `AppState` and `runTodayWidgetBackgroundRefresh()`) and `ScheduleAppFunctionService.kt`—participate in the same coordination mechanism.
- `ApiClient` (`lib/data/api_client.dart`) remains pure Dart by accepting an optional `Future<Session> Function(Session current)? refreshGate` callback:
  - In `AppState` and `runTodayWidgetBackgroundRefresh()` on Android, `refreshGate` delegates to `SessionCoordinator`'s single-flight gate.
  - On non-Android platforms and in standalone `tool/` CLI diagnostic scripts (which have no Flutter/Android plugins and do **not** participate in Android coordination), `refreshGate` defaults to `auth.refresh(session)`.
- On Android, `SessionCoordinator` (shared by `MainActivity`, WorkManager's engine, and `ScheduleAppFunctionService.kt`) keys the single-flight gate by `(capturedGen, expectedRefreshToken)`:
  - Before calling `POST /oauth/token`, a caller checks `beginRefresh(capturedGen, expectedRefreshToken)`.
  - If `currentGen != capturedGen`, abort immediately (`SessionInvalidated`).
  - If `flutter.session_json` already has a newer refresh token for `capturedGen`, return that newer `Session` without hitting `/oauth/token`.
  - If another caller in the process is already refreshing `expectedRefreshToken`, wait on its in-flight `CompletableDeferred` instead of issuing a second `/oauth/token` request.
  - Otherwise, this caller is the single-flight owner: it performs the HTTP refresh **outside** `mutex`, then calls `completeRefresh(capturedGen, expectedRefreshToken, newSession)` which commits under `mutex.withLock` (if `currentGen == capturedGen`) and wakes all waiters.
  - **Engine-detach safety:** If a Dart engine detaches while holding the single-flight refresh owner slot, `onDetachedFromEngine` fails that `CompletableDeferred` with an exception so waiting callers are never stranded.

---

## 5. Safe Lock Ownership and Release Model (Superseding Round 1)

### Why Round 1's Split `acquire` / `release` + `Future.timeout()` Is Rejected
- `MethodChannel.invokeMethod('acquire').timeout(...)` in Dart **does not cancel** the Kotlin coroutine blocked on `mutex.lock()`. If Dart times out, Kotlin still acquires the lock later and **leaks it permanently**.
- Releasing a lock after a Dart timeout on `HomeWidget` calls would allow `logout()` or another worker to run while the native `SharedPreferences` / `AppWidgetManager` call is still mutating state.
- `kotlinx.coroutines.sync.Mutex` is **non-reentrant**; nested `MethodChannel` calls while holding the lock would deadlock.

### Corrected Design: Atomic Native Critical-Section Commands on Android
Instead of exposing `acquire` and `release` to Dart, the local `FlutterPlugin` (`packages/spigaa_session_lock/`, registered in `pubspec.yaml` so `GeneratedPluginRegistrant` attaches it to **both** `MainActivity` and WorkManager's background `FlutterEngine`) exposes **self-contained, non-reentrant leaf commands** backed by `SessionCoordinator.mutex.withLock { ... }` on `Dispatchers.IO`:

1. `readAndBeginAttempt()` -> under `mutex.withLock`: reads `(gen, attemptSeq, sessionJson)`, optionally increments `attemptSeq`, commits, and returns `{gen, attemptSeq, sessionJson}`.
2. `commitSessionAndWidgets(expectedGen, expectedAttemptSeq, newSessionJson?, expectedOldSessionJson?, todayWidgetJson?, nextClassWidgetJson?, nextClassCacheJson?)` -> under `mutex.withLock`: validates `gen` and `attemptSeq`, commits `FlutterSharedPreferences` and `HomeWidgetPreferences`, and sends `AppWidgetManager` broadcast.
3. `invalidateSessionAndClearWidgets(todayWidgetJson, nextClassWidgetJson, nextClassCacheJson)` -> under `mutex.withLock`: increments `gen`, removes `flutter.session_json` / classic flags, commits `FlutterSharedPreferences` and `HomeWidgetPreferences`, and sends `AppWidgetManager` broadcast.
4. `markOfflineIfCurrent(expectedGen, expectedAttemptSeq)` -> under `mutex.withLock`: validates `gen` and `attemptSeq`, updates `next_class_widget_cache` and `next_class_widget_json`, and sends `AppWidgetManager` broadcast.

**Why this cannot leak or deadlock:**
- **No Dart-held lock:** Dart never holds the native mutex across `await` points, exceptions, or `onDetachedFromEngine`. Kotlin's `mutex.withLock` always releases in `finally`.
- **No timeout-induced races:** No timeout is used to break the lock; native operations perform only fast local I/O (no network calls).
- **No main-thread ANR:** `onMethodCall` dispatches to a `CoroutineScope(SupervisorJob() + Dispatchers.IO)` and replies via `MethodChannel.Result` only if the engine is still attached.
- **No reentrancy:** Leaf commands never call back into Dart or re-acquire `mutex`.

---

## 6. Storage Atomicity and Durability Guarantees

- **Resolved package versions (`pubspec.lock`):** `shared_preferences: 2.5.6`, `shared_preferences_android: 2.5.5`, `home_widget: 0.10.0`, `workmanager: 0.10.10`, `flutter_secure_storage: 11.2.0`, `path_provider: 2.1.6`.
- **Current behavior:** Both `shared_preferences_android` (`LegacySharedPreferencesPlugin`, `2.5.5`) and `home_widget` (`HomeWidgetPlugin.kt`, `0.10.0`) use `SharedPreferences.Editor.apply()`, which updates in-memory state synchronously, queues an asynchronous background write, and returns before disk I/O finishes. Separate Dart `setInt` / `setString` calls can also tear across keys on crash.
- **Improved guarantee on Android:** Performing all `FlutterSharedPreferences` updates (`flutter.session_generation`, `flutter.widget_attempt_seq`, `flutter.session_json`) in **one single `Editor.commit()` batch** inside `SessionCoordinator.mutex.withLock` on `Dispatchers.IO` blocks that I/O coroutine until `SharedPreferencesImpl` completes its XML write, keeping those three keys consistent together and preventing lost in-flight `.apply()` writes on clean return.
- **Honest crash-safety boundaries:**
  - *In-process concurrency:* Guaranteed by `SessionCoordinator.mutex.withLock` (Android) / `AsyncMutex` (iOS/Desktop).
  - *Crash / `SIGKILL` durability:* Android `SharedPreferencesImpl.commit()` does **not** provide SQLite/WAL-level `fsync` transactionality; an abrupt `SIGKILL` or power loss mid-write can still leave XML state incomplete.
  - *Cross-store consistency (`FlutterSharedPreferences` vs `HomeWidgetPreferences` / `UserDefaults`):* **Not** transactional across two separate files (`HomeWidgetPlugin` also uses `.apply()` unless `SessionCoordinator` writes `HomeWidgetPreferences` with `.commit()` directly); mitigated by `AppState.restore()` / `clearTodayWidget()` on next launch.

---

## 7. Critical-Section Boundaries

- **Inside `SessionCoordinator.mutex.withLock` (Android) / `AsyncMutex` (iOS/Desktop):**
  - Reading `(session_generation, widget_attempt_seq, session_json)` and bumping `widget_attempt_seq`.
  - Committing `login()` (`session_generation++` + `session_json`).
  - Committing `logout()` / malformed `restore()` (`session_generation++` + remove `session_json` + logged-out widget write).
  - Persisting refreshed `session_json` + publishing `TodayWidget` / `NextClassWidget` (gated on `gen` and `attemptSeq`).
  - Marking `NextClassWidget` offline (gated on `gen` and `attemptSeq`).
  - `ScheduleAppFunctionService.kt` reading `(gen, session_json)` and committing refreshed `session_json`.
- **Strictly Outside the Lock:**
  - All HTTP requests (`_auth.login`, `ApiClient.getUserProfile`, `getEnrollments`, `getSchedule`, `auth.refresh`, `ScheduleAppFunctionService` HTTP calls).
  - SIGAA WebView recovery (`_classicRecovery.recover()`) and `Workmanager` scheduling calls.

---

## 8. Platform Compatibility

- **Android (`armv7`, `arm64`, `x86_64`):** Multi-engine (`MainActivity` + WorkManager headless `FlutterEngine` + `ScheduleAppFunctionService.kt`) in one OS process. Uses local `FlutterPlugin` (`SessionCoordinator` Kotlin `Mutex` + batched `.commit()`).
- **iOS (sideloaded):** Single `FlutterEngine`; `TodayWidget.appex` is read-only over App Group `UserDefaults` with no `session_json` access. Uses pure-Dart `AsyncMutex` + `session_generation` + `_authOperationTicket`.
- **Linux (`x86_64`), Windows (`x86_64`), macOS (`x86_64`, `arm64`):** Currently foreground-only (WorkManager is Android-only). Uses pure-Dart `AsyncMutex` + `session_generation` + `_authOperationTicket`. If a future desktop daemon runs in a separate OS process, it must use OS-level IPC or `flock` / `LockFileEx`, not `AsyncMutex`.

---

## 9. Deterministic Regression Test Plan

All tests use `Completer<void>` barriers, `MockClient`, fake storage/publication channels, and explicit tickets/generations (zero `Future.delayed` sleeps):

### Dart Unit / Widget Tests (with fake `SessionWidgetCoordinator`)
1. **Older `login(A)` finishing after `login(B)`:** Pause `_auth.login(A)` on a `Completer`; run `login(B)` to completion; complete `_auth.login(A)`. Assert `_session`, `session_json`, `ClassicCredentialsStore`, and `AppStatus.ready` belong to B.
2. **Logout while authentication is pending:** Pause `_auth.login(A)`; run `logout()`; complete `_auth.login(A)` (both success and error cases). Assert `AppStatus.loggedOut`, `session_json == null`, and logged-out widget state.
3. **Old `_loadAll()` finishing after `logout()` and `login(B)`:** Pause `_loadAll()` for A on `getSchedule()`; run `logout()` then `login(B)`; resume A's `getSchedule()`. Assert A does not overwrite `_session`, `userProfile`, `status`, or widgets.
4. **Worker A finishing after Worker B published newer data:** Start Worker A (`attemptSeq = 1`) and pause on `getSchedule()`; run Worker B (`attemptSeq = 2`) to completion; resume Worker A. Assert Worker A aborts publication and B's schedule remains published.
5. **Two workers refreshing the same rotating token:** Start two workers with `refresh_token_0`; verify the single-flight gate issues only **one** `POST /oauth/token` and both receive `refresh_token_1` (or the second aborts cleanly if invalidated).
6. **Logout after validation, before native widget publication completes:** Using a barrier inside the fake native commit/publication boundary, verify `logout()` waits for the in-flight critical section (or runs before it) and leaves the logged-out widget state final.
7. **Old worker failure attempting to mark newer account B offline:** Pause Worker A on `getEnrollments()`; switch to account B; fail A with HTTP 500. Assert `markNextClassWidgetOffline()` is skipped and B's `next_class_widget_cache` has `offline: false`.

### Android Native Kotlin / Instrumentation Tests
8. **Engine detachment / exception while `Mutex` is active:** Cancel/detach a `FlutterEngine` mid-single-flight refresh and throw inside `commitSessionAndWidgets`; assert `SessionCoordinator.mutex` is unlocked and subsequent `ScheduleAppFunctionService` / `MainActivity` calls succeed.
9. **Process interruption / batched commit:** Verify `Editor.commit()` writes `flutter.session_generation`, `flutter.widget_attempt_seq`, and `flutter.session_json` in a single `SharedPreferences` transaction, and verify recovery when `HomeWidgetPreferences` lags behind `FlutterSharedPreferences`.

---

## 10. Implementation Sequence and Likely Files

1. **Local plugin (`packages/spigaa_session_lock/` + `pubspec.yaml`):** Implement `SessionCoordinator` (`Mutex`, single-flight refresh gate, batched `FlutterSharedPreferences.commit()`, `HomeWidgetPreferences.commit()`, `AppWidgetManager` broadcast) and `FlutterPlugin` (`onAttachedToEngine` / `onDetachedFromEngine`).
2. **Dart coordinator (`lib/integration/launcher/session_coordinator.dart`):** Unified interface delegating to `spigaa/session_lock` on Android and `AsyncMutex` + `SharedPreferences` on iOS/Desktop/tests.
3. **Foreground lifecycle (`lib/state/app_state.dart`):** Replace `_sessionEpoch` with `_authOperationTicket` + `session_generation` checks across `login()`, `logout()`, `restore()`, `_loadAll()`, and `_runRecoveryCycle()`/`_onRecoverySuccess()`. Serialize `ClassicCredentialsStore` save/clear.
4. **Background worker (`lib/integration/launcher/today_widget_sync.dart`):** Route startup read, token refresh gating, final commit, `clearTodayWidget()`, and offline marking through `SessionCoordinator` using `(gen, attemptSeq)`.
5. **Native AppFunction (`android/app/src/main/kotlin/com/SPIGAA/SPIGAA/ScheduleAppFunctionService.kt`):** Acquire `SessionCoordinator` for reading `(gen, session_json)` and single-flight refresh + commit.
6. **Tests (`test/today_widget_sync_test.dart`, `test/logout_test.dart`, `test/session_restore_test.dart`, Android unit tests):** Add deterministic barrier tests from Section 9.

---

## 11. Remaining Limitations

1. **Cross-store atomicity (`FlutterSharedPreferences` vs `HomeWidgetPreferences` / `UserDefaults`):** An OS `SIGKILL` *between* committing `FlutterSharedPreferences` and `HomeWidgetPreferences` inside `SessionCoordinator` can still leave widget data temporarily out of sync with `session_json` until the next launch (`restore()`) or refresh.
2. **External `Workmanager` cancellation:** Android WorkManager may still schedule or stop a worker while `AppState.logout()` is running; `session_generation` prevents stale writes, though an already-running HTTP request still runs until completion/timeout unless wired to `Workmanager` cancellation.
3. **Future multi-process desktop daemon:** If desktop later introduces a separate daemon process, `AsyncMutex` will not span processes and will require OS-level `flock`/`LockFileEx` or single-owner daemon IPC.

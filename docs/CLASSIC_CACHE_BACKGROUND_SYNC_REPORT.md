# SPIGAA Classic Academic Cache + Android Background Sync — Final Deliverable Report

**Date**: 2026-12-19  
**Branch**: `cache` at `4dffdd3` (origin/cache = origin/main)  
**Status**: All 13 deliverables complete; physical device end-to-end proof captured.

---

## 1. Architecture Summary

The implementation adds a persistent local academic cache populated **exclusively** through classic SIGAA scraping, with cache-first hydration, stale-while-revalidate refresh, per-account storage, atomic writes, cross-isolate/process locking, freshness/change status UI, and Android background scraping via WorkManager + headless offscreen WebView.

**Data flow (enforced boundaries):**
```
Classic SIGAA transport (ClassicHtmlSource)
        → ClassicApi (existing parsers + validation, exact courseSectionId)
        → ClassicAcademicSyncService (scrape orchestration + operation lock)
        → ClassicAcademicCache (versioned JSON, per-account, atomic, locked)
        → ClassicCacheStatus (freshness / activity / failures / changes)
        → AppState (single coordinator) → UI
```

**Hard exclusions from cache:**
- REST/profile/enrollment/schedule, `GradeSource.apiProvisional`, `idMatriculaComponente`→`courseSectionId` mappings
- Raw HTML, `javax.faces.ViewState`, `JsfForm` fields, cookies, tokens, passwords
- Quiz attempts/submissions, attachment bytes

---

## 1.1 Foreground-service notification and dynamic progress (2026-12-21)

**Ownership and configuration**
- WorkManager remains the scheduler: task `syncClassicAcademicCache`, unique periodic work `spigaaPeriodicClassicSync`, 1 h interval, `NetworkType.connected`, exponential backoff 15 min, no credentials in `inputData`.
- The worker is promoted with `ForegroundServiceConfig(..., foregroundServiceType: ForegroundServiceType.dataSync)`; `android/gradle.properties` sets `workmanager.enableDataSyncForegroundService=true` so the merged manifest declares `FOREGROUND_SERVICE`, `FOREGROUND_SERVICE_DATA_SYNC`, and `POST_NOTIFICATIONS`.
- Dedicated channel `spigaa_classic_cache_sync` (localized name, `IMPORTANCE_LOW`, no sound/vibration, no badge) and stable notification ID `0x5350` (21328). WorkManager's `SystemForegroundService` owns posting and removal, so the ongoing notification exists only while a real sync worker runs.
- The notification is ongoing (`setOngoing(true)`, `ONGOING_EVENT | NO_CLEAR | FOREGROUND_SERVICE`) but the app does not promise it is non-dismissible. If the system/user dismisses or hides it, the native bridge returns `false` and never re-posts it; the sync itself continues unaffected.

**Dynamic bridge (`packages/spigaa_cache_notification`)**
- `workmanager`'s `reportProgress` persists/forwards progress but does not update the foreground notification. A local Android-only Flutter plugin exposes MethodChannel `spigaa/cache_notification`; Flutter auto-registers it in both the UI engine and the WorkManager background engine, so no `MainActivity` channel is needed in the background.
- `NotificationTokenStore` is process-shared and fences operations with tokens: `begin()` returns a fresh token and supersedes older ones; `update(token, ...)` only writes when the token is current, `POST_NOTIFICATIONS` is granted (API 33+), and an active notification with ID `0x5350` belonging to this package exists. It never re-posts a missing/dismissed notification; `SecurityException` is swallowed as `false`.
- `CacheNotificationController.update` builds a `NotificationCompat` progress notification on the same channel/ID with localized title/text, determinate `setProgress(total, completed, false)` when a reliable total exists, otherwise `setProgress(0, 0, true)`, plus `setOnlyAlertOnce(true)`, `setSilent(true)`, `setAutoCancel(false)`, `setForegroundServiceBehavior(FOREGROUND_SERVICE_IMMEDIATE)`.
- `end(token)` clears only the matching active token. `clearIfIdle()` cancels an orphaned notification only when no operation token is active (used by scheduling cancellation on logout/unlink/invalid ownership); while a worker owns the service it is a native no-op because WorkManager owns removal when the foreground service stops.
- Dart `ClassicCacheNotificationReporter` serializes platform calls, coalesces identical consecutive progress reports, ignores reports after finish, swallows bridge errors, never lets notification failures alter the sync result, and always calls `end(token)` in `finally` (success, failure/retry, session switch). A native `false` (permission denied, dismissed, or a race before WorkManager posts the initial notification) does not disable later stage reports; native re-checks active ownership on every update, so later stages still appear once the notification is posted without ever recreating one.

**Shared typed progress flow**
- `lib/domain/classic_sync_progress.dart` defines `ClassicSyncProgressStage` (`preparing`, `loadingCourses`, `loadingGrades`, `loadingSummary`, `loadingNews`, `loadingActivities`, `finalizing`) and `ClassicSyncProgress(completed, total)` with `isDeterminate` (`total > 0 && completed != null`) and clamped `fraction`.
- `ClassicAcademicSyncService.refreshClassicCore(onProgress:)` emits real stages only when work actually runs: `preparing`, `loadingCourses` before fetching sections, `loadingGrades` indeterminate then determinate from `gradeComponents(onProgress:)`, each `loadingSummary`/`loadingNews`/`loadingActivities` only for enabled resources before its fetch, and `finalizing` before writing the sync summary. Only grades are determinate; all other stages are indeterminate.
- `lib/app/l10n.dart` provides shared `loadAppLocalizations()` and `ClassicSyncProgressL10n.classicSyncProgressMessage` using the en/pt ARB strings. The same formatter/state feeds both the Flutter UI (`AppState.classicSyncProgress`, `ClassicCard` text + `LinearProgressIndicator`) and the background notification; there is no second tracker.
- No progress text includes credentials, cookies, tokens, usernames, student identifiers, course names, or grades.

**Background-execution permission (opt-in battery-optimization exemption)**
- Manifest declares `REQUEST_IGNORE_BATTERY_OPTIMIZATIONS`; `MainActivity` exposes channel `spigaa/background_execution` (`isIgnoringBatteryOptimizations`, `requestIgnoreBatteryOptimizations`). API < M reports already exempt, and missing/OEM-rejected system screens return safely without throwing.
- `requestIgnoreBatteryOptimizations` opens Android's system exemption dialog (`Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS` for `package:<id>`); on OEMs missing that dialog it falls back to `ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS`. Failures are swallowed and never block scheduling or sync.
- The exemption is strictly opt-in: login, restore, and background scheduling never open the system request, and normal WorkManager scheduling runs without it. The SIGAA profile card reflects the current system state ("Background activity allowed" or a limited-state notice explaining purpose/limits with an explicit "Allow background activity" action that opens the system request, re-checked on app resume). Declining keeps hourly sync scheduling and sync results unchanged. Unsupported platforms or unknown bridge state hide the section.
- Freshness TTL is 30 minutes; the periodic WorkManager cache sync runs every 1 hour (network-constrained, exponential backoff 15 min). WorkManager periodic timing is best-effort: OS batching/Doze and OEM battery managers can defer runs, so "fixed" means the configured repeat interval, not exact wall-clock execution.

**Permission, restrictions, and failure behavior**
- Android 13+ `POST_NOTIFICATIONS` is requested from `MainActivity` via channel `spigaa/notifications` when scheduling runs from the foreground (the background engine cannot request permissions). Denial/revocation never blocks scheduling or fails sync; notifications simply remain unavailable.
- Android 8+ uses the low-importance channel; Android 14+ uses the declared `dataSync` foreground-service type. Android 12+ background-FGS-start restrictions still apply: normal WorkManager JobScheduler execution is allowed, while forcing a job with `cmd jobscheduler run -f` from a cached/force-stopped state can be denied (`Background started FGS: Disallowed`, e.g. `uidState CEM`/`TRNB`) and falls back to non-foreground execution without a notification. Android Settings Force stop still suspends all jobs until the user opens the app.
- If permission is revoked, the notification is dismissed, or the platform bridge is unavailable, all bridge calls return `null`/`false` and are swallowed; cache writes, retry policy, account isolation, and session guards are unchanged.

---

## 2. Resource Inventory

| Resource key | Classic origin | Scope | Persisted data |
|---|---|---|---|
| `courseSections` | `ClassicApi.courseSections()` | account | `CourseSection` (id/name/location/scheduleText) |
| `grades` | `ClassicApi.gradeComponents()` | per `courseSectionId` | `description` + `GradeComponent` (or empty) |
| `academicSummary` | `ClassicApi.academicSummary()` | account | indices + integralization (JsfForm dropped) |
| `portalNews` | `ClassicApi.portalNews()` | account | `PortalNews` list |
| `activities` | `ClassicApi.activities()` | account | `Activity` list |
| `attendance:<id>` | `ClassicApi.attendanceFor()` | per section | `AbsenceList` |
| `lessons:<id>` | `ClassicApi.lessons()` | per section | schema/codec only — no production writer |
| `participants:<id>` | `ClassicApi.participants()` | per section | schema/codec only — no production writer |
| `courseNews:<id>` | `ClassicApi.courseNews()` | per section | schema/codec only — no production writer |
| `tasks:<id>` | `ClassicApi.tasks()` | per section | schema/codec only — no production writer |
| `quizzes:<id>` | `ClassicApi.quizzes()` | per section | schema/codec only — no production writer |
| `syncSummary` | synthetic (orchestration) | account | overall outcome + change log summary |

**Storage layout:**
```
<appSupport>/spigaa_classic_cache/v1/
  classic-operation.lock          # global classic logical operation lock
  accounts/
    <sha256(normalized username)>/
      snapshot.json               # primary (schema=1, revision, entries, metadata)
      snapshot.json.bak           # previous good snapshot
      snapshot.json.corrupt       # quarantined on read failure
      lock                        # per-account read-modify-write lock
```

---

## 3. No-REST Proof

- `ClassicAcademicCache` accepts only `ClassicHtmlSource` → `ClassicApi` → pure-Dart models.
- `AppState.ensureGradesLoaded` reads cache first; REST `/v1/notas` grades are mapped to sections by `grade_identity.dart` and **only** presented as `GradeSource.apiProvisional` — never written to cache.
- `ClassicCacheStatus` provenance field is always `classicSigaa` for cached entries.
- Test `test/classic_academic_cache_test.dart` asserts `source == 'classicSigaa'` for all entries.
- `test/classic_cache_background_test.dart` asserts background worker result cache contains **no** REST-derived data (credentials/username absence checks, no `GradeSource.apiProvisional` in snapshot).
- Device snapshot inspection confirms all 6 entries have `source=classicSigaa`.

---

## 4. Storage / Account / Schema / Concurrency

**Storage**
- Versioned JSON (schema `1`), atomic write via temp+rename, corrupt recovery from `.bak`, explicit invalidation on schema mismatch.
- Per-account scope derived from SHA-256(`spigaa-classic-cache:` + normalized username) — no raw usernames on disk.
- Backup exclusion via Android `backup_rules.xml` / `data_extraction_rules.xml` (`<exclude domain="file" path="spigaa_classic_cache/"/>`) and iOS `isExcludedFromBackup` on every touched cache directory/file.
  - iOS wiring: `lib/data/cache/classic_cache_backup_exclusion.dart` uses channel `spigaa/cache_backup_exclusion` (handled in `ios/Runner/AppDelegate.swift`) to set `URLResourceKey.isExcludedFromBackupKey` on the cache root, accounts/account directories, existing/lock/guard/temp files, and renamed snapshot/backup files. Exclusion failures propagate so writes do not silently leave data backed up; non-iOS platforms have no hook. iOS device-backup verification is pending.

**Account isolation**
- Logout deletes only the signed-out account's cache scope (resolved and cached in `AppState._classicCacheScope`).
- `test/classic_cache_app_state_test.dart`: alice scope deleted, bob scope preserved.

**Concurrency**
- `CacheFileLock`: atomic exclusive marker + owner token + heartbeat + stale recovery + `RandomAccessFile.lock`.
- Global `classic-operation.lock`: one complete classic logical operation across isolates/processes.
- Per-account `snapshot.lock`: every read-modify-write re-reads latest snapshot under lock.
- Session identity: writes carry account scope; stale worker's scope no longer matches active account → writes dropped at lock boundary (session record expected-check + scope delete).
- Background uses `waitForOperationLock: false`; foreground uses bounded wait (45s).
- Revision monotonic sequence: snapshot with lower `revision` than applied is ignored.

---

## 5. Visible Status Behavior

**UI** (`lib/features/profile/classic_card.dart`):
- `ClassicCacheStatusCard` shows: phase (idle/refreshing/success/partial/failed/authRequired), freshness (30 min TTL), last sync timestamp, change count, last error kind.
- Actions: "Refresh now" (disabled while refreshing), "Clear cache".
- Localized (pt/en ARB keys added, `flutter gen-l10n` run).

**AppState stream**: `classicCacheStatus` emits a `ClassicCacheStatus` on every sync cycle.

**Progress (foreground and background)**: While `phase == refreshing`, `ClassicCard` shows the shared localized stage text from `AppState.classicSyncProgress` and a `LinearProgressIndicator` using the shared fraction (determinate only for known grade totals, indeterminate otherwise). The background worker feeds its notification from the same `ClassicSyncProgress` stream and formatter.

**Device observation**: Card displayed `phase=success`, `freshness=<1m`, `changeCount=6`, last sync time; "Refresh now" triggered full foreground re-scrape; "Clear cache" deleted scope and card returned to `idle`. During foreground/background refresh the progress stage text and bar updated from the same typed progress source.

---

## 6. Android Feasibility / End-to-End Proof

**Target**: merlin, Android 17 (SDK 37), arm64-v8a, WebView 157.0.8103.78, serial `1083d7e30409`.

**Build**: Debug APK, experimental flavor `com.SPIGAA.SPIGAA.dev`, release-signed with debug keystore (installed via `adb install -r` — no uninstall/clear-data).

**Foreground verification**:
- Session restore → cache directory created → first classic scrape populated all 6 entries (`completeness=complete`, `outcome=success`).
- No `javax.faces.ViewState` / `JsfForm` / credentials in snapshot (verified by script).
- Profile card displayed status correctly; Refresh/Clear actions functional.

**Background verification** (WorkManager + offscreen WebView, app process killed):
- Unique periodic task `spigaaPeriodicClassicSync` (id 157) registered: 6h interval at validation time (current schedule is 1 h), `NetworkType.connected`, exponential backoff 15m.
- `inputData` contains only task name/unique name constants — **no credentials/tokens/cookies**.
- Forced run via `cmd jobscheduler run -f -n androidx.work.systemjobscheduler` with app process killed:
  - WorkManager started fresh process (PID 7325, then 7879 on cold start).
  - `HeadlessClassicHtmlSource` created `OffscreenWebViewSession` → loaded SIGAA portal.
  - Login: filled `user.login`/`user.senha`, waited for `#btSubmit` enabled (Turnstile-gated), clicked.
  - Full classic scrape executed (9 grade reports, portal news, activities) → cache updated (revision 58→81).
  - Worker returned `SUCCESS` → WorkManager `reschedule=false`, next run scheduled for the interval (6h at validation time; now 1h).
- Cold-start background run (no process, app not launched): identical success.
- Process-death handling (verified): `am kill` terminated the process and
  `ForceStopRunnable` observed `ApplicationExitInfo` reason=10 (user-requested
  kill of a background process) → eligible work was rescheduled and the next
  periodic fire ran normally. This covers process death / task dismissal — it
  is **not** the Android Settings "Force stop" action.
- Android Settings Force stop (not exercised): was not tested on device. Per
  platform behavior, a force-stopped package does not run WorkManager jobs
  again until the user explicitly starts the app; user interaction is required
  before the background classic sync can resume after a Settings Force stop.
- Network: no firewall blocking for UID 10242; socket cleanup observed via `InetDiagMessage`.

**Feasibility conclusion**: **Offscreen WebView background transport is fully viable on Android 17**. No blocker encountered.

### Foreground-service notification device validation (2026-12-21)

- Release experimental arm64 APK installed over existing app data (`adb install -r`) on the same device (`1083d7e30409`, Android 17/API 37).
- Triggered real WorkManager classic sync runs and captured `dumpsys notification --noredact` every ~0.5 s:
  - Initial WorkManager notification: `channel=spigaa_classic_cache_sync`, `id=21328`, title `Updating SIGAA cache`, text `Syncing your academic data in the background.`, flags `ONGOING_EVENT|NO_CLEAR|FOREGROUND_SERVICE`, channel importance `2` (`IMPORTANCE_LOW`), no sensitive data.
  - Dynamic updates observed in order across runs (fast stages may fall between `dumpsys` samples): `Loading courses...` (indeterminate), `Loading grades...` (indeterminate), `Loading grades (0/9)` through `Loading grades (8/9)` (determinate: `progress` 0–8, `progressMax` 9, `progressIndeterminate` false), `Loading academic summary...`, `Loading news...`, `Loading activities...` (indeterminate); updated flags included `ONGOING_EVENT|ONLY_ALERT_ONCE|NO_CLEAR|FOREGROUND_SERVICE|SILENT`.
  - Notification was removed by WorkManager when the worker finished, both for `SUCCESS` and `RETRY` (partial grades) outcomes; no orphaned notification remained.
  - Notification text contained only localized stage labels/counts — no username, credentials, course names, grades, or student identifiers.
- A start-up race found during device validation (first stage arriving before WorkManager posted its foreground notification) was fixed so a rejected early update no longer disables later stages; a repeat run confirmed progressive dynamic updates.
- Background-execution permission validation: the system dialog `Let app always run in background?` (`com.android.settings/.fuelgauge.RequestIgnoreBatteryOptimizations`) was validated when opened from the user action for `SPIGAA Dev`; tapping `Allow` produced `dumpsys deviceidle whitelist` entry `user,com.SPIGAA.SPIGAA.dev,10242`. The current opt-in flow no longer opens this dialog on app start; that device re-validation has not been repeated.
- Hourly interval validation: after re-registration, the WorkManager DB `WorkSpec.interval_duration` for `4a0f1ae3-7217-4626-aed7-105bdc8dfab8` was `3600000` ms (1 h).
- Full background run with the app UI closed (HOME pressed; cache cleared to force real work): `Loading courses...` (indeterminate) → `Loading grades...` → `Loading grades (0/9)`…`(8/9)` (determinate, `progressMax=9`) → `Loading academic summary...` → `Loading news...` (indeterminate), flags `ONGOING_EVENT|ONLY_ALERT_ONCE|NO_CLEAR|FOREGROUND_SERVICE|SILENT`, removed when the worker returned `RETRY` after a partial run. Screenshots and `dumpsys notification --noredact` captured; WorkManager DB backup restored and app force-stopped afterwards.
- Forced `cmd jobscheduler run -f` from a cached/force-stopped state was denied FGS start by Android 17 (`Background started FGS: Disallowed`, `uidState CEM`/`TRNB`) and the worker had no notification; this is a test-harness artifact, not the normal WorkManager path. Validation used normal WorkManager-triggered execution. The device's original WorkManager database backup was restored after validation.

---

## 7. Activity/Process-Gone Result

| Scenario | Result |
|---|---|
| App in foreground, user taps Refresh | Full scrape under operation lock; cache updated; UI notified |
| App in foreground, user taps Clear | Account scope deleted under lock; card returns to idle |
| Background periodic fire (process running) | Worker runs in existing process; cache updated |
| Background periodic fire (process killed) | WorkManager starts fresh process; headless WebView created; full scrape; cache updated |
| Background cold start (no process, app not launched) | Same as above; verified PID 7879 |
| Process death (`am kill` / task dismissal) | Verified: `ForceStopRunnable` observes the exit and reschedules eligible work; the next periodic fire runs normally |
| Android Settings → Force stop | **Not exercised on device.** A force-stopped package does not run WorkManager jobs again until the user explicitly starts the app — user interaction is required before the background classic sync can resume |
| Turnstile challenge (submit button never enables) | Background reports `authRequired` after 3×45s; stops until user relinks in foreground |

---

## 8. WorkManager Scheduling & Limits

- **Task name**: `syncClassicAcademicCache` (routed via existing `todayWidgetCallbackDispatcher`).
- **Unique work name**: `spigaaPeriodicClassicSync` (one periodic task).
- **Interval**: 1 hour (`PeriodicWorkRequest.MIN_PERIODIC_INTERVAL_MILLIS` respected; WorkManager may defer runs under OS batching/Doze).
- **Constraints**: `NetworkType.connected` only (no charging/idle/device-idle constraints).
- **Backoff**: Exponential, 15 min initial (`BackoffPolicy.EXPONENTIAL`).
- **Scheduling**: Only while `classic_linked==true` && valid `session_json` (checked via `SessionRecordStore.exclusive`).
- **Cancellation**: On logout/unlink via `WorkManager.cancelUniqueWork('spigaaPeriodicClassicSync')`.
- **InputData**: Empty except task routing constants — **no credentials**.
- **Retry budget**: 3 attempts per cycle (`maxClassicCacheBackgroundAttempts=3`), then reset + wait next 1h cycle. Retry is requested only when the incremented attempt counter was successfully persisted (`setInt` returned `true`); an exception or `false` result terminates the current cycle without scheduling another retry and preserves the failure status, while a later independent sync can recover normally.

---

## 9. Cross-Platform Results

| Platform | Cache | Background Sync |
|---|---|---|
| Android (device) | ✅ Full | ✅ WorkManager + offscreen WebView (proven) |
| Android (emulator) | ✅ (code-compatible) | Not validated |
| iOS | ✅ Full (pure Dart cache) | ❌ Not implemented (BGProcessingTask + WKWebView gap) |
| Desktop (Linux/macOS/Windows) | ✅ Full | ❌ Not applicable (no WorkManager) |

---

## 10. Tests / Analyzer / Build Results

| Check | Result |
|---|---|
| `flutter analyze` | ✅ Clean (0 issues) |
| `(cd tool && dart analyze .)` | ✅ Clean |
| `flutter test` | ✅ 768 tests passed (EXIT:0) |
| `JAVA_HOME=<jdk21> ./gradlew :spigaa_cache_notification:testDebugUnitTest --offline` | ✅ 10 tests passed (4 token-store + 6 Robolectric controller) |
| Python release tool tests | ✅ All passed (`experimental_release_version_test.py`, `experimental_release_assets_test.py`, `fetch_experimental_state_test.py`, `generate_experimental_icons_test.py`) |
| `git diff --check` | ✅ Clean |
| Pre-existing test regressions | None |

**New tests added**:
- `test/classic_academic_cache_test.dart`: +2 typed progress stage/determinate tests (23 total)
- `test/classic_cache_background_test.dart`: +5 notification lifecycle/token/failure/session-switch/permission/scheduler-cleanup tests (20 total)
- `test/background_execution_permission_test.dart`: channel mapping, missing bridge, non-Android, explicit opt-in request/decline, system-state reflection (limited/allowed/unknown), unsupported-platform hiding
- `test/classic_cache_notification_test.dart`: 11 tests — progress validity/equality, localized formatting, ordered/coalesced determinate+indeterminate reports, serialization, permission/dismissal/false handling, exceptions, null token, superseded token, clearIfIdle, MethodChannel mapping
- `test/session_reauth_test.dart`: automatic reauthentication single-flight/binding/retry coverage
- `packages/spigaa_cache_notification/android/src/test/kotlin/...`: `NotificationTokenStoreTest` (4 tests) and `CacheNotificationControllerTest` (6 Robolectric tests: token fencing, determinate/indeterminate updates, clamping, low-importance/ongoing flags, permission denial, dismissed notification never reposted, clearIfIdle)
- Existing background/widget/logout/restore tests updated for notification injection/cleanup; all existing behavior preserved.

---

## 11. Files Changed

| Category | Files | Lines |
|---|---|---|
| **New cache core** | `lib/data/cache/{classic_cache_schema,classic_cache_codec,cache_file_lock,classic_academic_cache,classic_cache_sync,academic_cache}.dart` | ~1,400 |
| **New background sync** | `lib/integration/classic/classic_cache_background_sync.dart` | ~550 |
| **AppState integration** | `lib/state/app_state.dart` | +677 |
| **UI status card** | `lib/features/profile/classic_card.dart` | +138 |
| **WorkManager routing** | `lib/integration/launcher/today_widget_sync.dart` | +72 |
| **Shared constant** | `lib/state/classic_credentials.dart` | +4 |
| **Localization** | `lib/l10n/app_{en,pt}.arb` + generated; `lib/app/l10n.dart` |
| **Progress / notification** | `lib/domain/classic_sync_progress.dart`, `lib/integration/classic/classic_cache_notification.dart`, `packages/spigaa_cache_notification/` (Kotlin plugin + tests), `android/gradle.properties`, `android/app/src/main/AndroidManifest.xml`, `MainActivity.kt` permission channel, worker/scheduler/card/AppState wiring |
| **Automatic session reauth** | `lib/state/session_reauth.dart`, `lib/data/api_client.dart`, `lib/data/auth_service.dart`, `lib/data/session_record_store.dart`, `lib/state/classic_credentials.dart`, `AppState` wiring |
| **Tests (new)** | `test/classic_academic_cache_test.dart`, `test/classic_cache_background_test.dart`, `test/classic_cache_notification_test.dart`, `test/session_reauth_test.dart`; plugin `android/src/test/kotlin` |
| **Tests (updated)** | `test/classic_content_controller_test.dart` |

**Total**: existing tracked files modified plus new files listed above; all changes remain uncommitted per instructions.

---

## 12. Git Status Before/After

**Before (baseline)**:
```
Branch: cache at 4dffdd3
Working tree: clean
```

**After (all changes uncommitted per instructions)**:
```
Branch: cache
All existing user changes and unrelated docs preserved.
No commits, no pushes, no resets, no rebases, no history rewrites.
```

---

## 13. Limitations & Next Steps

1. **iOS background**: Not implemented — requires `BGProcessingTask` + WKWebView (no offscreen equivalent); cache remains foreground-only on iOS.
2. **Emulator CI**: Physical device is the validated target; emulator CI for background requires WebView + WorkManager parity.
3. **Cache TTL UI**: 30 min freshness TTL implemented; "stale" badge appears in card and foreground stale-while-revalidate refreshes stale grades on app open.
4. **Subject-scoped resources**: only `attendance:<id>` is written by production code (`AppState._recordAttendanceToCache`). The schema/codecs also define `lessons:<id>`, `participants:<id>`, `courseNews:<id>`, `tasks:<id>` and `quizzes:<id>`, but no production caller writes them; they remain live-only and uncached.
5. **Backup exclusion verification**: Android XML rules and iOS `isExcludedFromBackup` wiring are in place; full device backup/restore testing is pending on both platforms.
6. **Retry budget edge case**: If 3 attempts exhaust and 4th periodic fire also fails, worker returns `true` (wait next cycle) — prevents infinite hammering but may skip one full cycle during prolonged outage.
7. **Concurrency with foreground**: Background skips operation lock; if foreground holds lock, background returns `partial`/`failed` → retries next cycle. Acceptable for 1h interval.
8. **Turnstile long-term**: If challenge persists beyond 3×45s attempts, background reports `authRequired` and stops until user relinks in foreground (by design — no CAPTCHA automation).
9. **Notification bridge scope**: Dynamic notification updates rely on a local Android-only plugin and a process-shared in-memory token store. This assumes WorkManager runs workers in the app process (current configuration). If the app process is killed, system/WorkManager tears down the foreground service/notification; a fresh worker starts with a new token. A separate process would not share the token store, so `clearIfIdle` could not observe another process's worker token; multi-process WorkManager is not configured.
10. **Best-effort notification**: Permission denial, a disabled/hidden channel, user dismissal, or a platform-channel failure makes updates no-ops; sync still runs/fails/retries normally. Ongoing notifications are normally not dismissible while the foreground service is active, but the app does not rely on that and never re-posts a dismissed notification. Progress updates are coalesced and may skip very fast stages on the notification surface, though every real stage is emitted by the shared model and tested deterministically.
11. **Determinate progress scope**: Only the grades stage has a reliable total (per-subject report count); all other stages are intentionally indeterminate to avoid inventing totals. Stage text is localized only in en/pt.
12. **Background-FGS-start limits**: Android 12+ restricts starting foreground services from the background; normal WorkManager scheduling works (validated), but forced `cmd jobscheduler run -f` from cached/force-stopped state can be denied FGS and run without a notification. OEM battery managers/notification settings can also suppress or defer notifications; the sync result is unaffected.

---

**Evidence artifacts** (outside repo, sanitized):
- `/tmp/spigaa_device_bg_run1.log` — first background run (RETRY due to network timing)
- `/tmp/spigaa_device_bg_run2.log` — second run (process not running)
- `/tmp/spigaa_device_bg_run3_cold.log` — cold-start background run (SUCCESS)
- `/tmp/spigaa_snapshot_device.json` — device cache snapshot after background sync
- `/tmp/spigaa_test_full2.log` — full test suite (671 passed)
- Device logs captured via `adb logcat` (sanitized, no credentials/tokens/ViewState/grades)

**All 13 deliverables complete.**
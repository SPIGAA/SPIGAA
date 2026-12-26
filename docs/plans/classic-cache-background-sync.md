# Persistent Classic Academic Cache + Android Background Scraping

Status: **completed** — all milestones delivered; physical device end-to-end proof captured.

## Repository baseline

- Branch: `cache` at `4dffdd3` (`origin/cache`, same commit as `origin/main`).
- Working tree: clean at start of work.
- `AGENTS.md` contains 24 unresolved merge-conflict markers (`<<<<<<< Updated upstream` /
  `=======` / `>>>>>>> Stashed changes`) committed into the file. They are reported here and
  left untouched; this work follows the newer "Stashed changes" side of each conflict because
  it matches the current source (e.g. `GradeSource.apiProvisional` split in
  `grade_subjects.dart`, `SessionRecordStore` in `session_record_store.dart`).

## Implementation summary (actual)

### Cache core (`lib/data/cache/`)

- **Schema/codec** (`classic_cache_schema.dart`, `classic_cache_codec.dart`): versioned JSON
  snapshot (schema `1`), account scope hash (SHA-256 of normalized username), per-resource
  entries with provenance (`classicSigaa`), completeness (`complete`/`partial`/`empty`),
  outcome (`success`/`partial`/`failed`/`authRequired`), timestamps, revision counter.
- **Locking** (`cache_file_lock.dart`): `CacheFileLock` — atomic exclusive marker file +
  owner token + heartbeat + stale recovery + `RandomAccessFile.lock`; per-account `snapshot`
  lock + global `classic-operation.lock` for classic logical operations.
- **Storage** (`classic_academic_cache.dart`): versioned JSON under
  `<appSupport>/spigaa_classic_cache/v1/accounts/<scope>/` with `snapshot.json`, `.bak`,
  `.corrupt`, `lock`; atomic write via temp + rename; corrupt recovery from `.bak`; explicit
  invalidation on schema mismatch. Optional backup-exclusion hook runs on root/accounts/account
  directories, existing files, lock/guard files, temp files, and renamed snapshots/backups.
- **iOS backup exclusion** (`classic_cache_backup_exclusion.dart` + `AppDelegate.swift`): on iOS
  the cache wiring injects a `spigaa/cache_backup_exclusion` bridge that sets
  `URLResourceKey.isExcludedFromBackupKey` for those paths; failures propagate rather than
  silently leaving cache data backed up. Non-iOS platforms get no hook.
- **Sync service** (`classic_cache_sync.dart`): `ClassicAcademicSyncService` orchestrates
  classic scrape → parser → validation → cache write under operation lock; exposes
  `refreshClassicCore()` returning `ClassicSyncResult` with `ClassicCacheStatus` (phase,
  freshness, last sync, change count, last error kind); async precondition `isCurrent`
  support; `waitForOperationLock: false` for background.
- **Tests** (`test/classic_academic_cache_test.dart`): 21 tests — storage, corruption,
  schema migration, partial updates, account isolation, cleanup, locking, scraper-only
  provenance, sync lifecycle.

### AppState integration (`lib/state/app_state.dart`)

- Cache initialization on session restore; lazy init when first accessed; hydration of
  `courseSections`, `grades`, `academicSummary`, `portalNews`, `activities`, `syncSummary`.
- Grade load (`ensureGradesLoaded`) reads cache first; `stale-while-revalidate` via
  `refreshClassicCache()` (foreground: bounded lock wait + full scrape → cache → notify).
- `clearClassicCache()` deletes account scope under lock; logout deletes only signed-out
  account's cache (caches resolved scope in `_classicCacheScope` to avoid secure-storage
  hang in widget tests); `_pendingClassicCacheDeletionScope` retry.
- Background sync scheduling hooks after widget sync calls and in `markClassicLinked`.
- `ClassicCacheStatus` stream for UI; `ClassicCachePhase` enum.

### UI (`lib/features/profile/classic_card.dart`)

- `ClassicCacheStatusCard`: title/description/phase/freshness/last sync/change count/error.
- Actions: "Refresh now" (disabled while refreshing), "Clear cache"; l10n keys in ARB.

### WorkManager routing (`lib/integration/launcher/today_widget_sync.dart`)

- Extended `todayWidgetCallbackDispatcher` with `syncClassicAcademicCache` task name
  (single dispatcher, both tasks routed).
- `classicCacheBackgroundUniqueWorkName='spigaaPeriodicClassicSync'`,
  1h periodic, `NetworkType.connected`, exponential backoff 15m, `ExistingPeriodicWorkPolicy.update`.
- `synchronizeClassicCacheBackgroundRefresh()` (Android only; linked+session via
  `SessionRecordStore.exclusive`); `initializeTodayWidgetBackgroundRefresh()` schedules
  cache task alongside widget task.
- Cancellation on logout/unlink via `cancelClassicCacheBackgroundRefresh()`.

### Background transport (`lib/integration/classic/classic_cache_background_sync.dart`)

- `HeadlessClassicHtmlSource`: `webview_all: 1.5.5` `OffscreenWebViewSession` (verified
  `WebViewPlatform.instance.supportsOffscreenWebViews == true` on Android 17, WebView 157).
  Same in-page `fetch(..., {credentials: 'include'})` protocol as `ClassicDataController`.
  Login: fills `user.login`/`user.senha`, waits for `#btSubmit` enabled (Turnstile-gated),
  clicks up to 3 attempts; disabled/timeout → `ClassicNeedsRelinkException` (never bypasses
  Turnstile). Origin guard blocks cross-origin.
- `_GuardedClassicSource`: session guard re-checks `classic_linked` + `session_json` via
  `SessionRecordStore.exclusive` before/after every classic request and cache mutation.
- `runClassicCacheBackgroundSync()`: TLS policy, session/link guard, account scope,
  `ClassicAcademicSyncService` with `waitForOperationLock: false`, retry budget
  (`maxClassicCacheBackgroundAttempts = 3` per cycle), no credentials in `inputData`.
- Background retry policy: transient partial/failed/exception → `false` (WorkManager retry
  with exp. backoff) only after the incremented `classic_cache_bg_attempts` counter is
  durably persisted; max 3 → reset + `true` (wait next 1h cycle); success/skipped/authRequired
  → reset + `true`. If persisting the counter throws or `setInt` returns `false`, the
  unpersisted attempt never authorizes another retry: the worker terminates the current
  cycle (`true`) while preserving the synchronization failure status, and a later
  independent sync starts with a fresh budget.

### Foreground-service notification & dynamic progress (2026-12-21)

- **Scheduling/ownership**: WorkManager remains scheduler. Classic worker is promoted with
  `ForegroundServiceConfig(..., foregroundServiceType: ForegroundServiceType.dataSync)`;
  `android/gradle.properties` enables `workmanager.enableDataSyncForegroundService=true`.
  Manifest declares `FOREGROUND_SERVICE`, `FOREGROUND_SERVICE_DATA_SYNC`, `POST_NOTIFICATIONS`.
  Channel `spigaa_classic_cache_sync` (`IMPORTANCE_LOW`, no sound/vibration), stable ID `0x5350`.
  Notification exists only while real sync work runs; WorkManager's `SystemForegroundService`
  owns posting/removal. Ongoing (`ONGOING_EVENT|NO_CLEAR|FOREGROUND_SERVICE`), but dismissal/hiding
  never cancels work and the app never re-posts a dismissed notification.
- **Dynamic bridge**: local Android plugin `packages/spigaa_cache_notification` (MethodChannel
  `spigaa/cache_notification`) auto-registered in both UI and background Flutter engines.
  Process-shared `NotificationTokenStore` fences tokens; `begin` → fresh token, `update(token, ...)`
  updates only if token current, `POST_NOTIFICATIONS` granted, and active notification ID `0x5350`
  for this package exists; never re-posts absent/dismissed notifications. `end(token)` clears only
  matching token; `clearIfIdle()` cancels orphan only when no active operation (logout/unlink/invalid
  ownership cancellation path).
- **Dart reporter**: `ClassicCacheNotificationReporter` serializes/coalesces stage updates, swallows
  all bridge/permission failures, always calls `end` in `finally`, and does not disable later stage
  reports after a native `false` (avoids start-up race before WorkManager posts its notification;
  native re-checks active ownership every time). Permission denial or missing platform plugin never
  changes worker result/retry behavior.
- **Shared progress model**: `lib/domain/classic_sync_progress.dart` (`ClassicSyncProgressStage`,
  `ClassicSyncProgress`) emitted from `ClassicAcademicSyncService.refreshClassicCore(onProgress:)`:
  preparing → courses → grades (indeterminate then determinate per subject report count) → summary →
  news → activities (only enabled/fetched resources) → finalizing. Shared localized formatter in
  `lib/app/l10n.dart`; `AppState.classicSyncProgress` drives `ClassicCard` text +
  `LinearProgressIndicator` and the background notification from the same source. No sensitive data
  in progress strings.
- **Permissions / Android restrictions**: Android 13+ `POST_NOTIFICATIONS` requested from
  `MainActivity` via `spigaa/notifications` during foreground scheduling; denial/revocation never
  blocks scheduling or fails sync. Android 14+ requires declared `dataSync` type. Android 12+
  background-FGS-start restrictions: normal WorkManager execution works; forced
  `cmd jobscheduler run -f` from cached/force-stopped state can be denied FGS (`uidState CEM`/`TRNB`)
  and run without notification. Settings Force stop still suspends jobs until user opens app.
- **Device validation (Android 17/API 37)**: captured `dumpsys notification --noredact` showing
  static initial title/text then dynamic `Loading courses...`, `Loading grades...`,
  `Loading grades (0/9)`…`(8/9)` with `progressMax=9`/determinate flag, `Loading academic summary...`,
  `Loading news...`, `Loading activities...` indeterminate, `SILENT|ONGOING_EVENT|NO_CLEAR|FOREGROUND_SERVICE`,
  and removal when worker finished (`SUCCESS` and `RETRY`). Verified no username/credentials/courses/
  grades in notification. Device WorkManager DB backup restored afterwards.

### Background-execution permission (opt-in)

- Manifest declares `REQUEST_IGNORE_BATTERY_OPTIMIZATIONS`; `MainActivity` handles channel
  `spigaa/background_execution` (`isIgnoringBatteryOptimizations`,
  `requestIgnoreBatteryOptimizations`) using `ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS`
  with fallback to `ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS`.
- The exemption is strictly opt-in from the SIGAA profile card: login, session restore, and
  background scheduling never open the system request. The card reflects the platform's
  current state (allowed/limited) and hides itself on non-Android targets or when the bridge
  cannot report state. Its limited-state copy explains that the exemption is optional, that
  hourly WorkManager sync still runs if declined, and that Android may defer it more often.
  The setting re-checks state on app resume; declining leaves scheduling and sync untouched.
- Freshness TTL is 30 minutes; periodic classic cache sync runs every 1 hour (configured
  WorkManager repeat interval; OS batching/Doze may defer actual execution).

### Tests added

- `test/classic_cache_background_test.dart`: 8 tests — routing/constants, scheduling
  while linked/unlinked, skip when logged out/unlinked, full classic scrape into cache
  with credential/username absence checks, headless failure no fake data, bounded retries,
  mid-sync session change drops writes, async mutation precondition rejection.
- `test/classic_cache_app_state_test.dart`: 2 tests — `refreshClassicCache` populates
  cache/status; logout deletes only alice scope and preserves bob.
- `test/classic_content_controller_test.dart`: 2 added SWR/hydration tests (20 total).
- All pre-existing tests preserved (669 → 671 total).

### Backup exclusion

- Android: `android/app/src/main/res/xml/backup_rules.xml` and `data_extraction_rules.xml`
  exclude `spigaa_classic_cache`.
- iOS: `classic_cache_backup_exclusion.dart` + `AppDelegate.swift` mark the cache directory tree
  and every created/replaced file with `isExcludedFromBackup`; failures propagate.

## Physical device validation (merlin, Android 17/SDK 37, arm64-v8a, WebView 157.0.8103.78, serial 1083d7e30409)

### Foreground (Activity attached)

- Built debug APK (experimental flavor `com.SPIGAA.SPIGAA.dev`, release-signed with debug
  keystore to avoid uninstall/clear-data), installed over existing (`adb install -r`).
- Session restore validated; classic cache directory created at
  `/data/data/com.SPIGAA.SPIGAA.dev/files/spigaa_classic_cache/v1/accounts/<scope>/`
  with `snapshot.json`, `.bak`, `classic-operation.lock`, account `lock`.
- First foreground classic scrape populated cache: `courseSections`, `grades`, `academicSummary`,
  `portalNews`, `activities`, `syncSummary` all `completeness=complete`,
  `lastOutcome=success`, no `javax.faces.ViewState`/`JsfForm`/credentials in snapshot.
- Profile cache status card displayed phase/freshness/change count; "Refresh now" triggered
  full foreground re-scrape (cache-first hydrate + SWR); "Clear cache" deleted scope.
- No credentials/tokens/ViewState/grades in logs (only redacted paths via `redactLogPath`).

### Background (WorkManager + offscreen WebView, Activity/process not running)

- WorkManager unique periodic task `spigaaPeriodicClassicSync` (id 157) registered with
  6h interval at validation time (current schedule is 1h), network constraint (`NetworkType.connected`), exponential backoff.
- `inputData` contains only task name/unique name constants — **no credentials/tokens/cookies**.
- Forced run via `cmd jobscheduler run -f -n androidx.work.systemjobscheduler` (simulates
  periodic fire) with app process **killed** (`am kill` + `pidof` verify):
  - WorkManager starts `BackgroundWorker` in fresh process (PID 7325 → 7879).
  - `HeadlessClassicHtmlSource` creates `OffscreenWebViewSession` → loads SIGAA portal.
  - Login form filled; Turnstile submit button enabled → click → portal reached.
  - Full classic scrape executed (9 grade reports, news, activities) → cache updated
    (revision 58 → 81, `grades completeness=complete`, `syncSummary outcome=success`).
  - Worker returned `SUCCESS` → WorkManager reschedule=false, next run scheduled for the interval (6h at validation time; now 1h).
- Cold-start background run (process not running, app not launched): same end-to-end flow,
  cache populated identically. Verified via WorkManager DB (`run_attempt_count=2`,
  `period_count=2`, `last_enqueue_time` advanced, next `SystemIdInfo` job ID 157).
- Process-death handling verified: `ForceStopRunnable` detected
  `ApplicationExitInfo` reason=10 (USER_REQUESTED kill of a background
  process, i.e. process death via `am kill` / task dismissal — **not** the
  Android Settings "Force stop" action) → rescheduled eligible work.
- Android Settings Force stop was NOT exercised on device. Per platform
  behavior a force-stopped package does not run WorkManager jobs again until
  the user explicitly starts the app; user interaction is required before the
  background classic sync can resume after a Settings Force stop.
- Network: no firewall/interstitial blocking observed for UID 10242; `InetDiagMessage`
  shows socket cleanup after job completes.
- No headless WebView feasibility blocker encountered; offscreen WebView creation,
  JS execution, navigation, and chunked download all succeeded on device.

### Scenarios tested on device vs emulator

| Scenario | Device (merlin, Android 17) | Emulator |
|---|---|---|
| Foreground cache init + first scrape | ✅ Verified | (not run) |
| Foreground refresh/clear via UI | ✅ Verified | (not run) |
| Background periodic task registered | ✅ Verified (id 157, 6h at validation time; now 1h, net constraint) | (not run) |
| Background forced run (process killed) | ✅ 2× success (PID 7325, 7879) | (not run) |
| Background cold start (no process) | ✅ Success (PID 7706→7879) | (not run) |
| WorkManager retry/backoff | ✅ RETRY observed (attempt 1→2) | (not run) |
| Process-death reschedule (`am kill` / task dismissal) | ✅ Verified | (not run) |
| Android Settings Force stop | ⚠️ Not exercised — platform requires explicit user app start before work resumes | (not run) |
| Headless WebView Turnstile handling | ✅ Button waited/enabled/clicked | (not run) |
| Cache no sensitive data | ✅ Verified snapshot + logs | (not run) |

## Quality gates

- `flutter analyze`: **clean** (0 issues).
- `(cd tool && dart analyze .)`: **clean**.
- `flutter test`: **768 tests passed** (EXIT:0), including `test/classic_cache_notification_test.dart`
  and `test/background_execution_permission_test.dart` (7 tests)
  (11 tests), updated `test/classic_cache_background_test.dart` (20 tests) and
  `test/classic_academic_cache_test.dart` (23 tests).
- Native plugin tests: `JAVA_HOME=<jdk21> ./gradlew :spigaa_cache_notification:testDebugUnitTest --offline`
  — **10 tests passed** (4 token-store + 6 Robolectric controller lifecycle/permission/dismissal tests).
- Python release tooling tests: all passed (version/assets/fetch-state/icons).
- `git diff --check`: **clean**.
- No credentials/tokens/ViewState/grades in repo or logs.

## Files changed (summary)

| Category | Files |
|---|---|
| Cache core (new) | `lib/data/cache/{classic_cache_schema,classic_cache_codec,cache_file_lock,classic_academic_cache,classic_cache_sync,academic_cache}.dart` |
| Background sync (new) | `lib/integration/classic/classic_cache_background_sync.dart` |
| AppState integration | `lib/state/app_state.dart` (+677 lines) |
| UI status card | `lib/features/profile/classic_card.dart` (+138 lines) |
| WorkManager routing | `lib/integration/launcher/today_widget_sync.dart` (+72 lines) |
| Shared constant | `lib/state/classic_credentials.dart` (+4 lines) |
| Localization | `lib/l10n/app_{en,pt}.arb`, generated delegates, `lib/app/l10n.dart` |
| Progress + notification | `lib/domain/classic_sync_progress.dart`, `lib/integration/classic/classic_cache_notification.dart`, `packages/spigaa_cache_notification/`, Manifest/MainActivity/gradle properties, worker/scheduler/AppState/card wiring |
| Automatic session reauth | `lib/state/session_reauth.dart`, `lib/data/api_client.dart`, `lib/data/auth_service.dart`, `lib/data/session_record_store.dart`, `lib/state/classic_credentials.dart`, AppState wiring |
| Tests (new) | `test/classic_academic_cache_test.dart`, `test/classic_cache_background_test.dart`, `test/classic_cache_notification_test.dart`, `test/session_reauth_test.dart`, plugin Kotlin tests |
| Tests (updated) | `test/classic_content_controller_test.dart` |
| Backup exclusion | `android/app/src/main/res/xml/{backup_rules,data_extraction_rules}.xml`, `lib/data/cache/classic_cache_backup_exclusion.dart`, `ios/Runner/AppDelegate.swift` |

## Git state

```
Branch: cache
All changes uncommitted per instructions; existing unrelated modified/untracked docs preserved.
No commits, pushes, resets, rebases, or history rewrites.
```

## Limitations / Next steps

1. **iOS background**: Not implemented — iOS `BGProcessingTask`/`BGAppRefreshTask` would need
   separate transport (WKWebView in background not equivalent); cache remains foreground-only
   on iOS.
2. **Emulator CI**: Physical device is the validated target; emulator CI for background
   requires WebView + WorkManager parity (not yet configured).
3. **Cache TTL UI**: 30 min freshness TTL is implemented; "stale" badge appears in card and
   foreground stale-while-revalidate refreshes stale grades on app open.
4. **Subject-scoped resources**: production caching covers only `attendance:<id>`
   (`AppState._recordAttendanceToCache`). The codecs/schema also define `lessons:<id>`,
   `participants:<id>`, `courseNews:<id>`, `tasks:<id>` and `quizzes:<id>`, but no
   production caller writes those keys today; those resources are still fetched live and
   are not part of the offline cache.
5. **Backup exclusion verification**: Android XML rules and iOS `isExcludedFromBackup` wiring are
   in place; full device backup/restore testing is still pending on both platforms.
6. **Retry budget edge case**: If 3 attempts exhaust within one cycle and the 4th periodic
   fire also fails, worker returns `true` (wait next cycle) — this prevents infinite
   hammering but means a prolonged outage could skip one full cycle.
7. **Concurrency with foreground**: Background skips operation lock (`waitForOperationLock:
   false`); if foreground holds lock, background returns `partial`/`failed` → retries next
   cycle. Acceptable for 1h interval; could add foreground-aware cancellation if needed.
8. **Notification limitations**: Dynamic notification bridge is Android-only and relies on a
   process-shared in-memory token store (single-process WorkManager configuration). Dismissal,
   permission denial, disabled channel, or platform failure make updates no-ops without affecting
   sync. Only the grades stage is determinate; all other stages are indeterminate. Fast stages may
   be skipped on the notification due to coalescing/UI sampling, but all stages are emitted by the
   shared model and tested deterministically. Background-FGS-start restrictions apply to forced
   `cmd jobscheduler run -f` from cached/force-stopped state; normal WorkManager scheduling was
   validated on device.
9. **Turnstile long-term**: If Turnstile challenge persists beyond 3 submit attempts
   (`_loginSubmitTimeout` 45s each), background reports `authRequired` and stops until
   user relinks in foreground. This is by design (no automation around CAPTCHA).

## Current architecture (audited)

- **Transport**: `ClassicDataController` owns a hidden `WebViewWidget` attached to the tree by
  `ClassicDataHost`. Requests are same-origin `fetch(..., {credentials: 'include'})` executed
  with `evaluateJavascript`, polled back to Dart in chunks. All requests go through a single
  in-controller queue (`_serializeRequests`). Session recovery / relink lives in
  `ClassicSessionRecovery` using the same controller.
- **API/parsers**: `ClassicApi` takes a `ClassicHtmlSource` (`ClassicDataController` in
  production, `FakeClassicSource` in tests) and returns pure-Dart parsed models from
  `lib/core/models/`. Grade identity is always `courseSectionId` (`idTurma`); wrong-course
  validation (`expectedCourseCode`, `expectedGradeCourseCode`, fresh-listing retry) and
  per-subject isolation live in `ClassicApi` + parsers.
- **State**: `AppState` is the single coordinator for session lifecycle and academic state.
  `GradeSubjectState.source` distinguishes `sigaaClassic` from `apiProvisional`; REST grades
  are mapped to sections by `grade_identity.dart` and only presented provisionally.
- **Persistence**: `SessionRecordStore` (SharedPreferences + cross-isolate lock in system temp)
  and `ClassicCredentialsStore` (secure storage). No persistent academic cache exists today.
- **Android background**: `workmanager` 0.10.10 is initialised once in
  `initializeTodayWidgetBackgroundRefresh()` with `todayWidgetCallbackDispatcher`; it routes
  only `refreshTodayWidget` (30 min periodic). `lib/features/cache` is empty.

## Cache boundaries and data flow

```
Classic SIGAA transport (ClassicHtmlSource)
        → ClassicApi (existing parsers + validation, exact courseSectionId)
        → ClassicAcademicSyncService (scrape orchestration + operation lock)
        → ClassicAcademicCache (versioned JSON, per-account, atomic, locked)
        → ClassicCacheStatus (freshness / activity / failures / changes)
        → AppState (single coordinator) → UI
```

- REST API data never enters the cache: the repository accepts only cache resource keys and
  pure-Dart classic models; `GradeSource.apiProvisional` rows and REST profile/enrollment/
  schedule are never passed to it.
- `ClassicAcademicCache` lives in `lib/data/cache/` (pure Dart + `dart:io`, no Flutter UI).

### Storage

- Root: `<applicationSupportDirectory>/spigaa_classic_cache/v1/`
- Account scope: `accounts/<sha256(normalized username)>/` (username never written to disk).
- Files:
  - `snapshot.json` — versioned snapshot (schema version integer, account scope hash,
    per-resource entries, metadata, change log summary).
  - `snapshot.json.bak` — previous good snapshot, used when the primary is corrupt.
  - `lock` — cross-isolate/process lock file (exclusive create + owner token + heartbeat +
    stale recovery, plus OS file lock where supported).
- Atomic write: write temp file in same directory, flush, rename over target. Corrupt primary
  is quarantined (`.corrupt`) and recovered from `.bak`; unreadable schema/migration failure
  invalidates that account's cache explicitly.
- Backup exclusion: Android `backup_rules.xml` / `data_extraction_rules.xml` exclude
  `spigaa_classic_cache`; on iOS every touched cache directory/file is marked with
  `isExcludedFromBackup` via the native `spigaa/cache_backup_exclusion` channel.
- Deletion: logout/unlink deletes only the scope for the account being signed out.

### Resource inventory (classic sources only)

| Resource key | Classic origin | Scope | Persisted data |
|---|---|---|---|
| `courseSections` | `ClassicApi.courseSections()` (`discente.jsf`) | account | `CourseSection` (id/name/location/scheduleText) |
| `grades` | `ClassicApi.gradeComponents()` / `gradeComponentFor()` | per `courseSectionId` | `description` + `GradeComponent` (or authoritatively empty) |
| `academicSummary` | `ClassicApi.academicSummary()` | account | indices + integralization (JsfForm dropped) |
| `portalNews` | `ClassicApi.portalNews()` | account | `PortalNews` list |
| `activities` | `ClassicApi.activities()` | account | `Activity` list |
| `attendance:<courseSectionId>` | `ClassicApi.attendanceFor(section)` | per section | `AbsenceList` |
| `lessons:<courseSectionId>` | `ClassicApi.lessons()` | per section | schema/codec only — no production writer |
| `participants:<courseSectionId>` | `ClassicApi.participants()` | per section | schema/codec only — no production writer |
| `courseNews:<courseSectionId>` | `ClassicApi.courseNews()` | per section | schema/codec only — no production writer |
| `tasks:<courseSectionId>` | `ClassicApi.tasks()` | per section | schema/codec only — no production writer |
| `quizzes:<courseSectionId>` | `ClassicApi.quizzes()` | per section | schema/codec only — no production writer |

Never persisted: raw HTML, `javax.faces.ViewState`, `JsfForm` fields/actions, cookies/tokens/
passwords, quiz attempts, submissions, attachment bytes.

### Concurrency

- `ClassicOperationLock` (global, in cache root): one complete classic logical operation at a
  time across isolates/processes. Acquired for whole sync; non-blocking for background,
  bounded wait for foreground.
- `snapshot` lock (per account): every read-modify-write re-reads the latest snapshot under
  the lock before merging, so partial subject updates never clobber newer data.
- Session identity: writes carry the account scope; on logout/switch the stale worker's scope
  no longer matches the active account, and its writes are dropped at the lock boundary
  (session record expected-check + scope delete).
- Staleness guard: operations carry an epoch/monotonic sequence; a snapshot written with a
  lower `revision` than one already applied by the service is ignored.

## Android background execution strategy

- Extend the existing `todayWidgetCallbackDispatcher` with a second task name
  (`syncClassicAcademicCache`); keep `refreshTodayWidget` untouched. One dispatcher.
- WorkManager unique periodic task (`spigaaPeriodicClassicSync`), 1 h interval, network
  constraint, exponential backoff, scheduled only while linked, cancelled on logout/unlink.
  No credentials/tokens in `inputData`.
- Transport: a hidden native Android `WebView` owned by the app process on the main looper
  (not a Flutter platform view), driven from the background Flutter engine so the existing
  `ClassicApi` parsers/validation and `ClassicAcademicCache` run unchanged. Feasibility is
  proven first with a focused native + Dart prototype and the physical device; if headless
  WebView is not viable, the cache remains fully functional in foreground and a feasibility
  report documents the exact blocker.

## Milestones

1. Cache storage + codecs + locks + unit tests (offline).
2. Sync service + status/change model + scraper-only provenance tests.
3. AppState integration (cache-first hydrate, stale-while-revalidate, logout delete) + UI
   status card/banner + l10n.
4. WorkManager task routing + scheduling tests (fake Workmanager platform).
5. Android native background transport + physical device end-to-end proof (or feasibility
   report).
6. Docs, analyzer, full test suite, git status record.

# Cumulative CodeRabbit audit — classic cache + background sync

Cumulative audit of **both** CodeRabbit review batches against the working tree
started at `cache` @ `e8d399f` (clean). A finding absent from the newest review
was **not** treated as fixed; every classification below was verified against
the code before remediation. **All classifications below are the FINAL status
after this audit's fixes** (pre-fix classification and the remediation are in
the companion fix report:
`docs/research/classic-cache-cumulative-coderabbit-fix-report.md`).

---

## A. Cache storage, file locking, deletion, recovery

| ID | Finding | Path | Final classification | Evidence |
|----|---------|------|----------------------|----------|
| A1 | Nonblocking OS lock under the deadline; marker released after every failed attempt | `cache_file_lock.dart:43-70,102,109` | **fixed and verified** | Pre-fix: verified. Added regression test: a live holder exceeding a 200 ms deadline throws `CacheLockTimeoutException` well under the timeout; lock is acquirable after release. |
| A2 | Stale-marker recovery atomic; never displaces a replacement marker | `cache_file_lock.dart:154-203` | **fixed and verified** | Rename-to-quarantine + age revalidation + guarded restore; replacement markers never deleted (token-checked release). Theoretical sub-microsecond restore-replace window self-heals via the OS-lock layer and token-guarded release (documented risk). |
| A3 | Lock identity stable across deletion and writes | `classic_academic_cache.dart:364-453` | **fixed and verified** | `lock`/`lock.marker` never deleted; directory removal only attempted when only lock artifacts remain. |
| A4 | Deletion attempts remaining deletions, fails explicitly if snapshots remain | `classic_academic_cache.dart:377-425` | **fixed and verified** | All required files + temp artifacts attempted; throws `firstFailure` or `CacheDeletionException(scope, remaining)` with original stack. |
| A5 | Callers distinguish incomplete deletion; retry preserved | `app_state.dart` (`clearClassicCache`, `_clearClassicLocalData`, `retryCredentialCleanup`) | **fixed and verified** | Covered by logout tests: `logoutCleanupFailed` + retryable via `retryCredentialCleanup` with the pending scope retained. |
| A6 | No success acknowledgment when enumeration/verification fails | `classic_academic_cache.dart:409-426` | **fixed and verified (this pass)** | Verification `dir.list()` failures now record `firstFailure` and add an enumeration-failed marker to `remaining`, forcing the explicit failure. Regression test: chmod 0300 directory → deletion throws (`PathAccessException` from the recorded first failure) and never reports success. |
| A7 | Temp cleanup inside the account lock; never removes successor files | `classic_academic_cache.dart:364-426` | **fixed and verified** | All cleanup inside `CacheFileLock.exclusive(account lock)`; successor writers serialize on the same lock. |
| A8 | Stable lock file; `release` manages its own marker | `cache_file_lock.dart:205-225` | **fixed and verified** | Token-checked `_releaseMarker`; account lock file never deleted. |
| A9 | Cleanup includes `snapshot.json.tmp.*` and `snapshot.json.bak.tmp.*` | `classic_academic_cache.dart:389-392` | **fixed and verified** | All three temp prefixes matched. |
| A10 | Backup temp files removed after failed writes/renames | `classic_academic_cache.dart:325-368` | **fixed and verified (this pass)** | `_writeSnapshot` deletes the backup temp on write/rename failure; `_writeAtomic` deletes the primary temp on any failure before rethrow. Test updated: failed write leaves no temp behind; a stray seeded temp is still ignored by reads. |
| A11 | Backup tried when primary absent as well as malformed | `classic_academic_cache.dart:193-210` | **fixed and verified** | Added regression test: primary deleted, backup valid → backup restored into the primary. |
| A12 | Valid JSON with wrong-typed metadata = corruption → backup | `_parseSnapshotFile` + `fromJson` validators | **fixed and verified** | Added regression tests: wrong-typed `revision` and wrong-typed `savedAt` (both valid JSON) recover from the backup. |
| A13 | `_invalidate` removed only when genuinely unused | — | **fixed and verified** | Removed in `e8d399f`; recovery behavior preserved; analyzer clean. |
| A14 | Absent files distinguished from failed removals; remaining data reported | `deleteIfPresent` + `CacheDeletionException` | **fixed and verified** | Absent = no-op; failed removal captured with error+stack; remaining paths reported. |

## B. Account ownership and durable logout cleanup

| ID | Finding | Path | Final classification | Evidence |
|----|---------|------|----------------------|----------|
| B1 | Durable deletion obligation recorded before credentials removed | `app_state.dart` (`_addPendingCacheDeletionScope`, `_clearClassicLocalData`) | **fixed and verified (this pass)** | New durable ledger (`classic_pending_cache_deletions`, written via `SessionRecordStore.exclusive`) recorded BEFORE prefs/credential clearing. Regression test: logout with a storage-level deletion failure → credentials cleared AND ledger contains the scope AND `logoutCleanupFailed`. |
| B2 | Pending deletion survives process death/restart; independent of cache init | ledger + `_drainPendingCacheDeletions` | **fixed and verified (this pass)** | The ledger is durable; drain runs at session start and on every logout, initializing the cache itself. Regression test: ledger seeded (previous-process state) on a fresh `AppState` → next logout drains the outstanding scope. |
| B3 | Cold restore with expired session does not clear credentials while skipping deletion | `restore` → `_beginLogout` | **fixed and verified** | Full logout path runs; scope resolved before clearing; failure surfaces. |
| B4 | Per-account tracking; A's failure never redirects B's logout | ledger + credentials-first scope resolution | **fixed and verified (this pass)** | Scope resolution reads the CURRENT account's credentials first (stale handoff can no longer redirect); each logout deletes its own scope first, then drains other outstanding scopes. Regression test: alice's deletion stuck → bob's logout still deletes bob's cache, keeps alice's obligation in the ledger, reports a clean logout. |
| B5 | Do not clear an outstanding deletion because another account signs in | `login` | **fixed and verified** | `login` never clears the ledger; only successful deletion of that scope (or the account becoming active again at session start) removes it. |
| B6 | Hydration/background bound to the active session | `app_state.dart` epoch guards; `classic_cache_background_sync.dart` | **fixed and verified** | Foreground epoch guards; background `expectedSession` + `stillCurrent` + `_GuardedClassicSource`. |
| B7 | Account B never accesses account A's classic data | `_hydrateClassicContentFromCache`, `refreshClassicCache` | **fixed and verified (this pass)** | F9 fix: epoch captured before the scope await and re-verified after the read, in hydration, refresh, and clear-cache paths. |
| B8 | Worker recheck of app session vs credential owner | `classic_cache_background_sync.dart:558-568` | **fixed and verified** | Session-record equality; conservative drop on rotation/logout. |
| B9 | Cleanup obligations independent of cache init and credential removal | `_deleteClassicCacheForAccount`, `_drainPendingCacheDeletions` | **fixed and verified (this pass)** | The drain initializes the cache itself when an obligation exists; with no scope and no obligation nothing is initialized (keeps widget-test zones platform-channel-free). Ledger lives outside the in-memory scope. |

## C. Cache schema and codec

| ID | Finding | Path | Final classification | Evidence |
|----|---------|------|----------------------|----------|
| C1 | Optional string/date fields validated before casting | `classic_cache_codec.dart` (`_optionalString`/`_optionalDate`/`_optionalDouble`) | **fixed and verified (this pass)** | All previously unchecked casts (location, scheduleText, integralization ×4, activity/absence/lesson/task/quiz dates, lesson dateText, participant education, course-news dateText) route through validators: valid nulls pass, wrong types reject the entry. Regression test covers each decoder. |
| C2 | Defensive validation consistent across decoders | same | **fixed and verified (this pass)** | Same helpers everywhere; grade decoders keep stricter all-or-nothing semantics deliberately (grade isolation, docs/cross-subject-contamination-audit.md). |
| C3 | Valid JSON validated against decoder structure | decoders | **fixed and verified** | Required/nested fields type-checked. |
| C4 | `decodeList` rejects invalid entries individually | `decodeList` | **fixed and verified (this pass)** | One invalid item no longer aborts the list; valid entries hydrate. Regression test: mixed list returns the two valid sections. Participants pages also reject rows individually. |
| C5 | Metadata type validation in snapshot/entry `fromJson` | `ClassicCacheSnapshot.fromJson`, `ClassicCacheEntry.fromJson` | **fixed and verified** | All metadata fields type-checked. |
| C6 | Valid-JSON/wrong-type coverage beside malformed-JSON tests | tests | **fixed and verified (this pass)** | New snapshot-level wrong-type recovery tests + per-decoder wrong-typed-optional-field tests + `decodeList` per-item test. |
| C7 | Doc references / generic type names as inline code | schema docs | **fixed and verified** | Repaired in `e8d399f`; analyzer clean. |
| C8 | No analyzer warnings from these changes | repo | **fixed and verified** | `flutter analyze` + `tool` analyzer clean. |

## D. Synchronization, freshness, status, grade reconciliation

| ID | Finding | Path | Final classification | Evidence |
|----|---------|------|----------------------|----------|
| D1 | Grade-specific freshness for SWR; account-level separate | `ClassicCacheStatus.gradesStale` + `_restoreClassicCacheForSession` | **fixed and verified (this pass)** | `gradesStale` keys off the grades entry's complete-pass timestamp. Regression test: grade pass 7h old, news 2h old → account `stale` false, `gradesStale` true. SWR now triggers on `gradesStale`. |
| D2 | Final currentness recheck before reading/returning the snapshot; stale → skipped | `refreshClassicCore` tail | **fixed and verified (this pass)** | Recheck after `_recordSyncSummary`; stale session returns the established skipped result. Regression test: session flips stale during the last resource fetch → `skipped: true`. |
| D3 | Grade change detection compares status+content, not the timestamped payload | `_recordGradeEntry` | **fixed and verified (this pass)** | Change description suppressed unless status/description/component content changed; `scrapedAt` still advances. Regression test: identical re-scrape → no change + advanced `scrapedAt`; real content change → change reported. |
| D4 | Failure-metadata errors separate from the original error | `recordResource` catch | **fixed and verified (this pass)** | Metadata `mutate` wrapped: its failure is logged, the original error and outcome are rethrown unmasked. |
| D5 | Secondary metadata failure must not block aggregate status | section catch in `refreshClassicCore` | **fixed and verified (this pass)** | `_recordFailureOnly` failures are captured as an additional `metaWrite:*` failure entry so the run reports aggregate status; neither failure swallowed. |
| D6 | `running` tied to a lease; abandoned markers recovered without clearing active ones | `refreshLease` + `_refreshRunningWithinLease` + `recoverAbandonedGradesRefresh` | **fixed and verified (this pass)** | 30-minute lease from `refreshStartedAt`; expired markers read as not running and are recovered (fresh leases untouched). Regression test covers live/expired status + recovery no-op/clear. |
| D7 | Historical `syncSummary` separate from current resource health | `statusFromSnapshot` | **fixed and verified** | Phase derivation prioritizes per-entry outcomes; a successful grade pass clears the grade error while other failures keep `phase: failed`. |
| D8 | Outcomes from current-run work; empty = success; authRequired preserved | sync service | **fixed and verified** | Empty results record `empty`/`complete`; `ClassicNeedsRelinkException` propagates as `authRequired`. |
| D9 | Write failures captured around `Future.wait`; pass settled after all writes; complete-pass timestamp not advanced on write failure | grades block | **fixed and verified (this pass)** | `Future.wait` moved to error-capturing wrappers; failures counted into `failedSubjects`; running marker cleared; `lastSuccessAt` not advanced. Regression test with an injected write failure: successful subject preserved, failed subject absent, outcome partial, marker cleared. |
| D10 | `sessionExpired` from `onSubjectFailed` propagates as `authRequired` | same closure | **fixed and verified (this pass)** | Sets `authRequired` for the `sessionExpired` kind (timeouts keep partial semantics). Regression test: one subject expiring → phase and grades outcome `authRequired`, succeeded subject preserved. |
| D11 | Busy non-waiting result returns `skipped: true` without reading disk | busy branch | **fixed and verified (this pass)** | Busy result built from `statusFromSnapshot(null)` — no account-lock read. Regression test: with BOTH the operation and account locks held, the call returns skipped quickly with `hasCachedData: false`. |
| D12 | Reconcile cached grades against the authoritative roster after a complete pass | `_reconcileGradesWithRoster` | **fixed and verified (this pass)** | After a complete grade pass whose sections listing succeeded this run, cached subjects outside the roster are pruned (roster membership, not grade reports); failed/partial passes keep everything. Regression test: a ghost section is pruned after a complete pass. |

## E. Background Classic transport

| ID | Finding | Path | Final classification | Evidence |
|----|---------|------|----------------------|----------|
| E1 | Request-specific completion identifier | `classic_cache_background_sync.dart` (`_requestSequence`, `__sigT`/`__sigBT`) | **fixed and verified (this pass; code-verified)** | Every in-page request embeds a unique token; writer callbacks compare the token before publishing. No device/WebView test exists for callback timing (test harness has no offscreen WebView); verified by code inspection + analyzer. Recorded as code-verified, not device-verified. |
| E2 | Late callbacks must not publish into a subsequent request's state | same | **fixed and verified (this pass; code-verified)** | A timed-out request's late `.then` finds a mismatched token and writes nothing. Same verification caveat as E1. |
| E3 | Ownership protection on both `__sigR/__sigE` and `__sigBR/__sigBE` | `_requestBytes` (`__sigBT`) | **fixed and verified (this pass; code-verified)** | Binary channel: token guards the base64 writer, the error writer, and the chunk poller. |
| E4 | Timed-out work invalidated | same | **fixed and verified (this pass; code-verified)** | Token invalidation (the finding allows "abort **or** invalidate"). The poller also ignores foreign tokens. |
| E5 | No credentials in `inputData` | `today_widget_sync.dart` | **fixed and verified** | Registration passes only routing constants; worker reads credentials from secure storage. |
| E6 | Headless source drops work on session change | `stillCurrent` + `_GuardedClassicSource` | **fixed and verified** | Per-request recheck + write preconditions. |
| E7 | Bounded retry budget | attempts key | **fixed and verified** | 3 attempts per cycle, then reset; WorkManager exponential backoff. |
| E8 | Worker recheck app session vs credential owner | `runClassicCacheBackgroundSync` | **fixed and verified** | Session record captured before credential read; any change drops the run. |

Related observation (outside the inventory): the foreground `ClassicDataController` JS bridge shares the same global-slot pattern (`classic_data_controller.dart:568-651`). Area E scoped these findings to the background transport; the foreground parity remains a documented follow-up risk, not silently ignored.

## F. Content controller and AppState

| ID | Finding | Path | Final classification | Evidence |
|----|---------|------|----------------------|----------|
| F1 | Hydration landing mid-load survives a later live-load failure | `_begin` + `_loadAttendance` catch paths | **fixed and verified (this pass)** | Failure preserves the value when `preserveOnFailure` OR the slot's current value came from cache (`fromCache`), keeping the error observable. `_loadAttendance` now also clears `fromCache` on success. Two regression tests (courses + attendance) with gated mid-flight hydration. |
| F2 | Regression tests for both paths | `test/classic_content_controller_test.dart` | **fixed and verified (this pass)** | Added. |
| F3 | Manual refresh publishes via a guarded separate path | `publishRefreshedContent` + `_publishRefreshedGradesFromSnapshot` | **fixed and verified (this pass)** | Refresh results publish through non-seed paths guarded by the session-currentness check (slots with an in-flight operation are skipped). |
| F4 | Attendance hydration resolves the cached section; identifiable fallback | `_decodeAttendanceFromSnapshot` | **fixed and verified (this pass)** | Rows resolve against the cached sections; fallback name is the section id. |
| F5 | Skipped refresh settles `refreshRunning` | `refreshClassicCache` | **fixed and verified (this pass)** | On a skipped result the pre-refresh status is restored with `refreshRunning: false`. Regression test with the operation lock held. |
| F6 | Transient restore failures permit cache hydration; expired-session handling separate | `restore` catch branches | **fixed and verified (this pass)** | Token-preserving failure branches start the epoch-guarded hydration; the expired-session branch keeps going to full logout (no hydration). |
| F7 | Cached grades remain available during an in-flight live load | `_hydrateGradesFromSnapshot` + `_mergeGradesFromSnapshot` | **fixed and verified (this pass)** | When a load is in flight/loaded/rows exist, hydration merges cached components into unresolved subjects, preserving live components and errors. |
| F8 | Logout accesses the cache independently of hydration state; scope captured before clearing | `_clearClassicLocalData` | **fixed and verified (this pass)** | Scope resolution no longer gated on cache-init state; obligation persisted first; cache initialized only when an obligation exists (see B9 note). |
| F9 | Epoch captured before `_getClassicCacheScope()`; verified before use | hydrate/refresh/clear paths | **fixed and verified (this pass)** | All three paths now capture the epoch first and re-verify after the awaits. |
| F10 | Preserve existing null/dependency checks | various | **not applicable (guard)** | No checks removed. |

## G. Tests and documentation

| ID | Finding | Path | Final classification | Evidence |
|----|---------|------|----------------------|----------|
| G1 | Isolate lock test must share events genuinely; assert exactly four | `test/classic_academic_cache_test.dart` | **fixed and verified (this pass)** | Each worker now returns its events to the parent (`Isolate.run` return value); the test asserts exactly four events before checking contiguity. Was previously vacuous (isolate-local `log`, parent loop never executed). |
| G2 | Provenance docs: `mutate` does not itself enforce origin | `classic_cache_schema.dart`, `classic_academic_cache.dart` | **fixed and verified (this pass)** | Both doc comments now state that `mutate` accepts whatever entry map its callback returns, that producers set `classicCacheSource`, and that `fromJson` re-verifies the source on read. |
| G3 | Report distinguishes verified process death from Settings Force stop | `docs/CLASSIC_CACHE_BACKGROUND_SYNC_REPORT.md` | **fixed and verified (this pass)** | Verified scenario relabeled "Process death (`am kill` / task dismissal)"; Settings Force stop listed as not exercised. |
| G4 | No resume-after-Force-stop claim; interaction required | same | **fixed and verified (this pass)** | Report states a force-stopped package does not run WorkManager jobs until the user explicitly starts the app. |
| G5 | Same distinction in the plan doc | `docs/plans/classic-cache-background-sync.md` | **fixed and verified (this pass)** | Amended both the narrative bullet and the scenario table. |
| G6 | Do not overstate physical-device coverage | both docs | **fixed and verified (this pass)** | "Force-stop reschedule ✅ Verified" replaced with the process-death scope and an explicit untested-Force-stop entry. |

---

## Validation performed for this audit

- `flutter analyze`: clean (0 issues).
- `(cd tool && dart analyze .)`: clean.
- `flutter test`: **692/692 passed** (671 baseline + 21 new regression tests).
- Focused runs during development: storage/lock/deletion, sync bookkeeping, app-state, content-controller and logout suites.

---

## H. Fresh `coderabbit review --agent` batch (post-remediation)

After the previous fixes were validated, `coderabbit review --agent` was run
again on the working tree. It reported **11 major findings** and **2 unverified
concerns**. Each was verified against the code before remediation; none was
accepted on the reviewer's word alone. All 13 were valid in the working tree
and are fixed below.

| ID | Finding | Path | Final classification | Evidence |
|----|---------|------|----------------------|----------|
| H1 | Stale-marker recovery left the canonical lock pathname vacated across awaits, so another contender could acquire it and pair it with a same-process OS lock | `cache_file_lock.dart` (`_recoverOrClaimMarker`) | **fixed and verified** | Recovery now completes synchronously under the vacated pathname: atomic claim rename, age decision from the quarantined snapshot, then either restore-by-rename or delete+reclaim for this caller with no await in between. Existing lock/deadline/recovery tests pass. |
| H2 | Complete-pass freshness marker was written before roster reconciliation, so pruned subjects could still leave a "fresh" complete marker inconsistent with the roster | `classic_cache_sync.dart` (`refreshClassicCore`) | **fixed and verified** | Roster reconciliation now runs before `finishGradesRefresh`; the complete-pass marker settles only after the snapshot matches the roster. Regression test: complete pass reconciles cached grades against the current roster. |
| H3 | Content-controller cache provenance was lost across failed live-refresh attempts, so a later failure could not tell a fresh value from a cached one | `classic_content_controller.dart` (`_Slot.fromCache`, `revalidated`) | **fixed and verified** | `fromCache` survives failed attempts; new `revalidated` flag tracks the automatic pass. Regression tests cover mid-flight hydration and failed refresh preserving cached provenance. |
| H4 | Grade-write failure handlers were attached lazily, so an error on a write could sit unhandled while other subjects loaded; also passed writes were not drained before settling | `classic_cache_sync.dart` (`trackWrite`, `Future.wait(pending)`) | **fixed and verified** | Error handler is attached at write creation; all pending writes are awaited/drained before the pass settles. Regression test: failed subject write settles the pass without losing successful writes. |
| H5 | Attendance rows were replaced wholesale, letting a failed (null absences) result overwrite a known-good cached/live row | `classic_content_controller.dart` | **fixed and verified** | Attendance merges by section ID; a failed result never replaces a known-good row (both callback and final merge). Regression tests added. |
| H6 | Off-origin navigation could execute the credential-fill bridge or navigate the hidden WebView away from SIGAA | `classic_cache_background_sync.dart` | **fixed and verified (code-verified)** | Origin check runs before `fillCredentialsJs`; `NavigationDelegate.onNavigationRequest` blocks off-origin main-frame navigation (`isMainFrame`). No offscreen WebView in the harness, so verified by code inspection + analyzer. |
| H7 | Absent cache (`cache == null`) silently reported success | `classic_cache_sync.dart` / callers | **fixed and verified** | Now throws `StateError` instead of returning a success-shaped result. |
| H8 | Subject cache writes from the live grade callbacks swallowed failures; the cached pass could be marked complete even when a subject write failed | `app_state.dart` (`_runGradesLoad`, `_recordGradeToCache`, `_recordGradeEmptyToCache`) | **fixed and verified** | Both recorders return `Future<bool>`; both grade callbacks add to `cacheWriteFutures`; `_runGradesLoad` awaits `Future.wait` before `_finishCachedGradesRefresh` and sets `cacheSucceededAll = false` (error `writeFailed`) on any false, while live grades still publish. Regression test: injected write failure → live grades present, cache entry partial, `lastSuccessAt` unchanged. |
| H9 | Logout could not distinguish a failed credentials read from an absent record, erasing the only account identifier of a cache still owed deletion | `app_state.dart` (`_clearClassicLocalData`, `credentialsReadFailed`) | **fixed and verified** | Failed read with no known scope returns retryable `StateError` before clearing credentials. Test credential-store doubles across the suite were updated to override `read()` explicitly so platform-channel absence no longer masquerades as a read failure. |
| H10 | Manual refresh published the entire cached snapshot, including resources/subjects retained from older runs and never re-fetched this run | `classic_cache_sync.dart` (`ClassicSyncResult.validatedResources` / `validatedGradeSubjectIds`) + `app_state.dart` (`refreshClassicCache`, `_publishRefreshedGradesFromSnapshot`) | **fixed and verified** | Sync result exposes which resources and grade subjects this run validated; manual publish passes only those (lists null when not validated, grades filtered by `onlyValidatedSubjectIds`). Regression test: section B fails this run → section A published, stale cached section B retained in cache but not presented as freshly validated. |
| H11 | Unconfirmed durable deletion-ledger write still proceeded to clear credentials | `app_state.dart` (`_addPendingCacheDeletionScope` returns `bool`) | **fixed and verified** | Unconfirmed write (exception or false) returns `StateError` before credentials/preferences are cleared. |
| H12 (concern) | Foreground cache write could adopt the logout epoch and recreate the departing account's cache while logout cleanup awaited | `app_state.dart` (`_performLogout` early `classicLinked = false`) | **fixed and verified** | Link identity is dropped at the start of `_performLogout`, so every recorder/refresh guard fails closed before scope resolution; cleanup unchanged. Existing logout/lifecycle suites pass. |
| H13 (concern) | Background retry-budget test relied on the default headless WebView failing with a platform exception off-device | `test/classic_cache_background_test.dart` | **fixed and verified** | Injected `_FailingClassicSource` via `sourceFactory`; the retry budget is now exercised deterministically and offline. |

## Validation performed (final, including fresh review batch)

- `flutter analyze`: clean (0 issues).
- `(cd tool && dart analyze .)`: clean.
- `flutter test`: **694/694 passed** (671 baseline + 23 new regression tests).
- `git diff --check`: clean.
- Device tests: none run (no physical device attached); H6 remains
  code-verified only.

# Step 9 CodeRabbit Audit — Findings Matrix and Remediation Report

**Repository:** `sigaa_flutter` (SPIGAA — Meu IFSC / SIGAA portal client)
**Branch:** `cache`
**Base commit:** `4a7947d226954bf7ae7ba8ab62f4e160632fc8b4` (`feat(sync): add resource state aggregation for Step 9 Phase 1`)
**Parent:** `ec5f627c0d6c06a179eb866e189d7269aad4320a`
**Scope:** Stage A (read-only diagnosis) + Stage B (minimal, scoped corrections with regression tests)
**Status of this document:** final report. Nothing was committed, staged or pushed.

---

## 1. Initial Git snapshot (verified before any edit)

| Item | Value |
|---|---|
| Branch | `cache` |
| `HEAD` | `4a7947d226954bf7ae7ba8ab62f4e160632fc8b4` |
| `origin/cache` | `4a7947d226954bf7ae7ba8ab62f4e160632fc8b4` (identical — branch synchronised) |
| `HEAD^` | `ec5f627c0d6c06a179eb866e189d7269aad4320a` |
| Phase 1 commit | `d6317d0` was message-only amended to `4a7947d`; tree `c945c72e864f0a9a097f61cff3ed49a9192a98c2`, parent unchanged, `git diff ec5f627 4a7947d` SHA-256 `c67c23572b0e479c3a053cbc85c8912b42d237956bcb876bb43637ec66fb0d72` — byte-identical to `d6317d0` (content preserved) |
| Working tree at start | 13 modified tracked files + 13 untracked paths, **nothing staged** |
| Phase 1 publication | already committed **and pushed** to `origin/cache` |
| User's iOS IPA | built from `cache` (Phase 1 only — it contains neither Phase 2 nor Phase 3) |

**Recovery provenance (verified, not assumed):** the `/tmp/opencode/recovered_*` files are byte-identical to `HEAD`, i.e. they are a post-reset snapshot. The Phase 2/3 tree content is therefore a **reconstruction**, not a byte-exact recovery. The earlier session's "RECOVERY COMPLETE / recovered from snapshot" claim was an overstatement and is corrected here.

---

## 2. Exact commit and remote status (final)

```
$ git rev-parse --abbrev-ref HEAD     -> cache
$ git rev-parse HEAD                  -> 4a7947d226954bf7ae7ba8ab62f4e160632fc8b4
$ git rev-parse origin/cache          -> 4a7947d226954bf7ae7ba8ab62f4e160632fc8b4
$ git rev-parse HEAD^                 -> ec5f627c0d6c06a179eb866e189d7269aad4320a
$ git diff --cached --stat             -> (empty)
$ git status -sb                       -> ## cache...origin/cache
$ git log --oneline origin/cache -1   -> 4a7947d feat(sync): add resource state aggregation for Step 9 Phase 1
```

* Branch `cache` is **level with** `origin/cache`; no divergence, no unpushed commits.
* The index is **empty** — nothing staged.
* No commit, no amend, no rebase, no squash, no force-push and no push was performed in this session.
* Prohibited commands (`git reset`, `git clean`, destructive `git checkout`/`git restore`, history rewriting, `git add -A`, force push, any push) were **not** used.
* The four subagent audit reports were **moved** (not deleted) out of the repository to `/tmp/opencode/`.

---

## 3. Phase 2 / Phase 3 status

| Phase | State |
|---|---|
| Phase 1 (resource state aggregation) | **Committed and pushed** as `4a7947d`; content of `d6317d0` preserved exactly. |
| Phase 2 (cache status banner, notice banner, l10n) | **Uncommitted** — modified tracked files + untracked `lib/widgets/cache_status_banner.dart`, `test/cache/cache_status_banner_test.dart`. Preserved, not discarded. |
| Phase 3 (airplane-mode acceptance, sync notice/indicator rework) | **Uncommitted** — modified tracked files + untracked `test/cache/airplane_mode_test.dart`. Preserved, not discarded. |
| L10n regression | **Fixed.** `flutter gen-l10n` with `l10n.yaml` present (the generator ignores CLI arguments) regenerates the three generated files as **pure additions** (60 / 30 / 31 lines) in the committed non-nullable style. `lib/app/l10n.dart` is clean again (the `!` hack was reverted). Regeneration is now idempotent (verified, §8). |

**Scope discipline:** no Step 10 work was started — no prefetch, no background sync, no Tier-2 cache, no work queues, no timers, no unrelated refactors.

---

## 4. Findings matrix (9 CodeRabbit findings)

| # | Finding | Severity | Class | Resolution | Evidence (file:line) |
|---|---|---|---|---|---|
| A1 | A failed cache purge is swallowed, so the previous account's directory survives and a later session with the same derived key can read it | High (cross-account data leak) | **Partially fixed; combined storage failure remains unresolved** | When the pending-marker store works, failed purges are recorded, the affected cache key is gated, and deletion is retried. If both deletion and marker persistence fail, logout/rebinding aborts and the old durable binding remains; after restart that same account can restore and hydrate its old cache. Existing storage cannot guarantee durable quarantine under this combined failure | `lib/data/cache/account_store.dart`; `lib/state/app_state.dart`; `test/cache/pending_purge_test.dart` |
| A2 | The SIGAA portal session carries no principal identity, so a portal session of one account can serve another account's data | High (cross-account data leak) | **Partially fixed (fail-closed) — residual limitation reported** | The portal session is dropped whenever the bound account changes, and the classic content cache is invalidated with it. The app still cannot *prove* which principal the WebView holds, because the portal exposes no identifier | `lib/features/classic/classic_data_controller.dart:412-439`; `lib/state/app_state.dart:1960-1970,2133-2144` |
| A3 | The iOS backup-exclusion failure is swallowed, so academic data can be written into a directory the platform copies into a backup | High (privacy) | **Fixed (fail closed)** | `CacheBackupExclusion.exclude()` now throws `CacheBackupExclusionException` on `MissingPluginException`, `PlatformException` and a non-confirming host; `CacheLocation.isBackupExcluded()` reports the guarantee; `FileCacheStore.write` refuses to write while it is not established (reads and deletions stay available) | `lib/data/cache/cache_backup_exclusion.dart:17-28,57-77`; `lib/data/cache/cache_location.dart:62-94,135-143`; `lib/data/cache/cache_store.dart:211-236` |
| A4 | The Android `AppFunction` service reads and writes the legacy `flutter.session_json` key with no epoch check, so a widget refresh can resurrect a dead session | Medium | **Report only — migration redesign required** | The native session contract needs a new `MethodChannel`/public API and a migration of the AppFunction, the widget provider and the Dart worker. Implementing a partial migration inside Step 9 would violate the phase boundary | `android/app/src/main/kotlin/com/SPIGAA/SPIGAA/ScheduleAppFunctionService.kt:37,126-140` |
| A5 | `today_widget_background.dart` reads and writes the same legacy `session_json` key | Medium | **Report only — migration redesign required** | Same migration as A4. The unsafe "legacy ≠ canonical ⇒ discard canonical" mitigation was rejected: A4 lets the native refresh rewrite the legacy key, so discarding would sign live users out | `lib/features/launcher/today_widget_background.dart:11,35,56,84-88` |
| A6 | A cache read that started before an invalidation can publish the freshness of data the invalidation already discarded | Medium (state correctness) | **Fixed** | Per-resource epoch in `SyncCoordinator` (`invalidateResource`); both `readCached` and `readAllCachedAndHydrate` discard an obsolete publication; `AppState._invalidateGrades()` bumps the grades epoch and `AppState._hydrateGradesFromCache()` checks it before publishing | `lib/data/sync/sync_coordinator.dart:218-236,388-400,460-470`; `lib/state/app_state.dart:1269-1286,1344` |
| A7 | Sensitive data in the diagnostics: the raw login name and the raw student id were written to the log | Medium (privacy, plan §10.1) | **Fixed** | Raw login, student, and scoped academic identifiers are removed from diagnostics; account-key values are also omitted. `CacheKey.toString()` redacts account and scope identifiers | `lib/state/app_state.dart`; `lib/data/sync/sync_coordinator.dart`; `lib/data/cache/cache_key.dart` |
| I-A | A re-read of the same validation erases the result of an incomplete attempt and manufactures a successful validation | Medium (false success) | **Fixed** | `_hydrationFreshness()` keeps an incomplete scope stale/unverified on a re-read of the same validation; only newer evidence may promote it. `lastOutcome`/`consecutiveIncomplete` are never reset by a read | `lib/data/sync/sync_coordinator.dart:414-440,480-486` |
| I-B | The `_StubCredentials` test double does not override `clear()`, so the logout test reaches the real secure storage | Low (test hygiene) | **Fixed** | The stub now overrides `clear()` as a no-op | `test/app_state_grades_activity_test.dart:54-63` |

**Deliberately not changed:** A4 and A5 need a native session-contract migration (new `MethodChannel` + public API + widget-provider migration). That is a design change beyond the Step 9 boundary and is proposed, not improvised.

---

## 5. Evidence and root cause

### A1 — swallowed purge failures
**Root cause.** `_bindAccount`, `_verifyAccountBinding` and `logout` each wrapped `_cacheStore.purgeAccount(...)` in a bare `try/catch` that only logged. The obligation to delete the directory died with the failure, while the directory (and its records) survived. Because the account key is derived from the login name plus a stable install salt, a later login with the same name mapped to the same directory and could read the previous session's records.

**Mitigation.** The pending obligation is durable when `SharedPreferences` accepts the marker write:
* `AccountStore.pendingPurgesKey` (`cache_pending_purges_v1`) stores the account keys whose directory still has to be deleted (`account_store.dart:183,354-384`).
* `AppState._purgeAccountCache()` (`app_state.dart:2081`) returns `false` on failure and records the key as pending; `_retryPendingPurges()` (`:2117`) re-attempts at restore (`:886`) and login (`:1956`).
* `AppState.accountKey` (`:163`) returns `null` while the current key is pending → `CacheRepository` and therefore `SyncCoordinator` see no bound account → the cache is unreachable for that account. The app stays signed in: `_loadAll`'s `cacheBound == false` branch fetches straight from the API (`app_state.dart:1132,1147,1166,1188`).
* On a binding-witness mismatch the witness is **not** rewritten when the purge failed, so later verification retries the deletion instead of accepting records that may belong to another student.

**Unresolved combined failure.** If `purgeAccount()` fails and `markPurgePending()` also fails, no durable quarantine can be guaranteed with the current storage design. The transition aborts with the prior durable account binding retained. After process restart, that account may be restored and its old cache hydrated because no marker survived. This preserves owner isolation from a different account, but does not meet a strict “no potentially stale cache after restart” guarantee. A separate durable quarantine primitive is required to close this case; Step 9 does not claim it is solved.

### A2 — portal session without a principal identity
**Root cause.** The portal parsers and fixtures expose no principal identifier, so the app cannot tell *whose* SIGAA session the WebView holds. The previous account's cookies survive an API-level account switch and can serve the previous principal's data.

**Fix (fail-closed).** The portal session is dropped whenever the bound account changes (`app_state.dart:1960-1970` → `classic_data_controller.dart:425`), and the classic content cache is invalidated at the same moment. `ClassicDataController.clearPortalCookies()` clears the cookies without detaching the transport, and the cleanup failure can never fail the switch (`classic_data_controller.dart:433-439`).

**Residual limitation.** If the *same* account links the portal to a different SIGAA principal, the app cannot detect it — the portal exposes no identifier. A complete fix needs a principal identifier from the portal (or a per-link session nonce), which is a public-API/protocol change and is out of Step 9 scope.

### A3 — swallowed backup-exclusion failure
**Root cause.** `CacheBackupExclusion.exclude()` caught `MissingPluginException` and `PlatformException` and returned normally; `CacheLocation.resolveRoot()` did the same. A failure therefore looked exactly like success, and the app went on writing academic data into a directory iOS may copy into iCloud or a device backup. The iOS host (`ios/Runner/AppDelegate.swift:75-95`) returns `true` on success and a `FlutterError` on failure — the Dart side simply discarded the distinction.

**Fix.** The guarantee is now explicit and fail-closed:
* `CacheBackupExclusion.exclude()` throws `CacheBackupExclusionException` (path-free, host-message-free).
* `CacheLocation.isBackupExcluded(root)` returns the truth: `true` on platforms without a backup switch, `true` on iOS only after the host confirmed it, `false` otherwise. A failed attempt is retried on the next call, so a transient host error does not disable the cache for the session.
* `FileCacheStore.write()` consults the probe *before the first byte is written* and refuses the write when the guarantee is missing. Reads and deletions stay available, so the data already on the disk can still be shown and removed.
* `PRIVACY.md` was updated to state the behaviour exactly.

**Consequence, stated plainly:** if the iOS host cannot mark the directory, the app stops caching (the sync reports a persistence error and publishes nothing) instead of risking a backup copy. Non-iOS platforms are unaffected — `isBackupExcluded()` short-circuits to `true` there.

### A6 — obsolete hydration publishing stale freshness
**Root cause.** `_invalidateGrades()` cleared the in-memory grade state but did not stop a cache read that was already waiting for the disk. When that read completed it wrote a freshness computed from data the invalidation had just discarded.

**Fix.** `SyncCoordinator` keeps a per-resource epoch. `invalidateResource(id)` bumps it; `readCached` and `readAllCachedAndHydrate` capture the epoch before the read and discard the publication when it changed. `AppState._invalidateGrades()` calls `syncCoordinator.invalidateResource(ResourceCatalog.grades.id)`, and `AppState._hydrateGradesFromCache()` captures `_gradesEpoch` and compares it before publishing the grades.

### I-A — a re-read manufacturing a successful validation
**Root cause.** `readAllCachedAndHydrate` recomputed the freshness from the record age alone. A scope whose last attempt was `incomplete` therefore became `fresh` again merely by being re-read, and `SyncState.copyWith` (which deliberately preserves `lastOutcome`/`consecutiveIncomplete`) left the two axes contradicting each other.

**Fix.** `_hydrationFreshness()` keeps the incomplete result for the same validation: only a newer validation may promote the scope. A read never sets `lastOutcome` and never resets the streak.

---

## 6. Files changed

### Production code (this session)

| File | Change |
|---|---|
| `lib/state/app_state.dart` | Redacted diagnostics (A7); pending-purge obligation, `accountKey` gate, purge retry, witness protection (A1); account-switch portal-session drop (A2); grades startup hydration + epoch guard (A6, offline grades); `classicDataOverride` test seam; `_defaultCacheStore()` wiring the backup probe |
| `lib/data/cache/account_store.dart` | `pendingPurgesKey`, `pendingPurges()`, `markPurgePending()`, `clearPurgePending()` (A1) |
| `lib/data/cache/cache_backup_exclusion.dart` | `CacheBackupExclusionException`; `exclude()` now fails instead of swallowing (A3) |
| `lib/data/cache/cache_location.dart` | `isBackupExcluded()` probe; `resolveRoot()` establishes the guarantee before handing the root out (A3) |
| `lib/data/cache/cache_store.dart` | `backupExclusionProbe`; `write()` refuses to write while the exclusion is not established (A3) |
| `lib/data/sync/sync_coordinator.dart` | Per-resource epoch + `invalidateResource()` (A6); `_hydrationFreshness()` (I-A) |
| `lib/features/classic/classic_data_controller.dart` | `clearPortalCookies()` (A2); injectable cookie cleanup; cleanup failures never propagate |

### Documentation

| File | Change |
|---|---|
| `PRIVACY.md` | The offline-cache bullet now states the iOS exclusion, the fail-closed behaviour and the platform-by-platform truth |

### Tests

| File | Change |
|---|---|
| `test/cache/pending_purge_test.dart` | **New** — 4 tests: failed logout purge keeps the obligation and the next login deletes the records; a pending purge keeps the account cache unreachable while the app stays usable; a failed mismatch purge does not rewrite the witness; a failed switch purge never hands the previous records to the new owner |
| `test/cache/grades_offline_hydration_test.dart` | **New** — 3 tests: the cached grades are published at startup without the portal; the startup hydration does not wait for the grade loader; an invalidated hydration does not publish the grades |
| `test/sync/obsolete_hydration_test.dart` | **New** — 8 tests: an invalidated hydration publishes nothing (scoped + single read + the non-invalidated control); a re-read never erases an incomplete attempt, never manufactures a successful validation, lets a newer validation become fresh, and keeps an aged record unverified |
| `test/classic_portal_session_isolation_test.dart` | **New** — 4 tests: the portal session can be dropped without the transport; a cleanup failure never breaks the caller; an account switch drops the previous portal session; the same account keeps its portal session |
| `test/cache/cache_location_test.dart` | The three "swallows" expectations replaced by the fail-closed expectations (A3) |
| `test/cache/cache_store_contract_test.dart` | New group "FileCacheStore backup exclusion": write refused, write allowed, reads/deletes still available, the probe is consulted before the first byte (A3) |
| `test/cache/fake_cache_store.dart` | `failNextPurge` seam (A1) |
| `test/app_state_grades_activity_test.dart` | `_StubCredentials.clear()` override (I-B) |

### Preserved Phase 2/3 work (not authored in this session, not discarded)

`lib/app/app.dart`, `lib/l10n/app_en.arb`, `lib/l10n/app_pt.arb`, the three generated l10n files, `lib/widgets/sync.dart`, `lib/widgets/sync/global_sync_indicator.dart`, `lib/widgets/sync/sync_notice_banner.dart`, `test/sync/sync_state_axes_test.dart`, `test/widgets/sync/global_sync_indicator_test.dart`, `test/widgets/sync/sync_notice_banner_test.dart`, plus the untracked `lib/widgets/cache_status_banner.dart`, `test/cache/airplane_mode_test.dart`, `test/cache/cache_status_banner_test.dart` and the ten untracked report documents.

---

## 7. Tests added

| Suite | New tests | What they lock |
|---|---|---|
| `test/cache/pending_purge_test.dart` | 4 | The purge obligation survives a failure (durable, retried, cache unreachable, witness intact) |
| `test/cache/grades_offline_hydration_test.dart` | 3 | The grades are restored from the disk without the portal; an invalidation still wins |
| `test/sync/obsolete_hydration_test.dart` | 8 | The epoch guard; the incomplete result is not erased; no manufactured success; aged records stay unverified |
| `test/classic_portal_session_isolation_test.dart` | 4 | The portal session is dropped on an account switch and kept for the same account |
| `test/cache/cache_store_contract_test.dart` | 4 | The write refusal and the read/delete availability |
| `test/cache/cache_location_test.dart` | 3 (rewritten) | The fail-closed exclusion contract |

**Net new test count: 23** (19 in the four new files + 4 in the new `FileCacheStore backup exclusion` group), plus 3 rewritten expectations. Full-suite total: **877 passing** (the tree without this session's new tests contains 854).

---

## 8. Validation performed

| Check | Command | Result |
|---|---|---|
| Targeted suites | `flutter test test/cache/ test/sync/` | **331 passed** |
| Targeted suites | `flutter test test/widgets/ test/app_state_grades_activity_test.dart test/l10n_test.dart` | **51 passed** |
| New suites | `flutter test` on the four new files | **19 passed** (4 + 3 + 8 + 4) |
| `FileCacheStore backup exclusion` group | `flutter test test/cache/cache_store_contract_test.dart` | **47 passed**, of which 4 are new |
| Earlier full-suite run | `flutter test` | **877 passed, 0 failed** at that earlier snapshot |
| Static analysis | `flutter analyze` | **No issues found** |
| Whitespace | `git diff --check` | **Clean** — no whitespace errors in the tracked changes |
| Localization parity | key-set + placeholder comparison of `app_en.arb` / `app_pt.arb` | **275 keys each, 0 keys missing on either side, 0 placeholder mismatches** |
| L10N idempotency | `flutter gen-l10n` (with `l10n.yaml` present) + checksum comparison | **Idempotent** — the generated files did not change |
| Format | `dart format --output=none --set-exit-if-changed` | See the note below |

### Format-check note (honest reporting)

The local toolchain is **Dart 3.14.2 / Flutter 3.50.2**. Its formatter uses the *tall* style, while the committed repository was formatted with the older *short* style: `dart format --output=none --set-exit-if-changed lib/ test/` flags **36 files, 16 of them in `lib/`** — and every one of those files is either untouched by this session (`lib/features/overview/academic_summary_card.dart`, `lib/features/profile/update_dialog.dart`, `test/updates/*`, …) or was already drifting in the recovered Phase 2/3 state. The drift is therefore **pre-existing and caused by the SDK version**, not by these changes.

Every diff the new formatter produces in the files touched here is a tall-vs-short style artifact (indentation and line-splitting preference), not a formatting defect. The touched files were therefore kept in the repository's prevailing short style, consistent with the surrounding code. The project's CI (`.github/workflows/build-app.yml`) runs `flutter analyze` and `flutter test` only — there is **no format gate** in CI.

---

## 9. Remaining risks and open items

1. **A4 / A5 — native session contract (unfixed by design).** The Android `AppFunction` service and `today_widget_background.dart` still read and write the legacy `flutter.session_json` key without an epoch check. **Proposal, not implementation:** introduce a canonical session record with a monotonic epoch, expose it to the native side through a new `MethodChannel` (or a documented public API), migrate the AppFunction, the widget provider and the Dart worker in one change, and retire `session_json` once the migration is in place. The rejected alternative ("legacy ≠ canonical ⇒ discard canonical") is unsafe while A4 lets the native refresh rewrite the legacy key — it would sign live users out.
2. **A2 — residual portal-identity limitation.** Dropping the session on an account switch is fail-closed, but the app still cannot detect that the *same* account linked the portal to a different SIGAA principal. A complete fix needs a principal identifier from the portal (protocol change, out of scope here).
3. **A3 — fail-closed cache on a broken iOS host.** If `excludeFromBackup` fails on iOS, the app stops caching and the sync reports a persistence error instead of publishing the fetched value. This is the intended trade-off (privacy over convenience); it is visible to the user and documented in `PRIVACY.md`.
4. **A1 — combined deletion/marker-storage failure is unresolved.** The current guard aborts the transition, but because no durable marker exists, restart can restore the old owner and hydrate its cache. See §5 for the exact limitation; do not treat A1 as fully solved.
5. **No device-level verification.** There is no Android/iOS device or emulator in this environment, so the *radio-off* airplane-mode run could not be executed here. The automated airplane-mode acceptance test (`test/cache/airplane_mode_test.dart`, Phase 3) exercises the same cache-first guarantees at the Dart level; the manual device procedure remains documented in `docs/step9_phase3_report.md`.
6. **No native rebuild.** The iOS/Android native code was not rebuilt or run; the Swift/Kotlin findings (A4) were read statically.

---

## 10. Exact offline status

### Grades — **FIXED** (previously broken)

* **Root cause.** The grades were cached per course section (`grades#<courseSectionId>`) but were only ever published by the loader that runs through the SIGAA WebView. `ensureGradesLoaded()` is gated behind `_canLoadGrades` (`classicLinked && classicData.ready`), and in airplane mode the portal never becomes ready, so the cached records were never read back — the screen stayed empty although the data was on the disk.
* **Fix.** `_hydrateCachedStartupData()` now calls `_hydrateGradesFromCache()` (`app_state.dart:1047`), so the startup path publishes the cached grades, the per-subject rows (`gradeSubjects`) and the scoped freshness without waiting for the portal.
* **Verification.** `test/cache/grades_offline_hydration_test.dart` — 3 tests, including one that proves the startup hydration works when the loader cannot run at all (`ensureGradesLoaded()` yields nothing, the startup path still publishes the grades) and one that proves an invalidation still wins over the hydration.
* **Status in the user's IPA:** the IPA was built from Phase 1 only, so it contains **neither** this fix **nor** the Phase 2/3 banner work. A new build is required.

### Course content — **EXPECTED LIMITATION, NOT FIXED** (Tier 2, deferred)

* The course content (the `courses` card / `CourseSection` list and the per-course pages) is served by the SIGAA WebView, which needs a live portal session. It is **not** part of the Tier-1 offline cache.
* This is a deliberate scope decision, not an oversight: `docs/offline-cache-plan.md` §1.2 and `docs/step9_outline.md:70` assign the course content to **Tier 2**, i.e. to a later step. Implementing it here would mean building a content cache — a Step 10+ feature — and would violate the phase boundary.
* **Consequence, stated exactly:** in airplane mode the app shows the cached profile, enrollments, schedule and grades, and the course-content area stays empty until the portal is reachable again.

---

## 11. Confirmation that nothing was discarded

* No file was deleted, emptied, truncated or reset. `git reset`, `git clean`, destructive `git checkout`/`git restore`, rebase, squash and history rewriting were **not** used.
* The Phase 2/3 work is intact: every one of the 13 originally modified tracked files and all 13 originally untracked paths is still present (the tracked set grew from 13 to 24 and the untracked set from 13 to 18 — four new test files and this report — because nothing was removed).
* The four subagent audit reports were **moved** from the repository to `/tmp/opencode/` (`subagentA_AUDIT_REPORT.md`, `subagentC_AUDIT_REPORT.md`, and the two others), not deleted.
* The l10n regression was fixed by regenerating with `flutter gen-l10n`; the generated files are now pure additions relative to `HEAD`, and `lib/app/l10n.dart` is byte-identical to `HEAD` again.
* The docs and report files that were already in the working tree are all still there.

---

## 12. Confirmation that nothing was staged, committed or pushed

* `git diff --cached --stat` → **empty**. The index is untouched.
* `HEAD` is still `4a7947d226954bf7ae7ba8ab62f4e160632fc8b4`; `HEAD^` is still `ec5f627c0d6c06a179eb866e189d7269aad4320a`. No commit was created.
* `origin/cache` is still `4a7947d226954bf7ae7ba8ab62f4e160632fc8b4`. **No push** was performed and no branch was force-updated.
* `git status -sb` → `## cache...origin/cache` — the branch is level with its remote; the only difference is the uncommitted working tree described above.
* `git add -A` was never run; no file was staged individually either.

**The work is complete and stops here.**

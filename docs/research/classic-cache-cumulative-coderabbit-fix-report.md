# Cumulative CodeRabbit fix report — classic cache + background sync

Companion to `docs/research/classic-cache-cumulative-coderabbit-audit.md`
(which carries the per-finding final classifications and evidence).

## 1. Summary of changes

Audited **both** CodeRabbit review batches cumulatively (a finding absent from
the newest review was not treated as fixed), implemented every still-valid or
partially-fixed finding, and added regression coverage. No commits, pushes,
stashes, resets, or cleanups were performed; all pre-existing work was
preserved.

Areas touched:

- `lib/data/cache/cache_file_lock.dart` — unchanged this pass (previous fixes verified; new deadline test).
- `lib/data/cache/classic_academic_cache.dart` — deletion verification can no longer acknowledge success when the account directory cannot be enumerated (A6); backup/primary temp artifacts are removed after failed writes or renames (A10); provenance contract documented on `mutate` (G2).
- `lib/data/cache/classic_cache_codec.dart` — optional-field validators (`_optionalString`/`_optionalDate`/`_optionalDouble`): valid nulls accepted, wrong-typed optionals reject the entry (C1/C2); `decodeList` rejects invalid items individually instead of aborting the whole list (C4); participants pages reject rows individually.
- `lib/data/cache/classic_cache_schema.dart` — provenance documentation clarified: the marker is written by the checked producer paths and re-verified on read; `mutate` itself does not police origin (G2).
- `lib/data/cache/classic_cache_sync.dart` — grade-specific freshness (`ClassicCacheStatus.gradesStale`) (D1); final session-currentness recheck returning the established skipped result (D2); content-based grade change detection (D3); failure-metadata write isolated from the original error (D4/D5); 30-minute refresh lease plus abandoned-marker recovery (D6); grade-callback write failures captured around `Future.wait` with the pass settled afterwards and the complete-pass timestamp untouched on failure (D9); `sessionExpired` propagates as `authRequired` from `onSubjectFailed` (D10); busy non-waiting skip reads no disk (D11); post-complete-pass roster reconciliation (D12).
- `lib/integration/classic/classic_cache_background_sync.dart` — per-request completion tokens on both the HTML (`__sigT`) and binary (`__sigBT`) channels; late callbacks can neither publish into a newer request's slots nor be read by its poller (E1–E4).
- `lib/integration/classic/classic_content_controller.dart` — a value hydrated mid-load survives a later live-load failure on both `_begin` and `_loadAttendance`, with the error kept observable (F1); `fromCache` cleared on successful live attendance loads; guarded non-seed publication path `publishRefreshedContent` for refresh results (F3).
- `lib/state/app_state.dart` — durable per-account deletion ledger (`classic_pending_cache_deletions` via `SessionRecordStore.exclusive`) recorded before credentials are cleared, surviving process death, drained at session start and on every logout (B1/B2/B4/B9); current-account credentials take precedence over stale in-memory handoffs (B4); epoch captured before `_getClassicCacheScope()` and re-verified in hydration, manual refresh, and clear-cache (F9); skipped refresh settles `refreshRunning` (F5); transient restore failures hydrate the session-scoped cache while expired-session handling stays separate (F6); hydration merges cached grades into unresolved subjects during live loads (F7); manual refresh publishes refreshed courses/grades through guarded non-seed paths (F3); attendance hydration resolves cached section names with the section id as identifiable fallback (F4); SWR keys off grade-specific freshness (D1).
- `test/classic_academic_cache_test.dart` — isolate lock test now communicates events to the parent and asserts exactly four events before ordering (G1, was vacuous); deadline test (A1); absent-primary backup recovery (A11); two valid-JSON/wrong-type recovery tests (A12/C6); per-decoder wrong-typed-optional rejection (C1/C6); `decodeList` per-item test (C4); enumeration-failure deletion test (A6); timestamp-only grade rewrite test (D3); grade-specific freshness test (D1); lease recovery test (D6); injected subject-write-failure test (D9); sessionExpired→authRequired test (D10); both-locks-held busy skip test (D11); roster reconciliation test (D12).
- `test/classic_content_controller_test.dart` — mid-flight hydration survival for `_begin` and `_loadAttendance` (F1/F2) with a gated failing source.
- `test/classic_cache_app_state_test.dart` — durable obligation recorded before credential clearing (B1); failed-A-deletion never redirects B's logout (B4); previous-process obligation drained (B2); skipped refresh settles the running status (F5).
- `test/logout_test.dart` — test doubles override `read()` so the logout flow's scope resolution stays platform-channel-free in widget tests (the production code now legitimately reads credentials during every logout).
- `docs/CLASSIC_CACHE_BACKGROUND_SYNC_REPORT.md`, `docs/plans/classic-cache-background-sync.md` — verified process death (`am kill`/task dismissal) explicitly distinguished from Android Settings Force stop, which was not exercised and requires explicit user app start before work resumes (G3–G6).

## 2. Every finding and its final classification

See the audit matrix — final classifications for all 51 findings across areas
A–G: **48 fixed and verified, 0 still valid, 0 partially fixed, 3 not
applicable/guard items** (F10 guard, plus the two code-verified-with-caveat
notes are counted inside "fixed and verified" — E1–E4 are fixed and
code-verified but explicitly not device-verified).

## 3. Findings fixed, with code paths and regression tests

All remediations are listed per finding in the audit matrix with file paths
and the covering regression test. Highlights of the reproduced-bug tests:

- **B4 (reproduced)**: with a storage-level deletion failure for alice, the
  pre-fix single-field handoff made bob's logout target alice's scope and skip
  bob's own cache. Test now asserts bob's cache is deleted, alice's data
  remains, and the durable ledger still tracks alice.
- **D9 (reproduced)**: a failing subject write previously escaped
  `Future.wait`, so `finishGradesRefresh` never ran and the persisted
  `refreshRunning` marker stuck forever. The injected-failure test asserts the
  pass settles partial, the marker clears, the successful write survives, and
  the complete-pass timestamp does not advance.
- **G1 (reproduced)**: the isolate lock test's assertions previously ran
  against an empty parent-side list (isolate-local `log` copy), making the
  test vacuous.
- **A6 (reproduced)**: with an un-enumerable account directory the deletion
  previously reported success; it now fails explicitly.
- **F1 (reproduced)**: hydration landing while a live load ran was destroyed
  by the load's failure; both controller paths now preserve it.
- **F5 (reproduced)**: a skipped refresh left `refreshRunning` true with UI
  controls disabled; the pre-refresh status is restored.

## 4. Findings not fixed, with explanation and remaining risk

None. Two explicit verification caveats:

- **E1–E4 (background transport tokens)**: fixed and verified by code
  inspection and analysis; no automated test exercises WebView callback timing
  because the test harness has no offscreen WebView (the existing background
  suite asserts the worker reports failure rather than faking success
  off-device). Remaining risk: a device-level late-callback scenario is
  unverified; the token guard is also defense-in-depth on top of request
  serialization.
- **A2 (stale-marker restore window)**: a sub-microsecond window where a
  restored marker could replace a just-created contender marker self-heals via
  the OS-lock layer and token-guarded marker release; documented, not
  deterministically testable.
- **Foreground `ClassicDataController` JS bridge** shares the pre-fix
  global-slot pattern. The reviewed findings scoped Area E to the background
  transport; the foreground parity is recorded in the audit as a follow-up
  risk (changing the primary foreground transport was deliberately out of
  scope for this pass).

## 5. Tests and analyzers actually executed, with results

- `flutter analyze` → **No issues found!**
- `(cd tool && dart analyze .)` → **No issues found!**
- `flutter test` (full suite) → **692/692 passed** (baseline was 671; +21 new
  regression tests; one pre-existing leftover-temp expectation updated to
  assert the new A10 cleanup behavior while keeping leftover-ignored-by-reads
  coverage).
- Focused runs during development: `classic_academic_cache_test.dart` (36/36),
  `classic_cache_app_state_test.dart` + `classic_content_controller_test.dart`
  + `logout_test.dart` (30/30), `classic_cache_background_test.dart` (31/31 at
  the mid-point), plus the full suite twice (once mid-implementation against
  the lib changes, once final).

## 6. Tests that could not be performed and why

- **Device tests**: no physical device was attached for this pass. All
  physical-device claims in the docs are now scoped to what was previously
  verified (process death handling), and Android Settings Force stop is
  explicitly marked not exercised (G3–G6).
- **WebView late-callback timing (E1–E4)**: no offscreen-WebView test harness
  exists; covered by code verification only (see §4).
- **True cross-process lock contention**: the lock tests cover cross-isolate
  serialization and the acquisition deadline; a genuine second *process*
  contender is not reproducible in the Flutter test harness.

## 7. Final Git state

- Branch: `cache`
- HEAD before this work: `e8d399f92c0b8a7107838436de8d08b7fe7b36cd`
- Working tree: modified files listed below, untracked research docs added;
  **nothing staged, committed, pushed, stashed, reset, or cleaned** by this
  work.

Modified:
- `lib/data/cache/classic_academic_cache.dart`
- `lib/data/cache/classic_cache_codec.dart`
- `lib/data/cache/classic_cache_schema.dart`
- `lib/data/cache/classic_cache_sync.dart`
- `lib/integration/classic/classic_cache_background_sync.dart`
- `lib/integration/classic/classic_content_controller.dart`
- `lib/state/app_state.dart`
- `test/classic_academic_cache_test.dart`
- `test/classic_cache_app_state_test.dart`
- `test/classic_content_controller_test.dart`
- `test/logout_test.dart`
- `docs/CLASSIC_CACHE_BACKGROUND_SYNC_REPORT.md`
- `docs/plans/classic-cache-background-sync.md`

Untracked (new):
- `docs/research/classic-cache-cumulative-coderabbit-audit.md`
- `docs/research/classic-cache-cumulative-coderabbit-fix-report.md`

## 8. Preservation confirmation

`git status` at the start of this task reported a clean tree on `cache` @
`e8d399f` (nothing staged, unstaged, or untracked), so there were no
pre-existing modifications or untracked files to preserve. During this work no
commit/push/stash/reset/rebase/clean/discard operation was run; every change
above is confined to the listed files, and the two research documents are new
untracked files. A temporary bisect test (`test/_tmp_logout_bisect_test.dart`)
was created during diagnosis of the logout widget-test hang and **deleted**
before the final validation runs.

---

## 9. Fresh `coderabbit review --agent` batch (post-remediation)

A fresh review was run after §1–§8 were completed. It produced 11 major
findings and 2 unverified concerns; all 13 were reproduced/verified against the
working tree and fixed. Details and evidence are in §H of the audit document.

Key fixes:

- **H1**: lock stale-marker recovery now makes its ownership decision
  synchronously while reclaiming the canonical pathname (no await gap).
- **H2**: roster reconciliation runs before `finishGradesRefresh`, so a
  complete-pass marker is only fresh when the snapshot matches the roster.
- **H3**: content-controller `fromCache` provenance persists across failed
  refresh attempts; `revalidated` tracks the automatic pass separately.
- **H4**: background grade-write failure handlers attach at write creation;
  `Future.wait(pending)` drains every write before settling the pass.
- **H5**: attendance merges by section ID; failed rows never overwrite
  known-good rows.
- **H6**: off-origin navigation is blocked, and the origin check runs before
  the credential-fill bridge runs. Code-verified only (no offscreen WebView).
- **H7**: `cache == null` now throws `StateError`.
- **H8**: live grade callbacks track their cache writes (`Future<bool>`);
  `_runGradesLoad` awaits them before finishing the pass and marks a failed
  write as non-complete while preserving live grades.
- **H9**: a failed credentials read is distinguished from an absent record and
  fails logout retryably instead of destroying the only identifier of an
  account cache still owed deletion. Test credential doubles now override
  `read()`.
- **H10**: sync results expose validated resources/subjects; manual refresh
  publishes only those, never retained stale fallback rows.
- **H11**: unconfirmed deletion-ledger writes fail before credentials are
  cleared.
- **H12** (concern): `classicLinked` is cleared at the start of `_performLogout`
  so no foreground write can adopt the logout epoch and recreate the departing
  account's cache.
- **H13** (concern): the background retry-budget test injects a failing
  transport instead of relying on an off-device platform exception.

## 10. Final validation (after fresh review batch)

- `flutter analyze` → **No issues found!**
- `(cd tool && dart analyze .)` → **No issues found!**
- `flutter test` (full suite) → **694/694 passed** (671 baseline + 23 new
  regression tests; the two newest are the H8 write-failure pass test and the
  H10 validated-only publish test in `test/classic_cache_app_state_test.dart`).
- `git diff --check` → clean.
- No device tests were run; H6 remains code-verified only.

## 11. Updated Git state (unchanged policy)

Branch `cache`, HEAD still `e8d399f92c0b8a7107838436de8d08b7fe7b36cd`. Nothing
was staged, committed, pushed, stashed, reset, or cleaned. Additional modified
files relative to §7: `lib/data/cache/cache_file_lock.dart`,
`test/api_first_grades_test.dart`, `test/app_state_grades_lifecycle_test.dart`,
`test/app_state_grades_test.dart`, `test/classic_cache_background_test.dart`,
`test/classic_grades_diagnostic_export_test.dart`, `test/grades_screen_test.dart`,
`test/service_health_session_scope_test.dart`, `test/session_restore_test.dart`.

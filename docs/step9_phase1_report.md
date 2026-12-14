# Step 9 — Phase 1 Report: Data Layer and State Aggregation

**Phase:** 1 of 4 (data layer and state aggregation)
**Date:** 2026-12-13
**Status:** `PHASE 1 APPROVED — READY FOR REVIEW`

Phase 2 (the `CacheStatusBanner`) has **not** been started. This phase stops at the
Phase 1 gate, as instructed.

---

## 1. Git snapshot

| Item | Value |
|---|---|
| Branch | `cache` |
| HEAD | `ec5f627c0d6c06a179eb866e189d7269aad4320a` |
| Upstream | `origin/cache` (HEAD == upstream, ahead 0 / behind 0) |
| `git diff HEAD` (tracked, before this phase) | empty |
| Commits created | none |
| Pushes | none |

**Changed tracked files (3):**

| File | Change |
|---|---|
| `lib/data/sync/sync_coordinator.dart` | +266 lines: `SyncResourceState`, `resourceState()`, `readAllCachedAndHydrate()`, the composite-activity bracket, build-safe notification |
| `lib/features/classic/classic_content_controller.dart` | +183/−72: attendance scoped hydration + attendance composite bracket (batch, retry, invalidate) |
| `lib/state/app_state.dart` | +22/−4: grades scoped hydration + grades composite bracket + cancel on invalidation |

**New untracked files (2, both tests):**

- `test/sync/sync_state_axes_test.dart`
- `test/app_state_grades_activity_test.dart`

**Pre-existing untracked artifacts, preserved untouched (4):**

- `docs/step9_outline.md`
- `docs/step9_refinement_report.md`
- `step8-audit-report.md`
- `step8-remediation-report.md`

**Not modified:** `docs/offline-cache-plan.md` (0 tracked diffs, 0 status entries).
No history was rewritten; no commit, amend, rebase or reset was performed.

---

## 2. Critical semantic verification (freshness vs. usable cache)

**Question:** is `freshness != unknown` equivalent to "a valid cached value is actually
available"?

**Answer: yes, by construction of the app's own write/read paths.** Evidence:

| Evidence | Location |
|---|---|
| `hasUsableValue => freshness != Freshness.unknown` | `lib/data/sync/sync_state.dart:70` |
| `CacheRepository.read` defaults to `requireComplete: true` — an incomplete record is never returned | `lib/data/cache/cache_repository.dart:105` |
| `CacheRepository.readAll` defaults to `requireComplete: true` — incomplete records are skipped per scope | `lib/data/cache/cache_repository.dart:134` |
| `CacheRepository.write` stores `complete: true` by default; the engine writes `complete: true` | `cache_repository.dart:171`, `lib/data/sync/sync_engine.dart:126` |
| `SyncCoordinator.record` rejects an incomplete value (`spec.isValueComplete`) and calls `recordIncomplete` instead | `lib/data/sync/sync_coordinator.dart:540` |
| `recordIncomplete` sets `unknown` when the scope never had a success, `stale` when a retained value exists | `sync_coordinator.dart:605-629` |
| `_finalizeRun`: an incomplete result without a pre-run record → `unknown`; a failure keeps the aged/current freshness | `sync_coordinator.dart:724-739` |
| `readCached` / `readAllCachedAndHydrate` publish a state only for a record that exists | `sync_coordinator.dart:310`, `:345` |
| The app never deletes a cache record outside the account purge, and the purge is paired with `syncCoordinator.reset()` | `lib/state/app_state.dart:1905`, `:2028` |

**Consequence for the implementation:** the aggregate uses the actual usable-cache
predicate `SyncState.hasUsableValue` (identical to `freshness != unknown`) as the gate
for all three global conditions. No new cache-availability subsystem was added.
The one theoretical divergence (the cache file being removed behind the app's back,
outside the app's write path) cannot occur through any code path in the app.

---

## 3. Implementation

### 3.1 Derived resource aggregate (`lib/data/sync/sync_coordinator.dart`)

`SyncResourceState` is a **read-only, derived** snapshot. It is computed on demand by
`SyncCoordinator.resourceState(resource)` and is **never stored**: there is no second
state owner and no persisted aggregate state, so it cannot drift from the per-scope
states it derives from.

The aggregate folds the unscoped key (`grades`) and every scoped key
(`grades#<courseSectionId>`). The key match is prefix-safe (`grades#`), so a resource
whose id is a prefix of another (`grades_extra`) is never folded in (tested).

| Field | Rule |
|---|---|
| `freshness` | Most pessimistic among the scopes that hold a usable value: `unverified > stale > fresh`. A scope with no usable value does not drag the resource down. |
| `activity` | Most busy: `syncing > queued > idle`. |
| `lastSuccessAt` | Most recent successful validation across the scopes. |
| `maxConsecutiveIncomplete` | Highest streak across the scopes. |
| `hasOfflineScopeWithCache` | Any scope whose **last completed attempt** was `offline` **and** which still holds a usable value. |
| `hasUnverifiedScopeWithCache` | Any scope past its `maxTrustedAge` **and** which still holds a usable value. |
| `hasRepeatedIncompleteWithCache` | Any scope with `consecutiveIncomplete >= 3` **and** which still holds a usable value. |
| *(no outcome)* | Per decision **P1**: there is no reliable chronology across scopes (`lastSuccessAt` is success-only; map/scope order is not time). The per-scope outcome stays available through `stateFor()`. |

The three conditions are **per-scope** conditions folded into a resource-level
boolean — not an app-wide connectivity inference. A scope that holds nothing to show
keeps all three false, so the screen-level error state owns that case and the global
banner never fires for it (decision **P2/P3**).

### 3.2 Scoped hydration

`SyncCoordinator.readAllCachedAndHydrate(spec)` reads every cached record of a
resource and publishes the per-scope state exactly like `readCached` does for a single
scope (freshness + `lastSuccessAt`, computed from the record's age against the spec's
`softTtl`/`maxTrustedAge`). The scope of a record is the scope of its envelope.

- An **older** record never overwrites a **newer** validation already known for that
  scope.
- `readAllCached()` keeps its previous "no state update" behavior — the pre-existing
  contract is preserved and explicitly tested.
- Wired into the two scoped consumers: `AppState._hydrateGradesFromCache` (grades) and
  `ClassicContentController._ensureAttendanceCached` (attendance).

### 3.3 Composite activity bracket

New coordinator APIs (all state lives in the coordinator):

- `beginCompositeActivity(resource)` → token; publishes `SyncActivity.syncing` on the
  **unscoped** resource key.
- `endCompositeActivity(resource, token)` → back to `idle` **only when the last
  operation for that resource finishes**.
- `cancelCompositeActivity(resource)` → releases the activity when the operations
  themselves are invalidated.

Because each operation owns its own token, an obsolete operation can never clear the
activity of a newer one, and concurrent/dedup operations never produce a premature
idle. `reset()` clears the tokens.

Wiring (begin **before** the operation, end on **every** terminal path):

| Site | Begin | End / cancel |
|---|---|---|
| `AppState._runGradesLoad` (grades batch) | before the queue run | `finally`: success, failure, exception, cancellation, refused queue, unhealthy transport |
| `AppState._invalidateGrades` | — | `cancelCompositeActivity` (the activity must not outlive the invalidated operations) |
| `ClassicContentController._loadAttendance` (attendance batch) | before the queue run | `finally`: every terminal path |
| `ClassicContentController.retryAttendance` (single-row retry) | before the read | `finally`: success, failure, exception, refused operation |
| `ClassicContentController.invalidateAll` | — | `cancelCompositeActivity` |

The existing per-scope grades/attendance state is untouched by the bracket: the
composite activity lives on the unscoped key, the per-scope keys keep their own
freshness/outcome/streak.

### 3.4 Build-safe coordinator notification (necessary consequence)

The bracket makes the coordinator notify its listeners at a point where a widget tree
can be mid-build: `AttendanceScreen.didUpdateWidget` → `_maybeLoad()` →
`ensureAttendance()` → the attendance batch → `beginCompositeActivity()` → the
coordinator notifies → `GlobalSyncIndicator` (a listener) calls `setState` on a tree
that is already building.

This was **demonstrated by a pre-existing test**: `test/responsive_lifecycle_test.dart`
("F: retrying one class leaves the other row untouched") failed with
`setState() or markNeedsBuild() called during build`.

The fix follows the pattern already used by `ClassicContentController.notifyListeners()`
(`lib/features/classic/classic_content_controller.dart:824`): while the scheduler is in
`SchedulerPhase.persistentCallbacks`, the notification is deferred to the end of the
frame. The **state itself is still updated synchronously** — only the notification is
deferred, so a listener that reads the state in the same frame sees the new value.
Without a Flutter binding (pure Dart unit tests) the lookup fails safely and the
notification is delivered immediately (unchanged behavior).

This is a safety guard, not a redesign: the axes, the ownership, the notice semantics
and the `SyncEngine` are unchanged.

### 3.5 Outline conformance

| Outline item | Status |
|---|---|
| Derived read-only `SyncResourceState`, no persisted aggregate, no new state owner | done |
| Aggregate folds unscoped + scoped keys | done |
| Scoped hydration (`readAllCached()` → coordinator state consistent with `readCached()`) | done |
| Composite grades activity bracket (begin before op, end on every terminal path, epoch/request guards respected, obsolete op never clears a newer op, no premature idle, per-scope state preserved) | done |
| No new cache-availability subsystem | done (the existing `hasUsableValue` predicate is the gate) |
| No fundamental `SyncState` axis change, no `SyncCoordinator` redesign, no `SyncEngine` change | done |

---

## 4. Tests

**New files (40 tests, all passing):**

### `test/sync/sync_state_axes_test.dart` — 33 tests

- *Usable cached data is the gate for the global conditions (3)* — the explicit
  freshness-vs-usable-cache distinction: `hasUsableValue` ≡ `freshness != unknown`;
  a scope without a usable value never activates a global condition; a scope with a
  usable value does.
- *Resource aggregate (11)* — scoped folding; unscoped + scoped interaction; other
  resources ignored; id-prefix collision safety; unknown scopes do not drag the
  resource down; freshness precedence (`unverified > stale > fresh`); activity
  precedence (`syncing > queued > idle`); max `lastSuccessAt`; max incomplete streak;
  no aggregate outcome; `reset()` empties the aggregate.
- *The three global conditions (6)* — offline with/without a usable value; one offline
  scope does not speak for the others; unverified; 2 incompletes are not "repeated";
  3 incompletes with/without a usable value.
- *A successful result clears the scope condition (2)* — a successful refresh clears
  the offline condition through the real coordinator lifecycle
  (`sync()` → `offline` → `record()` → cleared); a successful record clears the
  incomplete streak.
- *Scoped cache hydration (4)* — publishes every scope state; an aged record becomes
  `unverified`; hydration never overwrites a newer validation; `readAllCached()` keeps
  its no-state-update behavior.
- *Composite activity (6)* — begin/end on the unscoped key; overlapping operations
  never produce a premature idle; an obsolete operation never clears the activity of a
  newer one; cancel releases; releasing an already cancelled token is a no-op;
  `reset()` clears it.

### `test/app_state_grades_activity_test.dart` — 7 tests

- The grades activity is `syncing` while the batch runs and `idle` afterwards.
- A failed grades load ends the activity.
- Logout during an in-flight load ends the activity (cancellation).
- Logout clears the global conditions of the aggregate (account reset).
- A superseded operation does not clear the activity of its successor (no premature
  idle; obsolete completion).
- A successful load publishes the per-scope grades state (per-scope state preserved).
- The cached grades are hydrated into the scoped state (the `readAllCachedAndHydrate`
  wiring, with the network unable to be the source of the state).

**Commands and results:**

| Command | Result |
|---|---|
| `flutter test test/sync/sync_state_axes_test.dart` | **33 passed**, 0 failed |
| `flutter test test/app_state_grades_activity_test.dart` | **7 passed**, 0 failed |
| `flutter test test/sync test/cache test/app_state_grades_activity_test.dart test/app_state_grades_lifecycle_test.dart` | **309 passed**, 0 failed |
| `flutter test` (full suite) | **806 passed**, 0 failed (baseline 766 + 40 new) |

**Skipped tests:** none. No test was skipped, disabled, tagged out or weakened; no
existing test was modified. All new tests use deterministic fakes (`FakeCacheStore`,
`FakeClassicSource`, gated portal reads) — no real network, no timers, no polling.

**Failure found and resolved during this phase (not a skipped test):**
`test/responsive_lifecycle_test.dart` ("F: retrying one class leaves the other row
untouched") failed with `setState() or markNeedsBuild() called during build` once the
composite bracket started notifying the coordinator from a widget-build path. It was
fixed in the implementation (the build-safe notification, §3.4) — **the test was not
changed** — and it passes in the full suite.

**Cache-first behavior:** verified intact. The cache tests (`test/cache/…`, 44 tests)
pass unchanged, `readAllCached()` keeps its previous no-state-update contract, and the
hydration path only *adds* state — it never deletes or rewrites cached data.

---

## 5. Static analysis

| Check | Command | Result |
|---|---|---|
| Analyzer | `flutter analyze` | **No issues found!** (1.9 s) |
| Format (touched + new files) | `dart format --output=none --set-exit-if-changed lib/data/sync/sync_coordinator.dart lib/state/app_state.dart lib/features/classic/classic_content_controller.dart test/sync/sync_state_axes_test.dart test/app_state_grades_activity_test.dart` | **5 files, 0 changed** |

(The repository is not uniformly `dart format`-clean at HEAD; only files that were
already clean and the new files were formatted — no formatting-only churn.)

---

## 6. Diff review

**Scope compliance**

- Changed: the coordinator, the two scoped hydration call sites, the two composite
  bracket call sites, and two new test files. Nothing else.
- `docs/offline-cache-plan.md` is **unmodified**.
- No banner, no `GlobalSyncIndicator` change, no `SyncNoticeListener` change, no
  localization change — those are Phases 2 and 3.
- No polling, timers, schedulers, `WorkManager`, native workers, daemons or OS
  background execution.
- No prefetch/budget (Step 10), no `ChangeDetector`/`SyncNotice` semantics (Step 11),
  no diagnostics/inspector (Step 12), no Tier 2 (Step 13).
- No new state owner: the aggregate is derived on demand; the composite tokens live
  inside the existing coordinator.
- No raw scope identifiers in UI or logs — the phase adds **no log line at all** and no
  user-facing string.
- No unrelated refactors or formatting-only changes.

**Architectural impact**

- New public read API on the single state owner: `resourceState(resource)`.
- New hydration API on the same owner: `readAllCachedAndHydrate(spec)`.
- Three composite-activity APIs on the same owner.
- One `notifyListeners()` override (build-safe), mirroring an existing pattern in the
  codebase.
- `SyncState`'s three axes are untouched; `SyncEngine`'s fetch/validate/persist
  architecture is untouched; `SyncCoordinator` keeps its single ownership of the
  freshness/activity/outcome state.

**Risks and boundaries**

1. *Deferred notification.* While a frame is being built, a coordinator notification
   is delivered at the end of that frame. The state is already updated synchronously,
   so only the listener rebuild is deferred by one frame. No pure Dart unit test is
   affected (no binding → immediate notification).
2. *Scheduler dependency.* `sync_coordinator.dart` now imports
   `package:flutter/scheduler.dart`. The binding lookup is guarded and falls back to
   immediate notification when there is no binding.
3. *Cost of the aggregate.* `resourceState()` is O(number of state keys) per call — one
   entry per scope (a few dozen at most). Acceptable (decision R8).
4. *No aggregate outcome (P1).* A consumer that needs "the last outcome of the
   resource" must read the per-scope states; this is deliberate.
5. *Grades/attendance batches do not flow through `SyncCoordinator.sync`.* Their
   failures produce `incomplete` (via `recordIncomplete`) but never an `offline`
   outcome, so the banner's offline condition remains reachable for
   profile/enrollments/schedule and for the classic content resources. This boundary
   is **unchanged** by Phase 1 and is carried into Phase 2 as a documented limitation.
6. *Hydration adds state entries.* `readAllCachedAndHydrate()` publishes a state for
   every cached scope, including one that may no longer be wanted (a dropped course).
   It only adds state; it never deletes cache data and never changes a cached value.

---

## 7. Verdict

**PHASE 1 APPROVED — READY FOR REVIEW**

All Phase 1 gate items are green: 40 new tests (806/806 in the full suite), a clean
`flutter analyze`, a clean format check on every touched file, a reviewed diff with no
scope creep, and verified cache-first behavior.

**Phase 2 has not been started.** Awaiting explicit authorization.

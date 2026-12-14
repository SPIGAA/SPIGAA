# Step 9 — Phase 1 (audit + commit) and Phase 2 (cache-status banner) report

**Repository**: `/home/luizfern12/Dev-Projects/Sligaa/sigaa_flutter`
**Branch**: `cache`
**Base**: `ec5f627c0d6c06a179eb866e189d7269aad4320a` (== `origin/cache` at task start)
**Phase 1 commit**: `d6317d06dc3efcdfee491fb79644b3d3ab2e312d` (not pushed)
**Phase 2 state**: working tree only — **no Phase 2 commit, no push**

---

## Part A — Phase 1: independent audit and isolated commit

### A.1 Method and starting state

The Git state was verified before anything else (not assumed):

| Item | Value at task start |
|---|---|
| Branch | `cache` |
| HEAD | `ec5f627c0d6c06a179eb866e189d7269aad4320a` |
| `origin/cache` | `ec5f627c…` (0 ahead / 0 behind) |
| Modified tracked | `lib/data/sync/sync_coordinator.dart`, `lib/features/classic/classic_content_controller.dart`, `lib/state/app_state.dart` |
| Untracked | `docs/step9_outline.md`, `docs/step9_refinement_report.md`, `docs/step9_phase1_report.md`, `step8-audit-report.md`, `step8-remediation-report.md`, `test/sync/sync_state_axes_test.dart`, `test/app_state_grades_activity_test.dart` |

Three **independent, read-only** audits were launched in parallel on the model
`nvidia/nvidia/nemotron-3-ultra-550b-a55b`. The main agent kept every decision, edit, test run and
commit; the subagents changed no implementation file (confirmed by re-running `git status` and
`git diff --stat` after each returned).

| Audit | Session | Area | Report artifact |
|---|---|---|---|
| A | `ses_d8ee9b477ffeSoBDL1CBMiXeuD` | Concurrency & lifecycle | `step9_audit_report.md` (421 lines) |
| B | `ses_d8ee9b476ffe6UfqrkZua065o4` | Aggregation & hydration | `AUDIT_REPORT_STEP9_PHASE1.md` (202 lines) |
| C | `ses_d8ee9b475ffezAJT037EEmsRI3` | Architecture & scope | `step9_phase1_audit_report.md` (179 lines) |

All three returned **no critical and no major defect**. Every finding is listed below with its
disposition, so the trail is complete rather than only the accepted items.

### A.2 Findings and disposition

| # | Source | Severity | Finding | Disposition |
|---|---|---|---|---|
| A-6.1 | A | Minor | `_schedulerBinding` used a broad `catch (_)`, which would mask an unexpected error as "no binding". | **Fixed.** `lib/data/sync/sync_coordinator.dart` now catches exactly `FlutterError` (debug) and `TypeError` (release cast) and lets anything else propagate. |
| A-3.2 | A | Minor (test gap) | No test covered the attendance composite-activity lifecycle (batch, retry, invalidation, supersession). | **Fixed.** New `test/sync/attendance_activity_test.dart` (5 tests). |
| B-2 | B | Minor defect | `_finalizeRun` inherits `current.freshness` when the pre-run record is missing, so a scope can keep claiming a usable value after the cache vanished. | **Documented, not changed** — see A.6 and B.8. |
| B-2 (path 2) | B | Minor | `readCached` / `readAllCachedAndHydrate` do not clear state on a cache miss. | **Documented, not changed** — same class, same reasoning. |
| A-2.1 | A | Minor | `_finishGradesOp` can be called twice (body `finally` + outer `catch`). It is idempotent — safe, no functional bug. | **No change** — optional cleanup, explicitly out of scope. |
| C-2 | C | Minor (optional) | Extract the deferred-notification logic into a shared mixin to remove the duplication with `ClassicContentController`. | **Rejected** — an unrelated refactor; the duplication is ~8 lines and deliberately mirrors an existing repo convention. |
| A-1.1, A-1.2, A-2.2, A-3.1, A-4.1, A-5.1, A-5.2, A-6.2, A-6.3 | A | Informational | Unbounded token counter; no cleanup for abandoned tokens; token acquired before `try`; per-retry activity shows continuous `syncing` (by design); cancellation ordering is safe because the token set is replaced wholesale; `reset()` ordering differs between logout and account switch (both safe); `reset()` does not cancel in-flight futures (intentional); no `_disposed` flag on the coordinator (not needed); the other two classes read `SchedulerBinding.instance` directly (no cost). | **No change** — none affects correctness. |
| — | B, C | — | Missing coverage for Phase 2/3 artifacts (`cache_status_banner_test.dart`, `airplane_mode_test.dart`, extensions to the existing surface tests). | **Deferred to Phase 2/3** — out of the Phase 1 commit by construction. |

### A.3 The attendance composite activity — explicit determination: **KEEP**

The question put to the audit was whether the unscoped `attendance` activity bracket is justified or
is scope creep. It is **required and consumed**:

* `docs/step9_outline.md:512` (§9.1 row 3): *"Use the hydrating variant in the attendance path
  (`:263`). Add an explicit activity bracket on the unscoped `attendance` key for the batch load and
  each retry."*
* `docs/step9_outline.md:207` (R-4): *"Add an explicit activity bracket around the grades/attendance
  batch loads on the unscoped `grades`/`attendance` keys."*
* **A real consumer exists.** `lib/features/attendance/attendance_screen.dart:185-187` reads
  `widget.state.syncStateFor(ResourceCatalog.attendance.id)` — the *unscoped* key — for its
  `SyncStatusIndicator`; `lib/features/grades/grades_screen.dart:127-128` does the same for grades.
  The unscoped composite activity is precisely what those per-screen spinners read, so the bracket
  is what makes the per-screen indicator truthful during a batch load or a retry.
* The bracket is released on every terminal path (`finally`), and `invalidateAll()` calls
  `cancelCompositeActivity` so the activity never outlives the operations it describes.

Nothing was removed. The scoped attendance **hydration** is likewise preserved (it is the outline's
item 3 as well).

### A.4 The deferred notification — property-by-property audit

The coordinator's `notifyListeners()` override defers a notification raised during
`SchedulerPhase.persistentCallbacks` to a post-frame callback, mirroring the convention already used
by `ClassicContentController`. Each required property is now pinned by a regression test in
`test/sync/sync_coordinator_notification_test.dart`:

| Required property | Test | Result |
|---|---|---|
| State changes are synchronous (the state is published before the notification) | *"the state change itself is synchronous"* | Pass — the state is readable without pumping |
| No notification is lost | *"a notification raised during the build is delivered, not lost"* / *"several notifications in one frame are delivered once, with the final state"* | Pass — one delivery, carrying the final state |
| No notification is duplicated | same test | Pass — exactly one delivery per frame |
| No stale UI after a reset | *"a reset in the same frame is what the listener observes"* | Pass — the listener observes the cleared aggregate |
| Safe no-binding fallback | *"a listener is notified synchronously without a Flutter binding"* (in the pure-Dart `test/sync/sync_state_axes_test.dart`, which runs without the Flutter binding) | Pass — delivered immediately |
| Repo convention respected; no "setState during build" | *"a listener that rebuilds is safe when the notification comes from a build"* | Pass |

This deferred notification is not theoretical: it was introduced during Phase 1 to fix a real
regression surfaced by `test/responsive_lifecycle_test.dart` ("F: retrying one class leaves the
other row untouched" failed with *setState() or markNeedsBuild() called during build*). The test
itself was not modified.

### A.5 Phase 1 gate (run before the commit)

| Gate | Result |
|---|---|
| Targeted suites | `test/sync/` 146/146; `test/cache/` + `test/app_state_grades_activity_test.dart` green |
| Full suite | **818/818** — baseline 806 + 12 audit-driven tests (5 attendance activity, 6 notification, 1 no-binding fallback). No test was weakened or removed. |
| `flutter analyze` | `No issues found!` |
| `dart format` (all 7 touched/new files) | 0 changed |
| `git diff --check` | clean |

### A.6 The one inherited edge case (B-2), documented rather than changed

`_finalizeRun`'s failure path (`lib/data/sync/sync_coordinator.dart:788-791`) is **byte-identical**
between the parent `ec5f627` and the Phase 1 commit — the Phase 1 diff does not touch it
(`git diff ec5f627 HEAD -- lib/data/sync/sync_coordinator.dart` contains zero occurrences of the
hunk). It is therefore a pre-existing Step 8 behaviour, not a Phase 1 defect, and changing it
inside this task would alter already-approved failure semantics.

It was measured rather than waved away: applying the suggested one-line patch
(`: current.freshness` → `: Freshness.unknown`) leaves **309/309** sync/cache tests green, so it is
low-risk and actionable. It is deferred to an explicitly authorized change because (i) it is
outside the Phase 1 diff, (ii) it needs cache loss *without* `reset()` to matter, and (iii) it
changes sync-failure semantics rather than the aggregate. Its effect on Phase 2 is recorded in B.8.

### A.7 The Phase 1 commit

Created with explicit path staging (never `git add .` / `-A`); `git diff --cached` (name-status,
stat, numstat and a scan for debug leftovers), `git status` and `git diff --check` were inspected
before the commit, and the contents and parent were verified afterwards.

```
d6317d06dc3efcdfee491fb79644b3d3ab2e312d
parent: ec5f627c0d6c06a179eb866e189d7269aad4320a
message: Step 9 Phase 1: resource state aggregation
```

| File | Change |
|---|---|
| `lib/data/sync/sync_coordinator.dart` | +274 — `SyncResourceState`, `resourceState()`, `readAllCachedAndHydrate()`, composite-activity tokens, build-safe `notifyListeners()` |
| `lib/features/classic/classic_content_controller.dart` | +183 / −72 — hydrating attendance path, attendance activity bracket |
| `lib/state/app_state.dart` | +22 / −4 — hydrating grades path, grades activity bracket |
| `test/sync/sync_state_axes_test.dart` | +689 (new) |
| `test/app_state_grades_activity_test.dart` | +363 (new) |
| `test/sync/attendance_activity_test.dart` | +233 (new) |
| `test/sync/sync_coordinator_notification_test.dart` | +246 (new) |

Totals: 7 files, 1938 insertions, 72 deletions.

**Excluded from the commit** (all still untracked, untouched): `docs/step9_outline.md`,
`docs/step9_refinement_report.md`, `docs/step9_phase1_report.md`, `step8-audit-report.md`,
`step8-remediation-report.md`, and the three subagent audit reports. No Phase 2 file is in the
commit.

**Not pushed.** `origin/cache` is still `ec5f627`; the branch is 1 ahead / 0 behind.

---

## Part B — Phase 2: the global cache-status banner

### B.1 What was built

| File | Change |
|---|---|
| `lib/widgets/cache_status_banner.dart` | **new**, 178 lines — `CacheStatusCondition` + `CacheStatusBanner` |
| `lib/l10n/app_en.arb` | +3 keys |
| `lib/l10n/app_pt.arb` | +3 keys |
| `lib/l10n/generated/app_localizations.dart`, `_en.dart`, `_pt.dart` | regenerated by `flutter gen-l10n` (+37 lines, no other churn) |
| `test/cache/cache_status_banner_test.dart` | **new**, 622 lines, 18 tests |

Public API (deliberately small):

```dart
enum CacheStatusCondition { offline, unverified, incomplete }   // declaration order = precedence
class CacheStatusBanner extends StatefulWidget {
  const CacheStatusBanner({super.key, required this.coordinator});
  final SyncCoordinator coordinator;
  static CacheStatusCondition? conditionFor(SyncCoordinator coordinator);
}
```

**Data flow — one owner, no second state owner.** The widget holds no state. It listens to the
`SyncCoordinator` and derives everything from the coordinator's aggregate
(`resourceState(spec.id)` for each of the nine Tier-1 resources in `ResourceCatalog.tier1`). It
never writes coordinator state, never reads the cache directly, and never consults the device: the
per-scope states stay exactly where they are (preserved for Phase 3).

### B.2 Decision rules (deterministic)

1. **No bound account** (`coordinator.accountKey == null`) → hidden. After a logout or account
   switch `reset()` clears the states, so nothing survives either way.
2. **A resource whose aggregate activity is `syncing` is skipped** — a refresh in progress belongs
   to the per-screen indicator (outline §7.2), not to the global banner. When the refresh settles,
   the condition reappears if it is still true.
3. **The conditions are tested in a fixed order** — `offline` → `unverified` → repeated
   `incomplete` (the order of outline §7.1). Within one condition the first resource in catalog
   order wins; because the text is identical for every resource, that choice only makes the result
   deterministic.
4. **At most one condition line is rendered.** When no condition holds, the widget renders
   `SizedBox.shrink()`.

Rendering: a compact tinted container with one icon and one text line, wrapped in
`Semantics(liveRegion: true)`. No dismissal, no retry action, no timer, no polling, no counts, no
resource names, no scope identifiers.

### B.3 Requirement traceability

| Phase 2 requirement | How it is met | Where it is proven |
|---|---|---|
| Driven only by `SyncCoordinator` via derived `SyncResourceState` | `conditionFor` reads `coordinator.resourceState(id)` only | `test/cache/cache_status_banner_test.dart` → *"reports the condition of the coordinator aggregate"* |
| No new state owner | the widget stores nothing; it registers/unregisters one listener | *"removes its coordinator listener when disposed"* |
| Renders only offline / unverified / repeated-incomplete | the three aggregate flags are the only inputs | the six condition tests |
| Hides without a usable cache | the flags are already gated by `hasUsableValue`; the banner adds no condition of its own | *"hides the offline line when the offline scope has no usable value"*, *"hides the incomplete line when the scope has no usable value"*, *"hides the unverified line when the scope has no usable value"* |
| No "synced"/success banner | there is no success condition at all; a fresh, validated scope renders nothing | *"never renders a synced or success state"*, *"hides the banner when everything is fresh"* |
| No dismissal | the widget exposes no dismiss affordance and no state to remember one | by construction; verified by the diff |
| No raw scope identifiers | the only rendered strings are the three ARB values | *"never renders a raw scope identifier"* |
| Keeps the 14-day max trusted age | the banner does no age arithmetic — the `unverified` flag comes from the hydration path, which applies `spec.maxTrustedAge` (14 days for grades/attendance/portal_news/activities). No resource spec was changed. | *"shows the unverified line when a scope is past the trust window"* (a 15-day-old grade) |
| Reacts to state changes and to an account reset | coordinator listener → `setState`; `reset()` clears the states | *"hides the banner again after a successful refresh"*, *"hides the banner after an account reset"*, *"hides the banner while a refresh is in progress"* |
| No polling/timers | the widget only listens; there is no `Timer`, no `Future.delayed`, no periodic callback | by construction (the diff contains none) |
| Deterministic single-condition precedence | fixed condition order, fixed resource order, exactly one line | *"reports the conditions with a fixed precedence"*, and every condition test asserts that the other two lines are absent |
| No multiple global banners | see B.6 — the app-level mount is deliberately deferred so no second global surface is introduced | B.6 |
| No device-wide connectivity implication | the banner uses no connectivity API (the project has no connectivity dependency); the condition is a per-scope fact read from the coordinator, and the wording reports the cached data's status rather than claiming the device has no network | by construction; the approved wording of outline §7.6 is used verbatim |
| Preserves per-scope state for Phase 3 | the banner is a pure projection; no coordinator write path is touched | by construction (the diff touches no coordinator/state file) |

### B.4 Localization

Three new keys, with the texts of outline §7.6 verbatim, in **both** ARB files:

| Key | EN | PT |
|---|---|---|
| `syncBannerOffline` | "Offline — showing cached data" | "Offline — mostrando dados em cache" |
| `syncBannerUnverified` | "This data is older than the trust window" | "Estes dados são mais antigos que a janela de confiança" |
| `syncBannerIncomplete` | "Some data could not be verified" | "Não foi possível verificar alguns dados" |

* Generated through the repo workflow (`l10n.yaml` → `flutter gen-l10n`); the generated files were
  **not** hand-edited.
* The generated diff contains only the three new accessors — no churn elsewhere.
* Re-running `flutter gen-l10n` is **idempotent** (md5 comparison before/after: no drift).
* ARB parity: **268 keys in EN, 268 in PT, zero missing on either side**.
* `syncBannerOffline` carries the same wording as the existing `syncStaleOffline`. The outline
  prescribes a distinct key, which lets Phase 3 reword the (soon to be reconciled) notice
  independently.

### B.5 Tests — `test/cache/cache_status_banner_test.dart` (18 tests)

The twelve required scenarios, each asserted on rendered behaviour:

| # | Scenario | Test |
|---|---|---|
| 1 | offline **with** usable cache | *shows the offline line when an offline scope still has a usable value* |
| 2 | offline **without** usable cache | *hides the offline line when the offline scope has no usable value* |
| 3 | unverified **with** usable cache | *shows the unverified line when a scope is past the trust window* |
| 4 | unverified **without** usable cache | *hides the unverified line when the scope has no usable value* |
| 5 | repeated incomplete **with** usable cache | *shows the incomplete line after three incomplete results* |
| 6 | repeated incomplete **without** usable cache | *hides the incomplete line when the scope has no usable value* |
| 7 | recovery after success | *hides the banner again after a successful refresh* |
| 8 | mixed scopes | *reports the affected scope only in a mixed set of scopes* |
| 9 | no raw scope ids | *never renders a raw scope identifier* |
| 10 | no "synced" text | *never renders a synced or success state* |
| 11 | account reset hides status | *hides the banner after an account reset* |
| 12 | EN + PT | *renders every condition in English and Portuguese* |

Six further tests cover the remaining outline §10.2 rows and the precedence rules: *hides the
banner when everything is fresh*, *hides the banner when the data is merely stale*, *hides the
banner while a refresh is in progress*, *removes its coordinator listener when disposed*, *reports
the conditions with a fixed precedence*, *reports the condition of the coordinator aggregate*.

The tests reuse the existing fixtures and helpers (`FakeCacheStore` with its `seed`/`corrupt`
helpers, `pumpLocalized`, the real `record`/`sync`/`recordIncomplete`/`readAllCachedAndHydrate`
coordinator paths) rather than faking the aggregate.

**Mutation check** (to prove the assertions are not vacuous) — each mutation was caught by exactly
the relevant test and the file was restored afterwards:

| Mutation | Result |
|---|---|
| Remove the refresh-in-progress suppression | 1 failure (*hides the banner while a refresh is in progress*) |
| Remove the unbound-account guard | 1 failure (*hides the banner after an account reset*) |
| Invert the condition precedence | 1 failure (*reports the conditions with a fixed precedence*) |

### B.6 The app-level mount — deliberately deferred, with the reason

`CacheStatusBanner` is **not** mounted in `lib/app/app.dart` in Phase 2, and the barrel
`lib/widgets/sync.dart` is not touched either. That is the only way to satisfy both stated
constraints at once, and the evidence is concrete:

* `lib/data/sync/sync_coordinator.dart:858-871` (`_finalizeRun`): when the outcome is
  `offline`/`sessionExpired`/`formatError`/`persistenceError` **and** the scope holds a usable
  value, a `SyncNoticeKind.staleOffline` notice is emitted — exactly the banner's offline condition.
* `lib/widgets/sync/sync_notice_banner.dart:231-241` (`_shouldShow`) returns `true` for
  `staleOffline` and `failed`, and `_showBanner` (`:243-268`) raises a
  `ScaffoldMessenger.showMaterialBanner` — a global banner.
* `lib/app/app.dart:119` mounts `SyncNoticeListener` around the whole app.

⇒ Mounting the new banner beside it while `SyncNoticeListener` is untouched would put **two global
banners with the same "Offline — showing cached data" wording on screen at the same moment** — a
direct violation of "no multiple global banners" and of plan §9 ("One compact banner"), and a
user-visible regression against today's single notice.

The outline's own ordering agrees: §9.4 step 3 is "banner widget + localization (rows 4, 6-8)" and
step 4 is "reconciliation of the two existing global surfaces (rows 5, 9)"; §9.1 row 4 adds that the
banner is "mounted last so a partially wired banner never ships". The mount belongs to that
reconciliation, which is Phase 3 and explicitly out of scope here. The Phase 2 gate independently
requires `GlobalSyncIndicator` and `SyncNoticeListener` to stay untouched.

**Phase 3 entry point** (not started, not started partially): mount the banner at app level, stop
`SyncNoticeListener` from rendering `failed`/`staleOffline` (keep `changed`), strip the banner
conditions from `GlobalSyncIndicator` while keeping it as the details affordance, export the banner
from the barrel, and extend `global_sync_indicator_test.dart` / `sync_notice_banner_test.dart`
(outline §10.3) plus the `airplane_mode_test.dart` integration gate (§10.4).

### B.7 Phase 2 gate

| Gate | Result |
|---|---|
| Banner tests | **18/18** |
| Relevant sync/cache/widget/l10n suites (`test/cache/`, `test/sync/`, `test/widgets/sync/`, `test/l10n_test.dart`) | **338/338** |
| Full suite | **836/836** — 818 after Phase 1 + 18 new. No test weakened or removed. |
| `flutter analyze` | `No issues found!` |
| `dart format` (both new files) | 0 changed |
| l10n generation | `flutter gen-l10n` idempotent; ARB parity 268/268; generated output not hand-edited |
| `git diff --check` | clean |
| Full diff inspected | only the 5 l10n files are modified; 2 files added |
| `GlobalSyncIndicator` / `SyncNoticeListener` | **untouched** (verified by path-level diff) |
| `docs/offline-cache-plan.md` | **untouched** |
| Step 10-13 work | none (no prefetch/budget, no ChangeDetector, no diagnostics, no Tier 2) |
| Phase 2 commit / push | **none** — the Phase 2 work is left in the working tree |

### B.8 Known residual (inherited, not introduced here)

1. **The `_finalizeRun` freshness inheritance (A.6).** In the abnormal case where a cache file
   disappears without a `reset()`, `hasUsableValue` can stay `true` while nothing is cached, so the
   banner could show "Offline — showing cached data" although there is no cached data to show. The
   fix is the one line measured in A.6 (green on 309 tests) and is recommended for an explicitly
   authorized change; it is not applied here because it alters approved Step 8 failure semantics and
   sits outside the Phase 2 scope. It cannot be worked around inside the banner: the banner is not
   allowed to read the cache (that would be a new cache-availability subsystem).
2. **`sessionExpired` and outline §7.2.** §7.2 hides the banner when the last outcome is
   `sessionExpired`. The aggregate deliberately carries no outcome (decision P1), so the banner
   cannot test it. In practice a session-expired scope is not an offline scope and therefore
   activates none of the three conditions — the rule holds in the common case. The residual is a
   session-expired scope whose cache is *also* past the trust window: it still shows the unverified
   line, which is a true statement, while the relink prompt remains the primary surface. Closing
   that residual would mean re-introducing an outcome axis into the aggregate, which P1 explicitly
   rejected.

Neither residual is introduced by Phase 2, and neither contradicts the model contract Phase 2
consumes (`freshness != unknown` ⇔ "a usable value exists").

---

## Verdict

PHASE 2 APPROVED — READY FOR REVIEW

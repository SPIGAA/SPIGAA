# Step 9 — Phase 3 report: the global sync surfaces reconciled

**Branch:** `cache` · **Status:** Phase 3 complete, **uncommitted** in the working tree.
**Scope:** outline §7 (banner), §9.1 rows 4–10, §10.2–§10.4 (tests). No Step 10 work.

---

## 1. Git snapshot

### Initial state (before Phase 3)

```
branch:   cache
HEAD:     d6317d06dc3efcdfee491fb79644b3d3ab2e312d  "Step 9 Phase 1: resource state aggregation"
parent:   ec5f627c0d6c06a179eb866e189d7269aad4320a
upstream: origin/cache = ec5f627   →  1 ahead / 0 behind  (nothing pushed)
```

Working tree at the start of Phase 3 (all preserved, none discarded):

* modified — `lib/l10n/app_en.arb`, `lib/l10n/app_pt.arb`,
  `lib/l10n/generated/app_localizations.dart`, `…_en.dart`, `…_pt.dart`
  (Phase 2's three `syncBanner*` keys, +43 lines);
* untracked — `lib/widgets/cache_status_banner.dart`,
  `test/cache/cache_status_banner_test.dart` (Phase 2), and the report/audit
  documents `docs/step9_outline.md`, `docs/step9_refinement_report.md`,
  `docs/step9_phase1_report.md`, `docs/step9_phase2_report.md`,
  `step8-audit-report.md`, `step8-remediation-report.md`, `step9_audit_report.md`,
  `step9_phase1_audit_report.md`, `AUDIT_REPORT_STEP9_PHASE1.md`.

### Final state

```
HEAD:     d6317d0  (unchanged — Phase 3 is NOT committed)
upstream: origin/cache = ec5f627  (unchanged — nothing pushed)
```

`git status --porcelain`:

```
 M lib/app/app.dart
 M lib/data/sync/sync_coordinator.dart
 M lib/l10n/app_en.arb
 M lib/l10n/app_pt.arb
 M lib/l10n/generated/app_localizations.dart
 M lib/l10n/generated/app_localizations_en.dart
 M lib/l10n/generated/app_localizations_pt.dart
 M lib/widgets/sync.dart
 M lib/widgets/sync/global_sync_indicator.dart
 M lib/widgets/sync/sync_notice_banner.dart
 M test/sync/sync_state_axes_test.dart
 M test/widgets/sync/global_sync_indicator_test.dart
 M test/widgets/sync/sync_notice_banner_test.dart
?? AUDIT_REPORT_STEP9_PHASE1.md          (pre-existing, untouched)
?? docs/step9_outline.md                 (pre-existing, untouched)
?? docs/step9_phase1_report.md           (pre-existing, untouched)
?? docs/step9_phase2_report.md           (pre-existing, untouched)
?? docs/step9_refinement_report.md       (pre-existing, untouched)
?? lib/widgets/cache_status_banner.dart  (Phase 2, untouched by Phase 3)
?? step8-audit-report.md                 (pre-existing, untouched)
?? step8-remediation-report.md           (pre-existing, untouched)
?? step9_audit_report.md                 (pre-existing, untouched)
?? step9_phase1_audit_report.md          (pre-existing, untouched)
?? test/cache/airplane_mode_test.dart    (new in Phase 3)
?? test/cache/cache_status_banner_test.dart (Phase 2, extended in Phase 3)
```

No history was rewritten, no stash/reset/checkout/amend/squash/rebase, no push,
no commit. The only file removed was my own scratch file `test/dbg_tmp_test.dart`
(created and deleted during this session's debugging).

---

## 2. Audits (three independent read-only subagents) and their dispositions

All three audits were read-only (no edits, no commits, no working-tree changes).

### Audit A — global status surfaces

| Finding | Severity | Disposition |
|---|---|---|
| `SyncNoticeListener` renders `failed`/`staleOffline` as global banners **and** the new `CacheStatusBanner` renders the same offline condition → two global banners for one condition | CRITICAL | **Fixed** — `_shouldShow` now returns `true` only for `changed` (outline §7.8 / G5) |
| `GlobalSyncIndicator` chrome is banner-like (count, spinner, condition icons) → a second global status owner | MAJOR | **Fixed** — replaced by one neutral `Icons.info_outline` + tooltip; no count, no spinner, no condition-specific icon |
| `GlobalSyncIndicator._statusInfo` labelled an unverified scope with `syncStaleOffline` (wrong string) | MAJOR | **Fixed** — dedicated `syncUnverified` key |
| 14 hardcoded English strings in the details sheet (G6) | MAJOR | **Fixed** — resource names reuse existing keys; six new status keys added in EN+PT. The outline's reference to `sync_status_indicator.dart:371` is inaccurate: that file only contains the relative-time strings (`'just now'`, `'m ago'`, …), which are out of G6 scope and were left untouched |
| `SyncNoticeListener._seenNoticeIds` is never cleared on account switch | MAJOR | **Deferred** — notice ids embed a timestamp, so cross-account collisions are practically impossible; the unbounded growth is a minor leak. Not in Phase 3 scope, no behavioural change made |
| "G3 (grades/attendance activity tracking) is not implemented" | — | **Incorrect finding** — `beginCompositeActivity`/`endCompositeActivity` are already called in `app_state.dart:1441/1461` and `classic_content_controller.dart:333/460` |
| `hasOfflineScopeWithCache` only matches `lastOutcome == offline`, while `staleOffline` notices also cover session-expired/format/persistence errors | — | **Not changed** — outline §7.1 defines the banner's offline condition on `hasOfflineScopeWithCache`; P1 keeps `lastOutcome` out of the aggregate (see §7 residuals) |

### Audit B — state, lifecycle and an independent B-2 assessment

| Finding | Severity | Disposition |
|---|---|---|
| Account reset/switch correctly clears the coordinator (`app_state.dart:1987–2028`, `:1891–1905`) | — | Verified, no change |
| Refresh start → `syncing` hides the banner; success clears it; failure keeps it; activity always returns to `idle` | — | Verified, no change |
| `sessionExpired` yields no banner condition; the relink prompt stays primary (P1 respected) | — | Verified, no change; residual documented in §7 |
| **B-2**: `_finalizeRun` may inherit `current.freshness` when the pre-run record is missing ⇒ `hasUsableValue` can stay `true` with **no cache file** ⇒ the banner would claim "showing cached data" for data that is not there | MAJOR | **Fixed in Phase 3** with an explicit, documented justification (§6) — independently assessed as MAJOR by Audit B, which recommended fixing it in this phase |

### Audit C — tests and architecture

| Finding | Severity | Disposition |
|---|---|---|
| `global_sync_indicator_test.dart` assertions break under the new chrome | MAJOR | **Fixed** — the file was rewritten (21 tests) |
| `sync_notice_banner_test.dart` had no `changed`/`failed`/`staleOffline` coverage | MAJOR | **Fixed** — extended to 9 tests |
| No app-level mounting test existed | MAJOR | **Fixed** — 2 app-level tests in `test/cache/cache_status_banner_test.dart` |
| No airplane-mode acceptance test existed | MAJOR | **Fixed** — new `test/cache/airplane_mode_test.dart` (4 tests) |
| The outline's `sync_status_indicator.dart:371` reference for the `'Queued'` literal is inaccurate | — | Corrected in the report (the literal was in `global_sync_indicator.dart`) |

### Conflicting findings, reconciled explicitly

* **Audit A vs. Audit B on B-2.** Audit B (independent lifecycle assessment)
  classified B-2 as MAJOR and recommended fixing it in Phase 3; Audit A only
  noted that `hasOfflineScopeWithCache` is narrower than the notice kinds.
  Resolution: B-2 is a *correctness* defect in the coordinator's failure
  semantics (a scope claiming a value the cache cannot back), while A's item
  is a *specification* question about the condition set. B-2 is fixed with a
  one-line, documented change (§6); A's item is left unchanged because outline
  §7.1 defines the condition precisely.
* **Audit A's "G3 not implemented" vs. the code.** Verified against the current
  tree: the composite-activity bracket already exists. No change.
* **Audit A's "G6 in `sync_status_indicator.dart`" vs. Audit C's finding.**
  Audit C pinpointed the actual literals. The only hardcoded `'Queued'` strings
  were in `global_sync_indicator.dart` and are now localized.

---

## 3. Files changed, with rationale

| File | Change | Why |
|---|---|---|
| `lib/app/app.dart` | `MaterialApp.builder` → `_UpdateDialogListener` → `SyncNoticeListener` → `Column[ CacheStatusBanner(coordinator: _state.syncCoordinator), Expanded(child: child!) ]` | The one global status surface, mounted above the navigator so it spans every screen (outline §9.1 row 8) |
| `lib/widgets/sync.dart` | `export 'cache_status_banner.dart';` (sibling path) | The widget barrel must export the banner (outline §9.1 row 10) |
| `lib/widgets/sync/global_sync_indicator.dart` | Rewritten: neutral info affordance (no count/spinner/condition icon), localized details sheet, old visibility predicate kept | The details affordance stays reachable without becoming a second global status owner (outline §7.8 / G4 / R-3) |
| `lib/widgets/sync/sync_notice_banner.dart` | `_shouldShow` → `notice.kind == SyncNoticeKind.changed`; doc comments updated | `changed` is the "updated" event; `failed`/`staleOffline` are *conditions* owned by the banner (outline §7.8 / G5). The standalone `SyncNoticeBanner` widget's own rendering rules were left intact |
| `lib/data/sync/sync_coordinator.dart` | One line in `_finalizeRun`: failure-path fallback `current.freshness` → `Freshness.unknown` (+ explanatory comment) | B-2 fix — a scope must not claim a cached value the cache cannot back (§6) |
| `lib/l10n/app_en.arb`, `lib/l10n/app_pt.arb` | +7 keys each: `syncQueued`, `syncNoData`, `syncUpToDate`, `syncFresh`, `syncUnknown`, `syncUnverified`, `syncResourceEnrollments` | Removes the hardcoded English from the details sheet (G6); EN+PT parity |
| `lib/l10n/generated/*` | Regenerated by `flutter gen-l10n` | Committed generated output |
| `test/widgets/sync/global_sync_indicator_test.dart` | Rewritten (19 → 21 tests) | Pins the neutral chrome, the localized sheet and the retry routing (outline §10.2) |
| `test/widgets/sync/sync_notice_banner_test.dart` | Extended (4 → 9 tests) | `changed` still banners; `failed`/`staleOffline` do not; the notice feed is unchanged (outline §10.2) |
| `test/cache/cache_status_banner_test.dart` | +3 tests (18 → 21): B-2 regression + 2 app-level mount tests | App-level evidence: exactly one global banner, no competing `MaterialBanner`, the banner is really laid out |
| `test/sync/sync_state_axes_test.dart` | +2 tests (34 → 36) | B-2 regression at the coordinator level (state semantics) and the retained-record counterpart |
| `test/cache/airplane_mode_test.dart` | **New**, 4 tests | The §10.4 / plan §12 acceptance gate (A, B, C + the whole flight) |

Not touched (out of scope): `lib/data/sync/sync_state.dart` (the P1 aggregate),
`lib/features/classic/classic_content_controller.dart`, `lib/state/app_state.dart`
beyond reading it, `lib/widgets/sync/sync_status_indicator.dart` (per-screen
indicator), the classic/attendance/grades surfaces, the diagnostics tool, and
every pre-existing untracked document.

---

## 4. Global banner behaviour — before and after

| | Before Phase 3 | After Phase 3 |
|---|---|---|
| Global status owner | Two: `SyncNoticeListener` (MaterialBanner for `changed`/`failed`/`staleOffline`) **and** `GlobalSyncIndicator` (banner-like chrome with count/spinner/icons). `CacheStatusBanner` existed but was not mounted. | One: the app-level `CacheStatusBanner`. It reports exactly one condition line: **offline → unverified → repeated-incomplete**, and only while the condition is true. |
| Duplicate banners | A `staleOffline` notice and the banner's offline condition describe the same fact → two global banners on screen. | Impossible: the listener renders `changed` only; the banner owns the conditions. The app-level test asserts `find.byType(MaterialBanner)` → `findsNothing` while the offline banner is up. |
| GlobalSyncIndicator | Count badge / spinner / condition icon (a second status owner). | One neutral `Icons.info_outline` with the tooltip "Status de sincronização" / "Synchronization status". Same visibility predicate as before (hidden when nothing is wrong, per R-3). Tapping opens the details sheet (per-resource tiles + retry routing). |
| `changed` notifications | MaterialBanner. | **Unchanged** — still a MaterialBanner ("Atualizado" / "Updated"). |
| Per-screen indicators | `SyncStatusIndicator` per screen. | **Unchanged** — still own refresh-in-progress and per-resource staleness. |
| Details affordance | Sheet with hardcoded English labels and a wrong string for unverified. | Same sheet, fully localized (EN+PT), correct status strings, same retry routing. |
| Device-wide connectivity claim | None. | None — the banner reports a *per-resource cache fact*, never "the device is offline". |
| Timers / polling / dismissal | None. | None — the banner has no dismissal, no retry, no timer, no periodic refresh, no background scheduling. |

### Evidence that `changed` still works and the details affordance still works

* `test/widgets/sync/sync_notice_banner_test.dart`:
  `a changed notice still shows a global banner` (MaterialBanner + "Atualizado"),
  `a changed notice still shows after a failed one` (a failed notice no longer
  silences the "updated" affordance),
  `a failed notice no longer shows a global banner` and
  `a staleOffline notice no longer shows a global banner` (both also assert the
  notice is still in `appState.syncNotices` — the feed is unchanged).
* `test/widgets/sync/global_sync_indicator_test.dart` (21 tests): the affordance
  is a single `Icons.info_outline` with the localized tooltip; the sheet opens
  and lists the localized resource names; the retry button routes to the
  refresh path; a resource without a usable cache exposes no retry control.
* `test/cache/cache_status_banner_test.dart` (app-level): with a bound account
  and a failing network, `find.byType(CacheStatusBanner)` → `findsOneWidget`,
  the offline line appears exactly once, the banner has a non-zero laid-out
  size at the top of the shell, and `find.byType(MaterialBanner)` →
  `findsNothing` — while `appState.syncNotices` still contains the
  `staleOffline` notice.

---

## 5. Airplane-mode acceptance (§10.4 / plan §12)

### Automated (executable here)

`test/cache/airplane_mode_test.dart` — 4 tests, all green. It drives the real
`AppState` with a gated `MockClient` (Meu IFSC) and a `FakeClassicSource`
(SIGAA) plus a seeded `FakeCacheStore`; no real network.

* **A. Cache-first hydration.** The network never answers (a `Completer` gate
  stays closed). The seeded profile/enrollments/schedule are published before
  any request completes; the scoped grades and attendance hydrate from the
  cache and appear; the banner is **absent** (`conditionFor` → `null`,
  `lastOutcome == none`). Only after the gate is released and the attempt
  fails does the offline condition appear.
* **B. Failed revalidation preserves the cache.** The seeded envelopes keep
  their digest, scope and `validatedAt` (snapshot comparison); `writeCount` did
  not increase; the store log contains no `write`/`delete` for the seeded keys;
  the scope keeps a usable value (`hasUsableValue == true`,
  `lastOutcome == offline`); the banner shows the offline line **exactly once**
  and no `MaterialBanner` competes with it.
* **C. Recovery without restart.** The network comes back in the *same*
  session (`network.online = true` + healthy classic fixtures): the new values
  appear ("Online Student", enrollment 2002, the fixture course section),
  `writeCount` increases, the scopes return to `fresh`/`success`, and the
  banner condition becomes `null` — no restart, no reload.
* **The whole flight** — cache-first → offline → back online in one session —
  as an end-to-end regression of the three guarantees together.

### Manual (device-level) procedure — NOT executed here

There is no Android/iOS device or emulator in this environment, and the repo
has no `macos/` target, so a real airplane-mode run (radio off) could not be
performed. The procedure to run on a device is:

1. Sign in and let the app sync once (all screens show live data).
2. Enable airplane mode (and confirm the device really has no connectivity).
3. Kill and relaunch the app.
4. **Expected:** the app opens with the cached data visible and usable; exactly
   one global banner at the top reads "Offline — showing cached data"; no
   second banner appears; no per-screen data is wiped.
5. Scroll through the home, classes, grades and attendance screens: the cached
   values are still there; per-screen indicators show the degraded state.
6. Disable airplane mode and pull to refresh (or use the per-resource retry in
   the details sheet).
7. **Expected:** the new values replace the cached ones; the global banner
   disappears without restarting the app; the per-resource states return to
   "up to date".

---

## 6. B-2 — the one coordinator change, and why

**The defect.** In `SyncCoordinator._finalizeRun`, the failure branch computed

```dart
final aged = preRunRecord != null ? _computeFreshness(preRunRecord, spec) : current.freshness;
```

`preRunRecord` is read only when the scope already has an in-memory state
(`sync_coordinator.dart:510–518`). If the scope was hydrated earlier but its
cache file has since disappeared (removed by the OS, or unreadable), the
pre-run read yields `null` and the failure inherited `current.freshness`
(e.g. `fresh`). The scope then reported `hasUsableValue == true` although the
cache holds nothing, and the global banner would claim "showing cached data"
for data that is not there.

**The change** (`lib/data/sync/sync_coordinator.dart`, one line + comment):

```dart
final aged = preRunRecord != null
    ? _computeFreshness(preRunRecord, spec)
    : Freshness.unknown;   // was: current.freshness
```

**Justification.**

1. It is required by this task's own contract: *“no cached data ⇒ no misleading
   offline banner”*. The old code contradicted its own comment ("never claim
   freshness that was not validated now").
2. It mirrors the existing `incomplete` branch, which already uses
   `preRunRecord != null ? Freshness.stale : Freshness.unknown`.
3. The blast radius is exactly the B-2 case: when `preRunState == null`,
   `current.freshness` is already `unknown`, so the old and new expressions are
   identical; when a record *is* present, the `aged` value is used and the
   line is not reached differently. The retained-record behaviour is unchanged
   (the scope keeps its usable value and the offline condition stays active) —
   pinned by the new test `a scope whose cached record is still there keeps its
   value`.
4. It changes no failure *classification*: the outcome (`offline`,
   `incomplete`, `formatError`, …), the notice emission and the retry paths
   are untouched. Only the *freshness* reported for a scope with no retained
   record changed — which is what "no cached data" means.

**Regression tests (non-vacuous, mutation-verified).** With the one-line fix
temporarily reverted, both new tests fail; with the fix they pass:

* `test/sync/sync_state_axes_test.dart` → *a scope whose cached record
  vanished goes back to unknown* (freshness `unknown`, `hasUsableValue false`,
  no global condition) and *a scope whose cached record is still there keeps
  its value*.
* `test/cache/cache_status_banner_test.dart` → *a failed scope whose cached
  record vanished stays silent* (the banner shows nothing).

---

## 7. Residuals (not silently ignored)

1. **B-2 — fixed in Phase 3** (§6). The underlying scenario (a cache file that
   disappears under a live scope) is now handled: the scope drops to
   `unknown`, the screen-level error state owns the case, and the global banner
   stays silent.
2. **Session expiration (P1 preserved).** The aggregate deliberately carries no
   `lastOutcome` (outline §6.1 / P1), so the banner cannot filter a
   session-expired scope by outcome. In the common case a session-expired
   scope has a cache that is still inside its trust window ⇒ no condition fires
   and the relink UI remains the primary, only message. The residual: a
   session-expired scope whose cache is *also* past the trust window still
   shows the generic “unverified” line. No contradictory messaging is
   introduced, and the relink prompt keeps priority. Revisiting this would
   require changing the aggregate model, which is out of Phase 3 scope.
3. **`SyncNoticeListener._seenNoticeIds` is never cleared on account switch.**
   Notice ids embed a timestamp, so a cross-account collision is practically
   impossible; the set grows unbounded over a very long session (a minor leak).
   Deferred: out of Phase 3 scope, no behavioural change made.
4. **The banner's offline condition is `lastOutcome == offline` only**
   (`hasOfflineScopeWithCache`), while `staleOffline` notices also cover
   session-expired / format / persistence errors. Outline §7.1 defines the
   condition on `hasOfflineScopeWithCache`, so this was left unchanged.
5. **A device-level airplane-mode run was not performed** — no device or
   emulator is available here (§5 gives the manual procedure).
6. **`sync_status_indicator.dart` still contains hardcoded relative-time
   strings** (`'just now'`, `'m ago'`, `'h ago'`, `'d ago'`). The outline's G6
   row points at that file, but those strings are not part of the global
   surfaces Phase 3 owns; they were left untouched to keep the phase scoped.

---

## 8. Gates

| Gate | Result |
|---|---|
| Affected widget tests (`global_sync_indicator_test.dart`, `sync_notice_banner_test.dart`, `cache_status_banner_test.dart`) | ✅ 21 + 9 + 21 = 51 passed |
| Airplane-mode test (`test/cache/airplane_mode_test.dart`) | ✅ 4 passed |
| B-2 regression tests | ✅ 2 passed (mutation-verified: both fail without the fix) |
| All sync/cache tests (`test/sync/`, `test/cache/`) | ✅ 206 passed |
| Localization tests (`test/l10n_test.dart`) | ✅ passed; ARB parity **275 / 275** keys in EN and PT (no key missing on either side) |
| **`flutter test` (full suite)** | ✅ **852 passed**, 0 failed — **+16 vs. the 836 Phase 2 baseline** |
| `flutter analyze` | ✅ *No issues found* |
| `dart format` (every changed/added Dart file) | ✅ formatted; the repo is not uniformly format-clean at HEAD, so only the files this phase touches were formatted |
| `flutter gen-l10n` | ✅ re-run; **idempotent** (a second run produced byte-identical output) |
| `git diff --check` | ✅ clean (no whitespace errors) |
| Final diff inspection | ✅ done file by file (`git diff` + the new untracked files) — no unrelated edits, no leftovers |

### Test-count accounting (836 → 852)

| File | Before | After | Δ |
|---|---|---|---|
| `test/widgets/sync/global_sync_indicator_test.dart` | 19 | 21 | +2 |
| `test/widgets/sync/sync_notice_banner_test.dart` | 4 | 9 | +5 |
| `test/sync/sync_state_axes_test.dart` | 34 | 36 | +2 |
| `test/cache/cache_status_banner_test.dart` | 18 | 21 | +3 |
| `test/cache/airplane_mode_test.dart` | 0 | 4 | +4 |
| **Total** | **836** | **852** | **+16** |

### What each new test detects

* `a changed notice still shows a global banner` — a regression that would
  silence the "updated" affordance.
* `a failed notice no longer shows a global banner` / `a staleOffline notice
  no longer shows a global banner` — a regression that would re-create the
  duplicate global banner (the CRITICAL audit finding).
* `a changed notice still shows after a failed one` — a regression where a
  failed notice would suppress the "updated" banner.
* `a failed notice under a resource filter is not shown either` — the same
  duplicate-banner regression through the filtered path.
* `the app shows exactly one global banner for an offline scope` — a regression
  that mounts the banner twice, or that lets the notice listener compete with
  it, or that mounts the banner un-laid-out.
* `the app mounts the banner but keeps it hidden without an account` — a
  regression that shows a banner with no account (and no cache).
* `a failed scope whose cached record vanished stays silent` — the B-2 defect
  (a misleading "showing cached data" banner with no cache file).
* `a scope whose cached record vanished goes back to unknown` — the B-2 state
  semantics at the coordinator level.
* `a scope whose cached record is still there keeps its value` — an
  over-correction of the B-2 fix (the retained-cache path must keep the usable
  value and the offline condition).
* `the sheet is localized in english too` / the rewritten indicator tests — the
  G6 hardcoded-string regression and the neutral-chrome regression.
* `missing retry callbacks do not expose unusable retry controls` — a
  regression that offers a retry for a scope with nothing to retry.
* The 4 airplane-mode tests — the three §10.4 guarantees (cache-first
  hydration, cache preservation under a failed revalidation, recovery without a
  restart) and the end-to-end flight.

---

## 9. Boundaries respected

* **No Step 10 work** (no prefetching, no budgets, no `ChangeDetector`, no new
  `SyncNotice` kinds, no diagnostics changes).
* **No new state-management layer** — the banner is a pure projection of
  `SyncCoordinator.resourceState()`.
* **No unrelated cleanup, no directory reorg, no broad refactoring.**
* **No Markdown/report file removed**; all pre-existing untracked documents are
  preserved byte-for-byte.
* **No commit, no amend, no rebase, no squash, no push, no history rewrite.**
* Phase 3 remains **uncommitted in the working tree**, as requested. A commit
  will only be made after explicit authorization.

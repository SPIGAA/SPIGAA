# Step 9 Outline Refinement Report — P1–P5 Resolution

**Date:** 2026-12-13
**Branch:** `cache` @ `ec5f627c0d6c06a179eb866e189d7269aad4320a`
**Source of truth:** `docs/offline-cache-plan.md` (revision 2)
**Artifact updated:** `docs/step9_outline.md` (808 lines, from 719)

---

## 1. Initial Git snapshot

| Property | Value |
|---|---|
| Branch | `cache` |
| HEAD | `ec5f627c0d6c06a179eb866e189d7269aad4320a` |
| `origin/cache` | `ec5f627c0d6c06a179eb866e189d7269aad4320a` |
| Ahead/behind | `0 / 0` |
| Working tree | Clean — 3 untracked files: `docs/step9_outline.md`, `step8-audit-report.md`, `step8-remediation-report.md` |
| Tracked files modified | **None** |

---

## 2. Evidence used to resolve P1–P5

| Point | Source |
|---|---|
| **P1** — `lastOutcome` chronology | `lib/data/sync/sync_state.dart:44-98` — `SyncState` has `lastSuccessAt` (success-only), no attempt/completion timestamp. `sync_coordinator.dart:541` updates `lastSuccessAt` only on success. Map iteration order is not time. |
| **P2** — Offline semantics | `sync_coordinator.dart:584-607` — `_finalizeRun` emits `staleOffline` **only if** `current.hasUsableValue` (`freshness != unknown`). Otherwise emits `failed`. `classifySyncError` maps network errors to `offline`. |
| **P3** — Repeated incomplete | `sync_coordinator.dart:371-395` — `recordIncomplete` sets `freshness = stale` if `lastSuccessAt != null` else `unknown`. Banner condition must gate on usable cache (same as `staleOffline` logic). Plan §6.3: "After 3 consecutive incomplete … escalate to a visible error" — only makes sense when there is data to show. |
| **P4** — Global indicator | `global_sync_indicator.dart:67-181` — computes `staleCount`, `failedCount`, `unverifiedCount`, `anySyncing`, `anyQueued` and renders spinner/badge/tooltip. `SyncNoticeListener` (`sync_notice_banner.dart:148-302`) renders `failed`/`staleOffline` globally. Plan §9 line 804: "One compact banner… shows offline, unverified, or repeated incomplete only". |
| **P5** — Airplane-mode test | Existing `test/cache/app_state_cache_test.dart:84-189` demonstrates offline restore with seeded cache using `FakeCacheStore` + `MockClient(503)`. `FakeCacheStore` tracks `writeCount` and `log`. Grades path in `app_state.dart:1615-1629` persists via `record()` inside epoch-guarded `finally` block. |

---

## 3. Exact decisions and updated semantics

| P# | Decision |
|---|---|
| **P1** | **Omit `lastOutcome` from the aggregate.** No reliable ordering mechanism exists. The banner only needs three boolean conditions, not a diagnostic outcome. |
| **P2** | **Offline is a per-scope condition gated by usable cache.** `hasOfflineScopeWithCache = any scope where lastOutcome == offline AND freshness != unknown`. Mixed-outcome resources: only scopes with cached data contribute. Reset/logout clears via `reset()`. |
| **P3** | **Repeated incomplete requires usable cache.** `hasRepeatedIncompleteWithCache = any scope where consecutiveIncomplete >= 3 AND freshness != unknown`. Incomplete-only scopes stay with screen-level error state. Same guard applies to `offline` and `unverified` banner conditions. |
| **P4** | **`GlobalSyncIndicator` becomes a pure details/navigation affordance.** Removed: stale count, refresh spinner, attention dot for banner conditions. Preserved: bottom sheet with per-resource tiles + retry buttons. `SyncNoticeListener` keeps only `changed`; stops rendering `failed`/`staleOffline`. |
| **P5** | **Airplane-mode test specifies three guarantees** (A: cache-first hydration, B: failed revalidation preserves cache with `writeCount`/`log` evidence, C: recovery without restart). Uses existing `FakeCacheStore` + `MockClient` / `FakeClassicSource`. Includes limitation clause. |

### Additional P5 requirement — Grades composite activity safety
Added lifecycle safety requirements to R5 (§11.R5):
- Activity bracket on unscoped `grades` key begins before batch load, ends in all terminal paths.
- Epoch/request guards respected; obsolete op never clears newer op's activity.
- No premature idle from concurrent/deduplicated ops.
- Targeted tests for overlapping, cancelled, failed, successful grades operations.

---

## 4. Sections of the outline changed

| Section | Change |
|---|---|
| **§4 (Requirements matrix)** | R-2, R-4, R-5, R-8 updated with precise conditions; R-2 now "three booleans from aggregate"; R-8 adds "with usable cached data" guard; R-4 specifies explicit activity bracket. |
| **§5 (State model)** | `SyncResourceState` rewritten: removed `lastOutcome`; added `hasOfflineScopeWithCache`, `hasUnverifiedScopeWithCache`, `hasRepeatedIncompleteWithCache` booleans. Folding rules rewritten with per-scope gates. |
| **§6 (Lifecycle)** | 6.1, 6.3, 6.6, 6.7 updated: banner hidden when no usable cache; repeated incomplete only activates with cache; offline only with cache. |
| **§7 (Banner)** | 7.1/7.2 conditions rewritten with `has*WithCache` booleans. 7.5: "No dismissal" made explicit decision. 7.8: `GlobalSyncIndicator` now pure details affordance; attention dot removed. |
| **§8 (Concurrency)** | Step 8 incomplete handling row updated: "reads the same counter **with the usable-cache guard**". |
| **§9 (File sequence)** | Step 1: added `readAllCachedAndHydrate`. Step 2: explicit activity bracket with lifecycle safety. Step 5: attention dot removal confirmed. |
| **§10 (Test plan)** | 10.1: added "Repeated incomplete **without usable cache**" test, "Grades activity lifecycle" test. 10.2: added "Hidden for offline without usable cache", "Hidden for repeated incomplete without usable cache". 10.4: expanded to three explicit guarantees A/B/C with write-count evidence. |
| **§11 (Risks)** | R2, R3, R5 updated with final decisions. New R5 lifecycle safety detailed. |

---

## 5. Updated test acceptance criteria (summary)

| File | Key new/changed assertions |
|---|---|
| `sync_state_axes_test.dart` | `hasRepeatedIncompleteWithCache == false` for 3 incompletes with `unknown`; grades activity lifecycle across all terminal paths |
| `cache_status_banner_test.dart` | Offline/unverified/repeated incomplete hidden when `freshness == unknown`; no "synced" state; no raw scopes |
| `global_sync_indicator_test.dart` | No stale count, no spinner, no attention dot for banner conditions; details sheet + retry intact |
| `sync_notice_banner_test.dart` | `changed` still renders; `failed`/`staleOffline` no longer render globally |
| `airplane_mode_test.dart` | Three guarantees: (A) content renders before network; (B) `writeCount` unchanged, no deletes, cache intact; (C) recovery clears banner, updates `lastSuccessAt`, resets `consecutiveIncomplete` |

---

## 6. Remaining ambiguity

**None.** All five points resolved with explicit decisions. The document is internally consistent:
- Scope matches plan §9 (and §12 gate).
- Architecture uses existing `SyncCoordinator` as sole state owner.
- No second state manager, no scheduler, no plan file modification.
- R1 (step numbering) and R10 (§14 staleness) recorded as documentation-only follow-ups.

---

## 7. Confirmation: no implementation files changed

- `git diff HEAD` — **empty** (no tracked file modifications).
- Only `docs/step9_outline.md` (untracked, new/overwritten) was written.
- No production code, tests, localization, or `docs/offline-cache-plan.md` touched.
- No commits created, no pushes performed.

---

## 8. Final Git status and diff summary

```
?? docs/step9_outline.md      (808 lines, up from 719)
?? step8-audit-report.md      (unchanged)
?? step8-remediation-report.md (unchanged)
```

No tracked files modified. `HEAD == origin/cache == ec5f627c0d6c06a179eb866e189d7269aad4320a`.

---

## Verdict

**STEP 9 OUTLINE APPROVED: P1–P5 resolved, document internally consistent, ready for implementation authorization.**
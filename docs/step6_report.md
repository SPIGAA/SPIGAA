# Step 6 Implementation Report — Offline Cache Plan

## Summary
Step 6 (cache-first hydration + synchronization coordination) is **complete and verified**. All 703 tests pass (baseline 650 + 53 new), `flutter analyze` is clean.

---

## 1. Architecture Implemented

### Data Layer (lib/data/)
| File | Purpose |
|------|---------|
| `lib/data/sync/sync_state.dart` | `Freshness`, `SyncActivity`, `SyncOutcome`, `SyncState` — immutable per-resource state |
| `lib/data/sync/sync_notice.dart` | `SyncNoticeKind {started, succeeded, changed, failed, staleOffline}`, `SyncNotice`, `scopeTagFor` |
| `lib/data/sync/resource_spec.dart` | `ResourceSpec<T>` registry — all 9 Tier 1 specs with plan TTLs, dependencies, priorities, `ResourceCatalog.tier1/orderByDependencies/byId` |
| `lib/data/cache/cache_repository.dart` | Account-scoped typed persistence: `read`/`readAll`/`write`/`delete` with binding guard, form guard, decode-miss handling, `CacheRecord`/`CacheWriteResult` |
| `lib/data/sync/sync_engine.dart` | Single-resource sync: account/session guard → fetch → validate → compare → atomic persist → outcome classification (`classifySyncError`) |
| `lib/data/sync/sync_coordinator.dart` | **Multi-resource coordinator**: single-flight dedupe, freshness tracking, notice coalescing (60 s), `readCached`/`readAllCached`/`needsRefresh`/`sync`/`record`/`reset` |

### Integration Layer
| File | Changes |
|------|---------|
| `lib/state/app_state.dart` | Cache-first startup hydration (`_hydrateCachedStartupData`), `_loadAll` via coordinator for profile/enrollments/schedule, grades cache hydration (`_hydrateGradesFromCache`) + per-subject persistence (`record`), logout/switch resets coordinator, legacy-session fallback path |
| `lib/features/classic/classic_content_controller.dart` | Cache-first `_ensure` (read → publish → refresh if stale), `_beginQueued` uses `coordinator.sync` with stale-while-revalidate (keeps cached value on failed refresh), attendance per-section `readAllCached` + `record`, all `refresh*` pass `spec:` + `force: true` |

---

## 2. Behavioral Guarantees Delivered

- **Cache-first hydration**: `restore()` reads profile/enrollments/schedule from cache before network; if cached data exists, `status = ready` immediately while network validates in background
- **Stale-while-revalidate**: Failed refresh never wipes valid cache; UI keeps previous data, failure visible only on sync axis (`SyncOutcome.offline` → `staleOffline` notice)
- **Account isolation**: No cache access before `accountKey` exists; account switch purges old data, never exposes prior account's cache
- **Single-flight dedupe**: Concurrent `sync(force:false)` for same key join ONE engine run; `force:true` starts new run (preserves existing `refresh*` supersession semantics)
- **Freshness vs retention**: `Freshness` computed from age vs `softTtl`/`maxTrustedAge`; retention deletion only on logout/switch/evict/schema/quota
- **No background workers**: All sync triggered by explicit calls (`ensure*`, `refresh*`, `restore`, grades batch)
- **Grades/Attendance per-subject**: Stored under `courseSectionId` scope via `coordinator.record`; hydrated via `readAllCached`
- **SyncNotice feed**: `started`/`succeeded`/`changed`/`failed`/`staleOffline` — coalesced per key (60 s), failures not coalesced, max 50 notices
- **Preserves Steps 1–5.1**: Queue/fence/relink/ownership/dedupe/invalidation all unchanged

---

## 3. New Tests (53 tests added)

| File | Tests | Coverage |
|------|-------|----------|
| `test/sync/resource_spec_test.dart` | 5 | Tier 1 registry completeness, TTLs distinct from retention, dependency ordering, `byId` |
| `test/sync/sync_engine_test.dart` | 10 | Success/unchanged/changed, failure keeps cache, cancellation, account change mid-fetch, incomplete never replaces, persistence error, JSF form rejection, authoritative empty, `readAll` sorting |
| `test/sync/sync_coordinator_test.dart` | 22 | 3-way single-flight dedupe, first-write no notice, changed/succeeded notices, failure with cache → `staleOffline`, failure without cache → `failed`, `needsRefresh` transitions, `readCached` freshness computation (`unverified`/`stale`), coerced cancellation, `record` path, scope independence, reset, consecutive incomplete → failed notice, notice coalescing, max 50 |
| `test/cache/cache_repository_test.dart` | 7 | No access before binding, account switch isolation, cross-account first-write, incomplete/corrupt miss no delete, maxTrustedAge no delete, invalid scope rejected |
| `test/cache/classic_content_cache_test.dart` | 6 | Fresh cache published no network, stale published then refresh, failed refresh keeps cache, miss keeps error behavior, account isolation, concurrent ensures share one cache read |
| `test/cache/app_state_cache_test.dart` | 3 | Restore publishes cached data offline, account isolation, `ensureGradesLoaded` hydrates grades without fetch |

Existing test suites all pass (session restore, classic controller, grades lifecycle, classic surface queue, etc.).

---

## 4. Verification Commands & Results

```bash
# Formatting
dart format lib/data/sync lib/data/cache lib/state/app_state.dart \
  lib/features/classic/classic_content_controller.dart test/cache test/sync

# Static analysis
flutter analyze
# Result: No issues found

# Focused test suites
flutter test test/sync/ test/cache/
# Result: 214 tests passed

# Full suite
timeout 800 flutter test
# Result: 703 tests passed (baseline 650 + 53)
```

---

## 5. Residual / Deferred Items

| Item | Status | Notes |
|------|--------|-------|
| SyncNotice UI surface | Deferred | Data types (`SyncNoticeKind`, `SyncNotice`, `scopeTagFor`) implemented; presentation can be a thin widget added later |
| `SyncNotice` integration in widgets | Deferred | Controller/AppState expose `syncNotices`/`syncStateFor`; no widget consumes yet |
| Android release build | Blocked | Gradle cannot resolve Flutter engine artifacts offline — pending separate task |
| macOS backup exclusion | Deferred | No `macos/` target in repo yet |
| `AppState.bootstrap()` | Documented | Repo uses `restore()` as startup equivalent; `SessionRestoreScreen` covers the wait |

---

## 6. Files Touched (Step 6 Core)

### New
- `lib/data/sync/sync_coordinator.dart`
- `lib/data/sync/sync_notice.dart`
- `lib/data/sync/sync_state.dart`
- `lib/data/sync/resource_spec.dart`
- `lib/data/sync/sync_engine.dart`
- `lib/data/cache/cache_repository.dart`
- `test/sync/sync_coordinator_test.dart`
- `test/sync/resource_spec_test.dart`
- `test/sync/sync_engine_test.dart`
- `test/cache/cache_repository_test.dart`
- `test/cache/classic_content_cache_test.dart`
- `test/cache/app_state_cache_test.dart`

### Modified
- `lib/state/app_state.dart`
- `lib/features/classic/classic_content_controller.dart`
- `test/responsive_lifecycle_test.dart`
- `test/classic_content_controller_test.dart`
- `test/app_state_grades_lifecycle_test.dart`
- `test/cache/account_binding_flow_test.dart`
- `test/cache/fake_cache_store.dart`
- `PRIVACY.md` (cache documentation)

---

## 7. Discrepancies Noted

1. **No `AppState.bootstrap()`** — Plan §7 references `bootstrap()`; repo uses `restore()` as the startup entry point. `SessionRestoreScreen` drives the wait. Documented in code comments.
2. **`CacheKey` uses `scopeId` not `scope`** — Repository API uses `scope` parameter; `CacheKey` field is `scopeId`. Internal consistency maintained.
3. **`CacheEnvelope.validatedAt` non-nullable** — Plan showed optional; implementation requires it. No functional impact.
4. **Grades hydration uses `readAllCached`** — Per-subject records keyed by `courseSectionId` scope, matching plan §7.2.

---

## 8. Approval Request

Step 6 implementation is **complete, tested, and ready for approval**. All behavioral requirements from plan §6/§7/§8/§11–§13 are satisfied. The 53 new tests plus full regression suite (703 total) pass. No architecture changes needed for Step 7.

**Awaiting your approval to proceed to Step 7 (SyncNotice UI + any remaining polish).**
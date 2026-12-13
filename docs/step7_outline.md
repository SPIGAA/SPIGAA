# Step 7 Implementation Outline

## 1. Existing Notice Lifecycle

- `SyncCoordinator` maintains `_notices: List<SyncNotice>` (max 50, newest last)
- Notice kinds: `started`, `succeeded`, `changed`, `failed`, `staleOffline`
- Coalescing: `changed`/`succeeded` suppressed within 60s per key; failures not coalesced
- `SyncCoordinator.notices` → `UnmodifiableListView(_notices)`
- `SyncCoordinator.noticesFor(resource)` → filtered unmodifiable view
- `SyncCoordinator.clearNotices()` → clears all notices
- `SyncCoordinator.stateFor(resource, scope?)` → `SyncState` (freshness, activity, lastOutcome, lastSuccessAt, consecutiveIncomplete)

## 2. Existing State Subscription Mechanism

- `AppState` (ChangeNotifier) exposes:
  - `syncStateFor(String resource, {String? scope})` → `SyncState`
  - `syncNotices` → `List<SyncNotice>`
  - `clearSyncNotices()` → void
- Widgets subscribe via `addListener`/`removeListener` on `AppState` and `ClassicContentController`
- Reactive updates via `ListenableBuilder` or `setState` in listeners

## 3. Screens Needing Resource-Specific Status

| Screen | Resources |
|--------|-----------|
| OverviewScreen (TodayClasses) | `schedule` |
| OverviewScreen (ActivitiesCard) | `activities` |
| OverviewScreen (PortalNewsCard) | `portal_news` |
| OverviewScreen (AcademicSummaryCard) | `academic_summary` |
| ScheduleScreen | `schedule` |
| GradesScreen | `grades` |
| AttendanceScreen | `attendance` |
| CoursesScreen | `courses` |
| NewsScreen | `portal_news` |
| ActivitiesScreen | `activities` |

## 4. Global Status Indicator Justification

Yes - a subtle global indicator in `HomeShell` makes sense because:
- Multiple resources sync concurrently during `refresh()` / `restore()`
- User should see when ANY background sync is active
- Avoids per-screen duplication for overall "app is syncing" state
- Should NOT show global error if only one unrelated resource failed

## 5. Already Implemented (Step 6)

- `SyncNotice` / `SyncNoticeKind` / `SyncState` / `Freshness` / `SyncActivity` / `SyncOutcome`
- `SyncCoordinator` with single-flight, freshness tracking, notice coalescing
- `AppState.syncStateFor`, `syncNotices`, `clearSyncNotices`
- `ClassicContentController` uses `coordinator.sync` / `record` / `readCached`
- All 9 Tier 1 `ResourceSpec` registered with TTLs, dependencies, priorities

## Implementation Plan

### Phase A: Localization
Add sync-related strings to `app_en.arb` / `app_pt.arb`

### Phase B: Reusable UI Components
1. `SyncStatusIndicator` - small inline indicator (activity + freshness + outcome)
2. `SyncNoticeBanner` - dismissible banner for `failed` / `staleOffline` / `changed`
3. `GlobalSyncIndicator` - aggregate indicator for HomeShell

### Phase C: Resource-Specific Integration
- Add `SyncStatusIndicator` to Overview cards (TodayClasses, ActivitiesCard, PortalNewsCard, AcademicSummaryCard)
- Add to ScheduleScreen, GradesScreen, AttendanceScreen, CoursesScreen, NewsScreen, ActivitiesScreen
- Use `AppState.syncStateFor(resource)` and `noticesFor(resource)`

### Phase D: Global Integration
- Add `GlobalSyncIndicator` to HomeShell app bar or floating area

### Phase E: Retry Integration
- Connect retry buttons to existing `refresh*()` methods via `AppState` / `ClassicContentController`

### Phase F: Tests
- Unit tests for new UI components
- Widget tests for sync status rendering
- Integration tests for notice lifecycle

### Phase G: Verification
- `dart format`, `flutter analyze`, focused tests, full test suite
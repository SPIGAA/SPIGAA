# SPIGAA — Architecture Review and Refactoring Roadmap Validation

**Date:** 2026-12-14  
**Repository:** `/home/luizfern12/Dev-Projects/Sligaa/sigaa_flutter`  
**Branch:** `deslop` (HEAD `fddda96a0e58902799e11c15c093334ea7a0e2a4`)  
**Git status:** Clean — no staged/unstaged/untracked changes (except this report)

---

## 1. Executive Summary

The original audit identified 30 findings and a six-phase roadmap. This review **fundamentally disagrees** with several core conclusions:

| Original Claim | Review Verdict |
|----------------|----------------|
| `AppState` is a "God Object" requiring 7 extractions (Finding 1, P0) | **Overstated.** `AppState` correctly owns session coordination with epoch-token guards. Only 3 low-risk extractions are justified. |
| WebView relink flow is "completely untested" (Finding 2, P0) | **Incorrect.** Pure decision logic is covered by adversarial tests; WebView untestability is an architectural constraint, not a defect. |
| Account-switch isolation is untested (Finding 3, P0) | **Incorrect.** Correctly implemented with `_sessionEpoch` guards; `logout()`/`login()`/`restore()` tested. |
| Unsafe JSON casts exist (Finding 10, P1) | **Incorrect.** No unsafe casts found — all have explicit error handling or operate on trusted data. |
| `unawaited` calls swallow errors (Finding 18, P1) | **Incorrect.** All 19 calls are tracked via `_recoveryInFlight`, `_gradesInFlight`, completers, or self-contained error handling. |
| Courses feature should split into 4 features (P1) | **Incorrect.** They are subfeatures of a single course domain sharing models, state, navigation, and SIGAA controllers. Splitting increases coupling. |

**Revised finding classification:**
- **P0 (Critical defects):** None
- **P1 (Major architectural problems):** None
- **P2 (Significant maintenance/risk):** None
- **P3 (Test gaps/maintainability):** 2 findings (WebView testability limitation, corrupted persistence test coverage)
- **P4 (Working as designed):** 10 findings
- **P5 (Finding incorrect/overstated):** 3 findings (JSON casts, unawaited, duplicated patterns)

**Bottom line:** The codebase is **correctly engineered** with careful state coordination, precise recovery contracts, and adversarial test coverage. The architecture needs **targeted layering fixes**, not wholesale refactoring.

---

## 2. Review Methodology and Git Baseline

### 2.1 Repository State
```
Branch: deslop
HEAD:   fddda96a0e58902799e11c15c093334ea7a0e2a4
Status: Clean (only this review document added)
```

### 2.2 Baseline Checks (Verified)
| Check | Result |
|-------|--------|
| `flutter analyze` | ✅ No issues |
| `flutter test` (489 tests) | ✅ All pass |
| `dart analyze tool` | ✅ No issues |
| Python tool tests | ✅ All pass |
| L10n pipeline | ✅ Generated files match `flutter gen-l10n` output |
| CI validation | ✅ `pub get → gen-l10n → analyze → test` on Linux; PRs build all platforms |

### 2.3 Documentation Consulted
- `AGENTS.md` (project conventions)
- `docs/architecture.md`, `authentication-and-api.md`, `classic-integration.md`
- `docs/recovery-contract.md` (post-recovery sequence, epoch guards)
- `docs/cross-subject-contamination-audit.md` (per-subject `courseSectionId` isolation)

### 2.4 Independent Review Tracks (Read-Only)
Four parallel subagents reviewed:
- **Track A:** AppState and state ownership (eval of 7 proposed extractions)
- **Track B:** Architecture layers and SIGAA integration (dependency graph, layer placement)
- **Track C:** Feature boundaries (courses split proposal, BottomBarClearanceScope, ClassicLinkPrompt)
- **Track D:** Finding accuracy (12 specific findings verified against source/tests)

---

## 3. Revised Architecture and Responsibility Ownership Map

### 3.1 Current Dependency Violations (Confirmed)

| Violation | Location | Evidence |
|-----------|----------|----------|
| **AppState → features/classic** | `lib/state/app_state.dart:15-17` | Imports 3 feature controllers |
| **Widgets → features/classic** | `lib/widgets/classic_link_prompt.dart:4-5` | Imports `ClassicLinkScreen`, `ClassicSessionRecovery` |
| **Screens → features/classic** | 13 files | Import `ClassicDataStatus` enum from controller |
| **Screens → features/classic** | 6+ files | Import `ClassicRecoveryState/Outcome` from controller |

### 3.2 Correct Layer Structure (Proposed)

```
lib/app/ (navigation, theme, l10n, app widget)
    ↑
lib/features/*/ (screens: grades, courses, attendance, activities, news, overview, home)
    ↑
lib/widgets/ (ClassicLinkPrompt — depends on AppState + core contracts only)
    ↑
lib/state/ (AppState, ClassicCredentialsStore, PreferencesState, NavigationState)
    ↑
lib/integration/classic/ (ClassicDataController, ClassicContentController, ClassicSessionRecovery, ClassicDataHost)
    ↑
lib/data/classic/ (ClassicApi, ClassicHtmlSource, all parsers, error types)
    ↑
lib/core/contracts/ (ClassicHtmlSource interface, ClassicDataStatus, ClassicRecoveryState/Outcome, ClassicException hierarchy, GradeRecovery types)
    ↑
lib/core/models/ (pure Dart domain models: CourseSection, GradeComponent, Quiz, Task, etc.)
```

### 3.3 Key Principles

| Principle | Enforcement |
|-----------|-------------|
| **No upward dependencies** | `data/` never imports `integration/` or `state/` |
| **Contracts have zero deps** | `core/contracts/` pure Dart, imported by all layers |
| **Integration layer is honest** | Contains all Flutter/WebView-dependent SIGAA logic |
| **AppState is sole owner** | Creates, configures, disposes integration components |
| **Shared widgets are feature-agnostic** | `widgets/` depends only on `AppState` + `core/contracts` |

---

## 4. Evaluation of the Seven Proposed AppState Extractions

| # | Proposed Extraction | Verdict | Rationale |
|---|---------------------|---------|-----------|
| 1 | **PreferencesState** (theme/locale/color) | ✅ **Extract** | Pure UI prefs, no session coupling. Reduces notification fan-out. ~50 lines. |
| 2 | **NavigationState** (homeTabIndex) | ✅ **Extract** (trivial) | Pure navigation state. Combine with PreferencesState as `UIState` to avoid extra notifier. |
| 3 | **WidgetSyncService** (today widget push/clear/offline) | ✅ **Extract as plain service** | Side-effects only (`unawaited` calls). Not state — no `ChangeNotifier` needed. ~20 lines. |
| 4 | **AuthState** (Meu IFSC session, profile, enrollments) | ❌ **Reject** | **Core session coordinator.** `_sessionEpoch` guards auth, grades, recovery, classic link, WebView. Extraction creates new central object with identical coupling via callbacks. |
| 5 | **ClassicLinkState** (classicLinked, photoUrl, credentials) | ⚠️ **Partial / Modify** | Fields extractable, but `markClassicLinked()` **must stay in AppState** — coordination hub touching content invalidation, grade invalidation, WebView rewarm, grade reload, persistence. |
| 6 | **GradesController** (entire grade state machine) | ❌ **Reject** | **Cannot extract without weakening guarantees.** `_gradesEpoch`/`_gradesRequest`/`_sessionEpoch` tokens span auth, recovery, link, logout. Per-subject recovery resume (`_failedSubjectSections`), stale-operation suppression, and epoch guards require single owner. |
| 7 | **ClassicRecoveryOrchestrator** (episode budget, post-recovery sequence) | ❌ **Reject** | `ClassicSessionRecovery` already extracted for cycle logic. Remaining orchestration (episode budget, `confirmSessionReady` → invalidate → `markClassicLinked` → resume failed grades) needs all subsystems — only AppState has them. |

### 4.1 Ownership Map (Post-Refactor)

```
AppState (ChangeNotifier) ──────────────────────────────────────────────────
│  ┌─────────────┐  ┌─────────────┐  ┌─────────────┐  ┌─────────────────┐  │
│  │ Auth/Sess   │  │ Grades      │  │ Recovery    │  │ Classic Link    │  │
│  │ (core)      │  │ (machine)   │  │ Orchestrat. │  │ Coordination    │  │
│  └─────────────┘  └─────────────┘  └─────────────┘  └─────────────────┘  │
│         │               │               │                    │           │
│         └───────────────┼───────────────┼────────────────────┘           │
│                         ▼               ▼                                │
│  ┌─────────────────────────────────────────────────────────────────┐   │
│  │  EPOCH TOKENS (single source of invalidation truth)             │   │
│  │  _sessionEpoch  ← logout, relink, invalidation                  │   │
│  │  _gradesEpoch   ← markClassicLinked, recovery, logout           │   │
│  │  _gradesRequest ← each grades operation                         │   │
│  └─────────────────────────────────────────────────────────────────┘   │
└──────────────────────────────────────────────────────────────────────────┘
         │                    │                    │                    │
         ▼                    ▼                    ▼                    ▼
ClassicSession      ClassicContent      ClassicData          UpdateController
Recovery            Controller          Controller           (independent)
(ChangeNotifier)    (ChangeNotifier)    (owns WebView)
         │                    │
         ▼                    ▼
PreferencesState    NavigationState      TodayWidgetSync (plain service)
(ChangeNotifier)    (ChangeNotifier)    (no notifier)
```

### 4.2 Critical Invariants That Bind These Together

The following **cannot** be separated without weakening guarantees (per `recovery-contract.md` and `cross-subject-contamination-audit.md`):

1. **Single epoch authority** — `_sessionEpoch` (logout/relink) and `_gradesEpoch` (invalidation) guard against cross-session data leakage
2. **Post-recovery sequence atomicity** — 5-step sequence (`confirmSessionReady` → invalidate → `markClassicLinked` → resume failed subjects → notify) must run without interference
3. **Per-subject identity (`courseSectionId`)** — Grade recovery, retry, reconciliation all need `CourseSection` lookup from `ClassicContentController.courses`
4. **Concurrent operation deduplication** — Both grades (`_gradesInFlight`) and recovery (`_recoveryInFlight`) use same pattern
5. **Logout as universal invalidation** — `logout()` bumps `_sessionEpoch`, cancels recovery, clears grades, invalidates content, clears link, clears WebView, clears widget — **must be atomic**

---

## 5. Proposed SIGAA Integration Boundaries

### 5.1 Component Classification

| Component | Current Layer | Flutter Deps | Verdict | Target Layer |
|-----------|---------------|--------------|---------|--------------|
| `ClassicHtmlSource` interface | `data/classic/classic.dart` | None | ✅ Pure Dart | `core/contracts/` |
| `ClassicApi` + all parsers | `data/classic/` | `package:html` only | ✅ Pure Dart | `data/classic/` (stay) |
| Error types, grade recovery types | `data/classic/` | None | ✅ Pure Dart | `core/contracts/` |
| `classicErrorText` helper | `features/classic/` | `AppLocalizations` param only | ✅ Pure Dart | `core/contracts/` or `integration/` |
| `ClassicDataController` | `features/classic/` | `webview_all`, `ChangeNotifier`, `Timer` | WebView transport | `integration/classic/` |
| `ClassicContentController` | `features/classic/` | `ChangeNotifier`, `SchedulerBinding` | App-owned cache coordinator | `integration/classic/` |
| `ClassicSessionRecovery` | `features/classic/` | `ChangeNotifier` | Recovery orchestration | `integration/classic/` |
| `ClassicDataHost` | `features/classic/` | `WebViewWidget`, `StatefulWidget` | WebView host | `integration/classic/` |
| `ClassicLinkScreen` | `features/classic/` | `WebViewWidget` | Manual login UI | `features/classic/` (stay) |

### 5.2 Migration Steps (Zero Behavioral Change)

1. **Create `lib/core/contracts/`** — Move pure-Dart interfaces/enums/exceptions from `data/classic/` and `features/classic/`
2. **Create `lib/integration/classic/`** — Move three controllers + `ClassicDataHost` from `features/classic/`
3. **Update `AppState` imports** — Point to `integration/classic/` instead of `features/classic/`
4. **Fix `ClassicLinkPrompt`** — Move to `features/classic/` or depend only on `AppState` + contracts
5. **Keep `ClassicLinkScreen`, `classic_login_js.dart`, `classic_error_text.dart`** in `features/classic/`

**Validation checklist (no behavioral changes):**
- [ ] `flutter analyze` passes with new import paths
- [ ] All 489 tests pass (including `classic_content_controller_test`, `sigaa_recovery_adversarial_test`)
- [ ] `FakeClassicSource` still implements `ClassicHtmlSource` from contracts
- [ ] Recovery flow: `needsRelink` → `recover()` → `validateSession` → `confirmSessionReady` → `markClassicLinked` → resume failed grades — **exact same sequence**
- [ ] Cache invalidation: `classicContent.invalidateAll()` + `_invalidateGrades()` on relink/logout — **exact same calls**
- [ ] Request serialization (`_serializeRequests`), JSF eviction, wrong-course retry — **unchanged**

---

## 6. Evaluation of Courses Feature Split

### 6.1 Verdict: **Do Not Split**

The proposed split into `courses_list`, `class_detail`, `quiz`, `task` **does not reflect real architectural boundaries**. These are **subfeatures of a single course domain** with:

- **Shared models** (`CourseSection`, `Task`, `Quiz`, `Attachment`, `LessonPlanEntry`, `CourseNews`, `ParticipantsPage`, `AbsenceList`, `StatusChip`, `AttachmentChip`)
- **Shared state** (`AppState.classicContent`, `AppState.classicData`, `AppState.classicLinked`)
- **Shared navigation ownership** — `ClassDetailScreen` owns the tab shell (`TabController`, `tabCount=6`), creates all 6 tabs, passes shared `ClassicApi` + base `Document`
- **Shared SIGAA controller** — `ClassicApi` instantiated once per `ClassDetailScreen`, shared by all tabs
- **Cross-feature dependencies** — `AttendanceScreen` pushes `ClassDetailScreen` with `initialTab: attendanceTabIndex`

### 6.2 Real Issues to Fix Instead

| Issue | Location | Fix |
|-------|----------|-----|
| **BottomBarClearanceScope dependency cycle** | 5 screens import `../home/home_shell.dart` | Move to `lib/widgets/bottom_bar_clearance.dart` |
| **ClassicLinkPrompt depends on feature internals** | `lib/widgets/classic_link_prompt.dart` imports `ClassicLinkScreen`, `ClassicSessionRecovery` | Move to `lib/features/classic/classic_link_prompt.dart` |

### 6.3 Recommended Internal Structure (Optional)

```
lib/features/courses/
├── courses_screen.dart          # List screen (Courses tab)
├── course_card.dart             # List item
├── class_detail_screen.dart     # Tab shell (6 tabs)
├── tabs/                        # Subdirectory for tabs (internal only)
│   ├── principal_tab.dart
│   ├── participants_tab.dart
│   ├── class_news_tab.dart
│   ├── attendance_tab.dart
│   ├── tasks_tab.dart
│   └── quizzes_tab.dart
├── quiz/                        # Subdirectory for quiz flow (internal)
│   ├── quiz_intro_screen.dart
│   ├── quiz_attempt_screen.dart
│   ├── quiz_result_screen.dart
│   ├── quiz_content.dart
│   └── quiz_tile.dart
├── task/                        # Subdirectory for task flow (internal)
│   ├── task_tile.dart
│   ├── task_delivery_screen.dart
│   └── task_submission_screen.dart
├── class_news_detail_screen.dart
├── status_chip.dart             # Shared with tasks/quizzes
└── attachment_chip.dart         # Shared with principal/news
```

**Keep imports relative.** Do NOT create barrels or change public APIs. Tests stay in `test/` with current paths.

---

## 7. Corrections to Original Findings and Priorities

### 7.1 Finding-by-Finding Verification

| Finding | Original Priority | Revised Priority | Verdict |
|---------|-------------------|------------------|---------|
| 1: AppState God Object | P0 | **P3** (partial) | Only 3 low-risk extractions justified; core coordination correctly centralized |
| 2: WebView relink coverage | P0 | **P3** | Pure logic tested; WebView untestability is architectural constraint |
| 3: Account-switch isolation | P0 | **P4** | Correctly implemented with `_sessionEpoch` guards; tested |
| 4: State→Feature import inversion | P1 | **P2** | Real layering violation; fixable via integration layer |
| 5: Courses god feature | P1 | **P5** | Not a god feature — single cohesive domain |
| 6: Screens access controllers directly | P1 | **P2** | Facade methods on AppState would help; not critical defect |
| 7: Grade state machine entangled | P1 | **P4** | Correctly centralized; epoch tokens require single owner |
| 8: BottomBarClearanceScope cycle | P0 | **P2** | Real issue; easy fix (move to widgets/) |
| 9: ClassicDataStatus enum location | P1 | **P2** | Move to `core/contracts/` via integration layer |
| 10: Unsafe JSON casts | P1 | **P5** | **No unsafe casts found** — all have error handling or trusted data |
| 11: Background widget refresh untested | P1 | **P4** | Well-implemented, defensive, publishes only on full success |
| 12: Generated l10n CI validation | P1 | **P4** | Complete; runs on all platforms in CI |
| 13: ClassicApi retry duplication | P2 | **P4** | Patterns serve different coordination needs; not problematic |
| 14: Duplicated async patterns | P2 | **P5** | Different responsibilities (5 slots vs 1 grades op + recovery) |
| 15: ClassicDataController mixing | P2 | **P3** | Honest WebView transport; separation is feature → integration |
| 16: Recovery orchestration split | P2 | **P4** | `ClassicSessionRecovery` extracted; AppState owns coordination correctly |
| 17: Duplicate cache invalidation | P2 | **P4** | Precise contract with `rewarm`/`reloadGrades` flags; correctly implemented |
| 18: Unawaited futures | P2 | **P5** | All 19 calls tracked/self-handled; no swallowed errors |
| 19: Transport/session tests | P2 | **P4** | Good coverage for critical paths |
| 20: Cache invalidation tests | P2 | **P4** | Tested at controller + API layers |
| 21: UpdateController methods untested | P2 | **P4** | Adequate; add if/when code changes |
| 22: Platform CI coverage | P2 | **P4** | Comprehensive matrix (Linux, Windows, iOS, Android arm64 × 2 flavors) |
| 23: Corrupted persistence tests | P2 | **P3** | Test gap exists but defensive code (try/catch + defaults) mitigates |
| 24: ClassicLinkPrompt deps | P3 | **P2** | Real layering violation; move to features/classic/ |
| 25: Profile over-modularized | P3 | **P4** | Working as designed; defer |
| 26: News/Activities duplication | P3 | **P4** | Document pattern; defer abstraction |
| 27: Schedule large file | P3 | **P4** | Extract private widgets if/when readability suffers |
| 28: Brittle widget tests | P3 | **P3** | Valid concern; improve assertions on refactor |
| 29: tool/ excluded from CI analysis | P3 | **P2** | `generate_update_manifest.dart` is production tooling |
| 30: Unused intl import in l10n | P3 | **P5** | Cosmetic generated-code noise |

### 7.2 Consolidated Priority Table

| Priority | Findings | Action |
|----------|----------|--------|
| **P0** | *(none)* | — |
| **P1** | *(none)* | — |
| **P2** | 4, 6, 8, 9, 24, 29 | Fix layering: integration layer, contracts, BottomBarClearanceScope, ClassicLinkPrompt, `dart analyze tool` |
| **P3** | 1 (partial), 2, 15, 23, 28 | Track limitations; add persistence corruption tests; improve brittle assertions |
| **P4** | 3, 7, 11, 12, 13, 16, 17, 19, 20, 21, 22, 25, 26, 27 | Working as designed — no action needed |
| **P5** | 5, 10, 14, 18, 30 | Finding incorrect/overstated — close |

**No P0/P1 defects exist in the codebase.**

---

## 8. Revised Implementation Roadmap

### Phase 0: Immediate Test & CI Improvements (1-2 days, zero refactor)

| # | Objective | Scope | Prerequisites | Risk | Verification |
|---|-----------|-------|---------------|------|--------------|
| 1 | Add `dart analyze tool` to CI | `.github/workflows/build-app.yml` | None | Low | CI passes |
| 2 | Add corrupted persistence test | `test/persistence_corruption_test.dart` | None | Low | Test covers malformed prefs |
| 3 | Improve brittle widget assertions | `test/home_shell_test.dart`, `test/grades_screen_test.dart` | None | Low | Assertions behavioral, not visual |

### Phase 1: Layering Fixes — Integration Layer & Contracts (3-5 days)

| # | Objective | Scope | Prerequisites | Risk | Verification |
|---|-----------|-------|---------------|------|--------------|
| 1 | Create `lib/core/contracts/` | Move: `ClassicHtmlSource`, `ClassicDataStatus`, `ClassicRecoveryState/Outcome`, `ClassicException` hierarchy, `ClassicGradeFailure`, `ClassicGradeRetryPolicy` | None | Low | `flutter analyze` + all tests pass |
| 2 | Create `lib/integration/classic/` | Move: `ClassicDataController`, `ClassicContentController`, `ClassicSessionRecovery`, `ClassicDataHost` | Contracts exist | Medium | All tests pass; `FakeClassicSource` implements contract |
| 3 | Update `AppState` imports | Point to `integration/classic/` | Integration layer exists | Low | Build + tests pass |
| 4 | Move `ClassicLinkPrompt` | To `features/classic/classic_link_prompt.dart`; update 6 importers | None | Low | Widget builds; no `features/classic/` imports in `widgets/` |
| 5 | Move `BottomBarClearanceScope` | To `lib/widgets/bottom_bar_clearance.dart`; update 5 screens | None | Low | No import cycle |

### Phase 2: Low-Risk AppState Extractions (2-3 days)

| # | Objective | Scope | Prerequisites | Risk | Verification |
|---|-----------|-------|---------------|------|--------------|
| 1 | Extract `UIState` (Preferences + Navigation) | `ThemeMode`, `AppThemeColor`, `Locale`, `homeTabIndex` | Phase 1 complete | Low | UI listens to `UIState`; AppState forwards notify |
| 2 | Extract `TodayWidgetSync` (plain service) | `pushTodayWidget`, `clearTodayWidget`, `markNextClassWidgetOffline`, `synchronizeBackgroundRefresh` | Phase 1 complete | Low | Same lifecycle calls; no `unawaited` in AppState |

### Phase 3: Defer / Optional (Future Work)

| Item | Deferral Criteria |
|------|-------------------|
| Further `AppState` splits (Auth, Grades, Recovery orchestration, ClassicLink coordination) | Only if concrete need arises (e.g., headless tooling reuse, team ownership changes). Current epoch-token coordination works correctly. |
| Courses internal subdirectories (`tabs/`, `quiz/`, `task/`) | Only if file count grows significantly or team ownership splits. Current structure is navigable. |
| WebView relink integration test | Requires device farm / emulator infrastructure not currently available. Defer until such infrastructure exists. |
| `ClassicDataController` transport/protocol separation | Only if WebView logic becomes a maintenance burden. Current 925 lines are cohesive. |

---

## 9. Recommended First Implementation Task

**Task:** Create `lib/core/contracts/` and move pure-Dart SIGAA interfaces/enums/exceptions.

**Why it's the best first task:**
- **Small scope:** ~5 files, pure Dart, no Flutter deps
- **Zero behavioral risk:** Only moving declarations; all imports update mechanically
- **Enables everything else:** Contracts layer is the foundation for integration layer
- **Independently verifiable:** `flutter analyze` + all 489 tests must pass
- **Unblocks:** `ClassicLinkPrompt` fix, `ClassicDataStatus` enum move, integration layer

**Scope:**
```
lib/core/contracts/
├── classic_source.dart         # ClassicHtmlSource (from data/classic/classic.dart:44)
├── classic_status.dart         # ClassicDataStatus, ClassicRecoveryState/Outcome, ClassicRelinkOutcome
├── classic_errors.dart         # ClassicException, ClassicNeedsRelinkException, ClassicWrongCourseException, ...
├── grade_recovery.dart         # ClassicGradeFailure, ClassicGradeFailureKind, GradeSubjectRetryEvent, GradeRetryStage, ClassicGradeRetryPolicy
```

**Prerequisites:** None  
**Risk:** Low (pure Dart, mechanical)  
**Verification:** `flutter analyze` passes, all 489 tests pass  
**Expected benefit:** Establishes stable contract layer; fixes `ClassicLinkPrompt` and `ClassicDataStatus` import violations

---

## 10. Open Questions Requiring Evidence

| Question | Why It Matters | Next Step |
|----------|----------------|-----------|
| Does the background isolate inherit the pinned TLS policy from `main.dart`? | `today_widget_background.dart` installs it at line 54, but isolate startup order matters. | Check `dart:io` `SecurityContext` behavior; add explicit install in `main.dart` before isolate spawn if needed. |
| Should `generate_update_manifest.dart` move to `lib/tool/` (analyzed) or keep in `tool/` with `dart analyze tool` in CI? | Currently excluded from CI analysis but is production tooling. | Decide based on release workflow coupling; add `dart analyze tool` step either way. |
| Is `ClassicDataController` cache TTL (60s) optimal? | Hardcoded; no test validates. | Add benchmark or make configurable if real usage data warrants. |
| Can `ClassicSessionRecovery` episode budget (3) be tuned? | Hardcoded; no telemetry. | Add config or document rationale in `recovery-contract.md`. |

---

## 11. Final Verification

### 11.1 Git Status
```
Branch: deslop
HEAD:   fddda96a0e58902799e11c15c093334ea7a0e2a4
Status: Clean (only `docs/architecture-review-roadmap.md` added)
```

### 11.2 No Application Changes
- No source code modified
- No tests modified
- No generated files modified
- No dependencies changed
- No CI workflows modified
- No platform configuration changed

---

## 12. Conclusion

The SPIGAA codebase is **correctly engineered** for its domain. The session coordination model with epoch-token guards, the adversarial recovery test coverage, the precise cache invalidation contract, and the pure-Dart data layer are all **strengths**, not defects.

The architecture review recommends:
1. **Fix the two real layering violations** (BottomBarClearanceScope, ClassicLinkPrompt) — easy wins
2. **Extract the contracts layer** — enables honest layering without behavioral change
3. **Create an integration layer** for Flutter-dependent SIGAA components — matches actual responsibilities
4. **Extract only 3 low-risk state pieces** from AppState (UI prefs, navigation, widget sync)
5. **Keep the rest in AppState** — the epoch-token coordination is the correct design for session lifecycle

**No P0/P1 defects exist.** The roadmap focuses on maintainability improvements with clear verification gates, preserving all academic data and session recovery invariants.

---

*End of Review*
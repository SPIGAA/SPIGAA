# Cross-Subject Data Contamination Audit

## Executive Summary

This document consolidates findings from the cross-subject contamination investigation, the ViewState reuse trace, and the committed implementation (C2 baseline: 470 passing full-suite tests; 50 targeted C2 tests). It distinguishes **proven** behavior from **hypotheses**.

---

## 1. The Original Stale-JSF-Cache Problem

SIGAA uses JavaServer Faces (JSF) with server-side `javax.faces.ViewState`. Each rendered page carries a unique ViewState token tied to the server's view tree. The original `ClassicDataController.get()` cached all GET responses for 60 seconds, including JSF form pages (`discente.jsf`, `turmas.jsf`). When a cached page was reused:

- The client submitted a **stale ViewState** in subsequent POSTs
- SIGAA's JSF lifecycle may restore the view associated with that stale token
- The restored view could correspond to a **different section** (the server's "current class" state)
- The response HTML exposed only `courseCode` via `#linkCodigoTurma`, not `courseSectionId`
- Validation checked `courseCode`, which is identical for sections of the same course

**Result**: The UI could display "MATH101 - Section A" with Section B's grades/attendance/tasks.

---

## 2. How C2 Prevents Cached JSF Pages from Being Served/Stored

**Implemented in `ClassicDataController` (committed at HEAD 6a558dc):**

| Mechanism | Location | Behavior |
|-----------|----------|----------|
| `containsJsfViewState(html)` | `static bool containsJsfViewState(String html) => html.contains('javax.faces.ViewState');` | Detects any JSF ViewState hidden input in HTML |
| `isCacheableHtml(html)` | `static bool isCacheableHtml(String html) => !containsJsfViewState(html);` | Inverse: only cache pages without ViewState |
| `cachedResponseFor(path, now)` | `@visibleForTesting String? cachedResponseFor(...)` | On cache hit: checks TTL, then **evicts** if entry contains ViewState |
| `get(path)` | `Future<String> get(String path)` | Returns cached entry only if `cachedResponseFor` succeeds; otherwise fetches fresh, then caches **only if** `isCacheableHtml(html)` |

**Coverage (verified by `classic_cache_hardening_test.dart`):**

| Response Type | Contains ViewState? | Cached? |
|---------------|---------------------|---------|
| Portal (`discente.jsf`) | ✅ Yes | ❌ No (never stored; evicted if present) |
| Class listing (`turmas.jsf`) | ✅ Yes | ❌ No (never stored) |
| Class page (`consultar_turma.jsf`) | ✅ Yes | ❌ No (never stored) |
| Submenu pages (grades, attendance, etc.) | ✅ Yes | ❌ No (never stored) |
| Responses without ViewState | ❌ No | ✅ Eligible for the 60s TTL cache |
| File downloads | N/A (bytes) | N/A |

**Tests proving this:**
- `containsJsfViewState detects ViewState in HTML` (unit test)
- `seedCacheForTest JSF entry -> cachedResponseFor returns null and entry is evicted`
- `isCacheableHtml is inverse of containsJsfViewState`

---

## 3. How Wrong-Course Recovery Invalidates the Listing Cache and Rebuilds from Fresh Listing

**Implemented in `_gradeReportForTarget` (classic_api.dart:1014), using `_refreshedTarget` (classic_api.dart:998):**

```dart
} on ClassicWrongCourseException {
  if (!retryWrongCourse) rethrow;
  appLog(
    'SIGAA grades: class mismatch; invalidating cache and retrying once',
  );
  final freshTarget = await _refreshedTarget(target);
  if (freshTarget == null) {
    rethrow; // Section missing from fresh listing → propagate original error
  }
  return _gradeReportForTarget(freshTarget, retryWrongCourse: false);
}
```

`_refreshedTarget` performs the cache invalidation and fresh fetch:

```dart
Future<_GradeTarget?> _refreshedTarget(_GradeTarget target) async {
  appLog('SIGAA grades: refreshing target for ${target.courseSectionId}');
  source.invalidateCache(coursesPath);
  final freshTargets = await _gradeTargetsFromListing();
  final freshTarget = freshTargets
      .where((t) => t.courseSectionId == target.courseSectionId)
      .firstOrNull;
  if (freshTarget == null) {
    appLog(
      'SIGAA grades: section ${target.courseSectionId} not found in fresh listing',
    );
    return null;
  }
  return freshTarget;
}
```

**Key properties (verified by C2 tests):**
- **Exactly one retry** — `retryWrongCourse: false` prevents infinite loop
- **Cache invalidation** — `source.invalidateCache(coursesPath)` before re-fetch
- **Fresh listing** — `_gradeTargetsFromListing()` re-fetches `turmas.jsf` with new ViewState
- **Section identity preserved** — Re-matches by `courseSectionId` in fresh listing
- **Missing section → rethrow** — If section absent from fresh listing, original `ClassicWrongCourseException` propagates

**Tests proving this:**
- `wrong-course grade response triggers cache invalidation + fresh listing (GET coursesPath twice, turmas POST twice)`
- `original courseSectionId reconstructed correctly (retried POST carries original idTurma)`
- `wrong-course retry happens at most once (two wrong-course grade reports -> no third POST / returns failure)`
- `missing section in fresh listing does not substitute another section (original wrong-course failure preserved)`
- `second wrong-course result fails rather than retrying indefinitely`

---

## 4. How Submenu Responses Are Validated Against Expected courseCode

**Implemented in `_submenu` (classic_api.dart:890) and callers:**

```dart
Future<Document> _submenu(
  Document course,
  String label, {
  String? expectedCourseCode,
}) async {
  return _post(
    parseSubmenu(course, label, origin),
    validateCourseSection: true,
    expectedCourseCode: expectedCourseCode,
  );
}
```

**Every submenu operation passes `expectedCourseCode`:**

| Operation | Label | Validation |
|-----------|-------|------------|
| `lessons()` | `'Principal'` | ✅ `expectedCourseCode` passed |
| `participants()` | `'Participantes'` | ✅ |
| `absences()` | `'Frequência'` | ✅ |
| `courseNews()` | `'Notícias'` | ✅ |
| `tasks()` | `'Tarefas'` | ✅ |
| `quizzes()` | `'Questionários'` | ✅ |
| `lessons()` toggle | `lessonListToggle` POST | ✅ (second POST also validated) |

**Validation logic in `_post` (classic_api.dart:1055):**
```dart
if (validateCourseSection) {
  final courseHeader = courseCodeLine(doc);
  final responseCode = courseHeader == null
      ? null
      : _courseCodeFromHeader(courseHeader);
  if (courseHeader == null ||
      (expectedCourseCode != null && responseCode != expectedCourseCode)) {
    throw const ClassicWrongCourseException(
      'response belongs to a different class',
    );
  }
}
if (expectedGradeCourseCode != null) {
  final reportHeader = cellText(doc.querySelector('#relatorio h3'));
  final reportCode = _courseCodeFromHeader(reportHeader);
  if (reportHeader.isEmpty || reportCode != expectedGradeCourseCode) {
    throw const ClassicWrongCourseException(
      'grade response belongs to a different class',
    );
  }
}
```

**Tests proving this:**
- `submenu response with mismatched courseCode is rejected (absences returns other course)`
- `expected courseCode is passed through submenu operations (participants/absences/courseNews/tasks/quizzes)`
- `lessons initial submenu rejects a mismatched courseCode`
- `lessons toggle POST receives expectedCourseCode (paged lesson fixture -> toggle response mismatched -> rejected)`

---

## 5. Distinction: Cross-Course Mismatches (Validated) vs Same-courseCode Sections (Not Distinguishable)

| Scenario | Response Validation | Result |
|----------|---------------------|--------|
| **Different `courseCode`** (e.g., MATH101 vs PHYS201) | `responseCode != expectedCourseCode` | ✅ **Rejected** — `ClassicWrongCourseException` thrown at class open, grade report, and every submenu |
| **Same `courseCode`, different `courseSectionId`** (e.g., MATH101 Section A vs MATH101 Section B) | `responseCode == expectedCourseCode` (both "MATH101") | ❌ **Not rejected** — validation passes; UI shows requested section's name with wrong section's data |

**Why same-courseCode cannot be distinguished:**
- SIGAA responses expose only `courseCode` via `#linkCodigoTurma` (or `#relatorio h3` for grades)
- No `courseSectionId` appears in any response HTML
- The client sends `courseSectionId` in POST `idTurma` parameter (verified), but cannot verify the response matches it

---

## 6. What Is Proven by Current Code and Tests

| Property | Status | Evidence |
|----------|--------|----------|
| JSF ViewState cache exclusion | **Proven** | `ClassicDataController.get()` detects and evicts/skips; `containsJsfViewState` tested |
| Retry obtains fresh listing | **Proven** | `invalidateCache(coursesPath)` + `_gradeTargetsFromListing()` in retry path; tests verify 2× GET/POST |
| Correct `courseSectionId` in POST | **Proven** | `jsfcljsParams(onclick)` overrides `idTurma` in form fields; test verifies retry POST carries original `idTurma` |
| Response belongs to requested **course** | **Proven** | `expectedCourseCode` validation at class open, grade report, all 6 submenu operations + lessons toggle |
| ViewState reuse pattern documented | **Proven** | Analysis shows shared `turmas.jsf` ViewState across sections; fixtures confirm single form |
| Per-subject failure isolation | **Proven** | `gradeComponents()` catches per subject; `gradeComponentFor()` retries single subject |
| `jsfState` failure classification | **Proven** | `classic_grade_recovery.dart` enum includes `jsfState`; classified from `ClassicFormatException` mentioning ViewState |
| Retries apply to `transient` + `jsfState` | **Proven** | `isRetryableFailureKind` returns true for both; `_refreshedTarget` used for both |
| Wrong-course retry bounded to exactly one attempt | **Proven** | Internal retry with `retryWrongCourse: false`; test `wrong-course retry happens at most once` |

---

## 7. What Remains a Hypothesis

| Hypothesis | Status | Notes |
|------------|--------|-------|
| Stale ViewState causes SIGAA to return wrong section | **Unproven** | Client-side fixes applied; server behavior unknown without real traffic capture |
| Reusing original `turmas.jsf` ViewState across section-opening POSTs causes contamination | **Unproven** | Client correctly submits `idTurma` per section; server state handling unverified |
| Opening one section changes server-side state affecting subsequent sections | **Unproven** | Transport requests serialized; server state changes unverified |
| Interleaving independent logical operations causes cross-section contamination | **Unproven** | Request serialization at transport level only; logical operations not atomic |
| Fetching fresh listing between sections changes outcome | **Unproven** | Retry logic does this; never tested in isolation against real SIGAA |
| Server-side ViewState coupling between attendance and grade workflows | **Unproven** | No evidence either way |

---

## Prominent Limitations

1. **Responses expose `courseCode`, not `courseSectionId`** — Two sections sharing the same `courseCode` remain indistinguishable by current response validation.

2. **C2 is NOT a complete solution to same-courseCode contamination** — It eliminates stale ViewState as a cause and validates cross-course mismatches, but cannot distinguish sections of the same course.

3. **Transport request serialization does not prove logical multi-request operation atomicity** — `_serializeRequests` serializes individual WebView calls (GET, POST, etc.), but a logical JSF operation (GET listing → POST form → POST submenu) spans multiple calls that can interleave with other operations.

4. **Server-side ViewState coupling between attendance and grade workflows remains unproven** — No evidence that opening a class for attendance affects the grade report ViewState, or vice versa.

5. **GradeComponents initially reuses the single `turmas.jsf` ViewState across section-opening POSTs** — Verified at HEAD: `_gradeTargetsFromListing()` fetches `turmas.jsf` once; all targets inherit the same ViewState from the single shared form. Each section's page response provides a fresh ViewState for subsequent submenu operations, but the initial POST for every section uses the identical ViewState from the single `turmas.jsf` form.

---

## Test Baseline

- **Full suite**: 470 passing tests (committed at HEAD 6a558dc)
- **Targeted C2 tests**: 50 regression tests covering cache hardening, wrong-course recovery, submenu validation, per-subject isolation, retry behavior, and grade recovery classification
- Only the current clean baseline is authoritative.

---

## Source Document Claims Contradicted by Committed Code

| Source Document | Claim | Committed Code Reality |
|-----------------|-------|------------------------|
| `CROSS_SUBJECT_DATA_CONTAMINATION_ANALYSIS.md` | "Retry logic reuses cache" | **False** — `_gradeReportForTarget` calls `source.invalidateCache(coursesPath)` before retry |
| `CROSS_SUBJECT_DATA_CONTAMINATION_ANALYSIS.md` | "Submenu validation gap: no expectedCourseCode" | **False** — All 6 submenu operations + lessons toggle pass `expectedCourseCode` |
| `CROSS_SUBJECT_DATA_CONTAMINATION_ANALYSIS.md` | "Only 4 failure kinds (transient, sessionExpired, wrongCourse, format)" | **False** — `ClassicGradeFailureKind` has 6 values: `transient`, `sessionExpired`, `wrongCourse`, `format`, `jsfState`, `unknown` |
| `VIEWSTATE_REUSE_INVESTIGATION.md` / Audit Report | "No test covers same-courseCode contamination" | **True** — Still no such test; would require unproven server assumption |
| `docs/sigaa-recovery-contract.md` | "transient only" for retries | **False** — Retries apply to `transient` AND `jsfState` |
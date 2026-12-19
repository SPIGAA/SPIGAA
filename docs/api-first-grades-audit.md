# API-first grades — audit, identity gate, and scraper scheduling

**Date:** 2026-12-18
**Scope:** Meu IFSC REST `/v1/notas` as an optional fast provisional source;
classic SIGAA Web stays authoritative and verifies/completes grades.

## Phase 1 — Current production flow (audit)

### End-to-end grades path

1. **Trigger / coordination** — `AppState.ensureGradesLoaded()` and
   `AppState.refreshGrades()` (`lib/state/app_state.dart`) call `_loadGrades()`.
   `_loadGrades()` increments `_gradesRequest`, captures `_gradesEpoch`, marks
   `gradesLoading`, and starts `_runGradesLoad(request, epoch)`. Only one load is
   joined via `_gradesInFlight`; a forced refresh supersedes the previous logical
   operation.
2. **Parallel REST request** — `_runGradesLoad()` starts
   `ApiClient.getGrades(studentId)` (`GET /v1/notas/{idDiscente}`) immediately,
   alongside classic listing/scraping. REST records are processed separately
   from classic state.
3. **Classic listing** — `_runGradesLoad()` creates `ClassicApi` via
   `createClassicApi()` and calls `gradeComponents(...)`.
   `ClassicApi.gradeComponents()`:
   - `courseSections()` → `GET /sigaa/portais/discente/discente.jsf` (portal),
   - `_gradeTargetsFromListing()` → `GET /sigaa/portais/discente/turmas.jsf`
     (current-semester targets with `idTurma`, course code, description, JSF
     open form),
   - checks every portal section exists in the listing, resolves the scrape
     order through the optional `prioritizeSections` callback, then scrapes all
     targets sequentially.
4. **Per-subject scraping** — `_gradeReportForTarget()` POSTs the class open form
   with `validateCourseSection` and `expectedCourseCode`, finds the `Ver Notas`
   submenu (`parseSubmenu`), POSTs the report with `expectedGradeCourseCode`, and
   parses with `parseCourseGrades(...)`. `ClassicWrongCourseException` invalidates
   the listing and retries that subject once with a fresh listing; remaining
   wrong-course failures propagate to the per-subject failure path.
5. **State updates** — `onGradeLoaded(courseSectionId, grade)` writes the grade
   into `_gradeSubjects` keyed by `courseSectionId` (SIGAA `idTurma`) and updates
   `grades` incrementally. `onSubjectFailed` records the failure without
   discarding a previously visible grade. `onSubjectEmpty` clears provisional
   data when classic confirms there is no report. `onProgress` / `onRetryEvent`
   update loading progress and retry state.
6. **UI** — `GradesScreen` combines `gradeSubjects` (successful + failed) with
   `grades`, renders `PeriodCard` from `state.grades`, and `SubjectCard` /
   `GradeFailureCard` per subject. Provenance is visible (`GradeSource`.
   `apiProvisional` vs `GradeSource.sigaaClassic`). Subject identity/matching is
   by `courseSectionId`; display name is presentation only.
7. **Guards / recovery** — `_isCurrentGradesOp(request, epoch)` is checked before
   every write and is passed as `isStale` to classic retries. Logout/relink bump
   `_gradesEpoch` and invalidate in-flight operations; recovery resumes only
   failed subjects when their `CourseSection` is known. REST completions are
   also rejected when the `ApiClient` instance or session epoch no longer
   matches.

### REST grades endpoint status before API-first work

- `ApiClient` exposed profile, enrollments, and schedule only; it had no
  `getGrades` method.
- `GradeComponent.fromJson` already understood `/v1/notas` fields
  (`componenteDescricao`, `media`, `resultadoFinal`, `ano`, `periodo`,
  `notasUnidade`), but production did not call the endpoint.
- `test/app_state_grades_test.dart` asserted `/v1/notas/` was never requested;
  that obsolete assertion was replaced with a request assertion.
- Diagnostic tools under `tool/` inspect REST grades but do not feed app state.

### Identity / validation observations

- REST `/v1/notas/{idDiscente}` payload exposes `idMatriculaComponente`,
  `componenteDescricao`, `media`, `notasUnidade`, `ano`, `periodo`; production
  payloads do **not** expose SIGAA's `idTurma`/`courseSectionId`.
- `/v1/matriculas` exposes `matricula`, `idDiscente`, `curso`, `ano`, `periodo`,
  with no component/section mapping.
- `/v1/horarios/{idDiscente}` exposes schedule display data only, with no
  section or enrollment-component identifiers.
- SIGAA subject identity is the hidden `idTurma` input parsed by
  `portal_parser.dart`; classic wrong-course validation remains mandatory and
  checks the course code from `#linkCodigoTurma` / report header, which does not
  distinguish two sections sharing a course code.
- No fixtures, persisted cache, history, or local backend schema establish a
  relation between `idMatriculaComponente` and `idTurma`.

## Phase 2 — Strict display identity gate (fail-closed)

No app-available field or endpoint proves that `idMatriculaComponente` resolves
to a SIGAA `idTurma`. Matching by display name, course code, year, or term is
forbidden for identity and would risk cross-section leakage because distinct
sections can share names/codes. See
`docs/api-first-grades-slice0-feasibility.md`.

The display gate in `lib/domain/grade_identity.dart` remains strict:

- `RestGradeRecord` (`lib/core/models/rest_grades.dart`) keeps
  `idMatriculaComponente` opaque and only accepts an explicit exact section id
  when a payload publishes `idTurma` or `courseSectionId`.
- `mapRestGradesToSections` only attaches a record when that explicit id exists
  uniquely in the current SIGAA section list and only one record claims it.
  Unknown, duplicate, or absent ids stay unmapped; matching never inspects
  description, code, year, or term.
- Canonical subject rows (`GradeSource.apiProvisional` inside
  `GradeSubjectState`) come **only** from this exact mapping. Records with no
  useful grade values are not published as "no grades".
- Candidate-only provisional display is handled outside canonical subject
  identity by the separate `ProvisionalGradeAssociation` presentation bridge
  (Phase 4). Candidate section ids never enter `GradeSubjectState`,
  `grade_identity.dart`, verified calculations, history, notifications, or
  persistence.

## Phase 3 — Separate candidate-based classic scraper scheduling

### Why the earlier API-first implementation had no practical effect

Earlier, `prioritizeClassicSections` only looked at
`mapped.bySectionId[courseSectionId]`. Because live `/v1/notas` records carry no
`idTurma`/`courseSectionId`, the exact mapping is always empty for production
payloads, so every section fell into the same original-order bucket. The REST
request ran, but it could not reorder classic scraping and could not show
provisional grades: functionally it produced the same visible result as before
API-first work. That is why a request-only or exact-mapping-only implementation
is insufficient.

The scheduling concern is now deliberately separate from identity:

- `lib/core/models/grade_scrape_priority.dart` defines `GradeScrapeSection`
  (current SIGAA section id plus scheduling metadata: description, course code,
  parsed year/term) and `GradeScrapePriorityHint` (`record`,
  `candidateSectionIds`, `needsPriority`). Its documentation states that these
  are scheduling signals only, never identity.
- `lib/domain/grade_scrape_priority.dart` implements:
  - `normalizeGradeDescription` — delegates to the shared Unicode-aware
    `normalizeGradeSubjectName` (NFKD, case folding, accent removal,
    punctuation/symbol-to-space, whitespace collapse);
  - `matchRestGradesToScrapeCandidates` — for each REST record returns every
    current section whose normalized description matches and whose academic
    year/term is compatible. When either side lacks period metadata, period does
    not exclude the description match; when both sides publish year/term, they
    must match. `/v1/notas` does not publish a course code, so code is not used.
    Empty/unmatched descriptions yield no candidates.
  - `prioritizeClassicSections` — prioritizes sections associated with an
    incomplete/missing REST record: exact-mapped records that still need
    classic verification, plus every candidate id of any incomplete REST record
    hint. Apparently complete REST records stay lower priority but classic still
    scrapes/verifies **every** section eventually. A section with no REST record
    at all is not treated as missing a grade and stays in normal order.
- `RestGradeAvailability` (`lib/core/models/rest_grades.dart`) classifies record
  usefulness: `none` (no summary/unit/assessment value), `partial` (some values,
  including `media == null` with unit/assessment grades or an average without
  unit grades), and `apparentlyComplete` (summary plus at least one unit or
  assessment grade). A failed HTTP/parse/auth response produces no records at
  all (`null` upstream), is never converted to empty grade rows, and leaves
  classic order unchanged.

### Ambiguous candidate matches

Matching returns **all** matching sections; it never arbitrarily picks one.
Ambiguous candidates (for example two sections named "Synthetic Course A") are
all moved ahead of unrelated sections for scraping, and all are scraped with
classic validation. Candidate hints never create canonical
`GradeSource.apiProvisional` rows and never attach REST grades to verified
subject identity. Scrape hints prioritize all candidates; the stricter display
resolver below requires uniqueness on both sides. Exact identity mapping remains
the only path into canonical subject state.

### Production integration

`AppState._runGradesLoad` (`lib/state/app_state.dart`):

1. Starts `_fetchRestGradeRecords` immediately in parallel with classic.
2. Provides `ClassicApi.gradeComponents(prioritizeSections: ...)`. Once classic
   has the SIGAA listing, the callback maps exact display grades and publishes
   candidate-only provisional associations if REST is already available,
   computes candidate hints for every REST record, and calls
   `prioritizeClassicSections`. It never waits unboundedly on REST: if REST has
   not arrived (or failed), sections keep their normal order and classic
   proceeds; if REST later arrives, exact-mapped usable records and
   candidate-only associations can still publish provisionally. This is the
   bounded fallback.
3. Classic scrapes prioritized sections first, then all remaining sections
   sequentially. `onGradeLoaded` writes `GradeSource.sigaaClassic`, superseding
   any exact-mapped provisional row and removing a candidate-only association
   for that section; authoritative classic empty reports clear provisional
   rows/associations.
4. Existing request/epoch/session identity checks, wrong-course validation with
   one-shot fresh-listing retry, per-subject failure isolation, and recovery
   remain unchanged. REST failures log only safe type names.

`ClassicApi._scrapeSectionFor` derives scheduling metadata from the listing
target (`parsePeriodText` from `grades_parser.dart`) before invoking the
prioritizer. The prioritizer only reorders targets and never mutates section
identity or grade state.

### Before/after scraping-order evidence (production-shaped payload)

Fixtures: `portal_two_courses.html` / `turmas_two_current.html` with sections
`fixture-section-a` ("Synthetic Course A") and `fixture-section-b` ("Synthetic
Course B"), period `2026.2`.

- **Before:** classic opens portal order `[fixture-section-a, fixture-section-b]`.
- **Production-shaped `/v1/notas` record (no `idTurma`/`courseSectionId`):**
  `{componenteDescricao: "Synthetic Course B", media: null, ano: 2026,
  periodo: 2, notasUnidade: []}`. Its availability is `none`, its candidate is
  `fixture-section-b`, and classic now opens `[fixture-section-b,
  fixture-section-a]`. The empty record publishes no provisional row; both final
  grades come from classic SIGAA with classic averages 3 and 7.
- **Apparently complete record for B** (`media: 9`, one unit grade 9): does
  **not** receive missing-grade priority, so order stays `[fixture-section-a,
  fixture-section-b]`; both sections are still scraped. Before classic finishes,
  B may show as an unverified candidate-only "Provisória · API" card; the final
  classic card (average 7) always supersedes it, never REST 9.
- **Ambiguous match:** two sections sharing "Synthetic Course A" both move
  ahead of unrelated B (`[fixture-section-a, fixture-section-c,
  fixture-section-b]`), with no provisional grade attached to either.
- **Unmatched record:** "Unrelated Course" leaves order `[fixture-section-a,
  fixture-section-b]`.
- **Timeout, HTTP 500, and invalid JSON:** all fall back to normal order
  `[fixture-section-a, fixture-section-b]`, with classic grades and no
  `gradesError`.

### Deterministic offline coverage

`test/api_first_grades_test.dart`, `test/grade_provisional_test.dart` and
`test/rest_grades_mapping_test.dart` cover: `/v1/notas` request in production
load; production-shaped no-id candidate priority; apparently-complete non-priority;
ambiguous all-candidate priority; unmatched order preservation; partial
(`media == null` plus unit grade) priority; timeout/HTTP/parse failure fallback;
every section scraped eventually; exact-mapped provisional superseded by classic;
candidate-only provisional display (normalization, uniqueness, period
compatibility, one-to-one matching, explicit-id exclusion, empty-grade
exclusion, classic replacement/empty/failure and session invalidation); period
mismatch/missing metadata; and existing session/logout/epoch/wrong-course guards
in the surrounding suites. All tests use synthetic fixtures and `MockClient`;
none call live Meu IFSC or SIGAA.

## Validation (2026-12-19)

- `flutter analyze` — clean.
- `(cd tool && dart analyze .)` — clean.
- Focused suites — `grade_provisional` (15), `rest_grades_mapping` (10),
  `api_first_grades` (25), `grades_screen` (16) all passed.
- Full `flutter test` — 636 passed, 2 failed in `test/services_test.dart`
  (`AuthService.login failure reporting ... -> badCredentials`). Those failures
  are from pre-existing unrelated `lib/data/auth_service.dart` changes in the
  dirty working tree, not from provisional grades.
- `git diff --check` — clean.

## Remaining blocker for exact identity

Production `/v1/notas` still publishes no explicit `idTurma` or
`courseSectionId`. Candidate scheduling is therefore unblocked and changes
classic scrape order in production-shaped payloads. **Exact display identity
remains blocked/fail-closed for current production payloads**: without exact
identity, canonical `GradeSubjectState` identity, verified averages, history,
notifications and persistence accept no REST record. Candidate name matches never
enter that state; they may only appear through the separate presentation-only
`ProvisionalGradeAssociation` bridge, explicitly labelled "Provisória · API"
and "Não confirmada pelo SIGAA", and are always replaced by authoritative classic
SIGAA results. Do not promote candidate matching into identity by description,
course code, year, or term. If the backend later publishes an explicit exact
section id, the existing gate will publish canonical provisional rows and
prioritize exact matches while classic still verifies them.

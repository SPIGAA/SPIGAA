# API-first grades — Slice 0 identity feasibility verdict

**Status:** exact display identity remains blocked; scraper scheduling and a
separately provenanced, presentation-only provisional display are unblocked via
a conservative candidate mechanism. REST `/v1/notas` records remain `unmapped`
in the strict identity gate; no candidate association is promoted to verified
`courseSectionId` identity.

## Question

Can the REST grades payload field `idMatriculaComponente` be mapped to SIGAA Web's
`courseSectionId` (`idTurma`) with data available inside the app, without matching by course
description?

## Evidence

1. **The two identifiers come from different systems and different endpoints.**
   - REST `/v1/notas/{idDiscente}` payloads expose `idMatriculaComponente` together with
     `componenteDescricao`, `media`, `ano`, `periodo`, and `notasUnidade`
     (`docs/authentication-and-api.md:29`; `lib/core/models/grades.dart`). They do not
     expose SIGAA's `idTurma`/`courseSectionId`.
   - SIGAA Web's subject identity is read from the hidden `idTurma` form input on the portal and
     class-listing pages (`lib/data/classic/portal_parser.dart`,
     `lib/data/classic/classic_api.dart`). It is the sole grade-subject identity used by the
     app (`AGENTS.md`, `docs/recovery-contract.md`).
2. **Other app-available Meu IFSC endpoints do not bridge the identifiers.**
   - `/v1/matriculas` returns enrollment fields `matricula`, `idDiscente`, `curso`, `ano`, and
     `periodo` (`lib/core/models/user.dart`), not course-section components or either
     identifier pair.
   - `/v1/horarios/{idDiscente}` returns display schedule data only (`nomeDisciplina`, `ativo`,
     `local`, `inicio`, `fim`, `ordem`; `lib/core/models/schedule.dart`), with no
     `idTurma` or `idMatriculaComponente`.
3. **No existing fixture, cached data, or diagnostic output establishes a mapping.**
   - There are no `/v1/notas` JSON fixtures, and tools only inspect aggregate fields such as
     component and media counts (`tool/grades_dump.dart`, `tool/grades_probe.dart`).
   - The app has no persistent academic-grade cache. Classic HTML responses containing
     `javax.faces.ViewState` are never cached (`docs/cross-subject-contamination-audit.md`).
4. **Course-code validation cannot prove section identity.**
   - Classic validation checks the course code exposed by `#linkCodigoTurma` or `#relatorio h3`
     (`lib/data/classic/classic_api.dart`,
     `docs/cross-subject-contamination-audit.md`). Two sections of the same course can share
     that code, which is why `expectedCourseCode` alone cannot establish an exact section match.
   - Matching by `componenteDescricao`/display name is explicitly forbidden for identity and
     unsafe because distinct sections can share names.
5. **Production now calls `/v1/notas` as an accelerating source.**
   - Displayed grades still come from SIGAA Web (`AGENTS.md`), but
     `test/app_state_grades_test.dart` now asserts that a production grades load requests
     `/v1/notas/` once, and `test/api_first_grades_test.dart` specifies fallback/authority.

## Verdict

**Display identity remains unverifiable / blocked.** No app-available evidence proves that
`idMatriculaComponente` equals, or can be deterministically resolved to, SIGAA's
`courseSectionId` (`idTurma`). Therefore:

- Every REST grade record without an explicit `idTurma`/`courseSectionId` stays
  `mappingStatus: unmapped` in `grade_identity.dart`; it must never enter canonical
  `GradeSubjectState` identity, verified averages, coverage, history, or persistence.
- A record may appear only through the separate presentation-only
  `ProvisionalGradeAssociation` bridge, under a uniquely matching section, while
  visibly labelled as unverified API data. That association is never identity.
- Classic SIGAA Web remains the sole source of verified/confirmed grades and replaces
  every provisional presentation on success (including an authoritative empty result).

## Reassessment (2026-12-18)

A second pass checked every app-visible endpoint, fixture, history entry, tool,
and available public schema for a deterministic mapping and found none:

- `/v1/notas/{idDiscente}` still exposes `idMatriculaComponente` but no
  `idTurma`/`courseSectionId`; `/v1/matriculas` and `/v1/horarios/{idDiscente}`
  expose no enrollment-component-to-section relation.
- No local backend repository or `/v3/api-docs` schema is available (the public
  docs probe returns 401), and no fixture/history contains both identifiers for
  the same exact section.
- Equality between `idMatriculaComponente` and `idTurma` is unproven; display
  name/code/year/term matching remains forbidden for identity.

The blocker is unchanged for exact identity: `lib/domain/grade_identity.dart`
accepts only an explicit `idTurma`/`courseSectionId` field on the REST record
when that id exists uniquely in the current SIGAA section list, and never
matches by metadata. Records lacking that field remain unmapped there and never
enter canonical subject-scoped state. A later presentation layer may show them
only as candidate-only provisional UI backed by a separate association model
(see below); it cannot verify or persist identity.

## Scheduling is separate and unblocked

Because the earlier implementation only prioritized exact-mapped records, it had
no practical effect on production payloads. A separate candidate mechanism now
exists solely to order classic scraping:

- `lib/domain/grade_scrape_priority.dart` matches REST descriptions (normalized)
  plus compatible academic year/term against current SIGAA sections, returning
  every candidate; course code is not used because `/v1/notas` does not publish
  it.
- `lib/domain/grade_identity.dart` is unchanged in strictness: candidate hints
  never create canonical `apiProvisional` rows and never attach REST grades to a
  section's verified identity.
- Ambiguous matches prioritize all candidates and remain unverified until classic
  scraping; apparently complete REST records stay lower priority; unmatched
  records and failed REST responses do not alter order; sections with no REST
  record are not treated as missing grades.
- Production-shaped records without `idTurma` observably reorder classic
  scraping (for example section B before A when B's REST record is missing
  grades), as documented and tested in `docs/api-first-grades-audit.md`.

## Candidate-only provisional display

A separate presentation bridge (`lib/domain/grade_provisional.dart`) can show
usable REST grades while classic SIGAA loads without changing the identity gate:

- Normalization (`lib/domain/grade_subject_name.dart`) applies Unicode NFKD,
  case folding, accent stripping, punctuation/symbol-to-space, and whitespace
  normalization. Only exact normalized-name equality is accepted.
- The year/term must be compatible whenever both sides publish that dimension.
  Both REST and classic candidates must be unique, and matching is one-to-one
  across the complete lists. Grades, assessment values, order, course codes,
  identifier resemblance, and fuzzy similarity never affect the result.
- Records with an explicit section id are owned exclusively by
  `grade_identity.dart`; they never fall back to name candidates. Empty grade
  records and duplicate provenance/classic ids are not displayed.
- A `ProvisionalGradeAssociation` carries REST record id, candidate section id,
  both descriptions, period, record data, and `apiUnverified` status separately
  from `GradeSubjectState`. It is session-scoped in memory, never persisted,
  and has no cache or migration.
- Classic success/authoritative empty removes the association; classic failure
  retains it and exposes the failure. The UI labels it "Provisória · API" /
  "Provisional · API" and states SIGAA has not confirmed it.

## What would unblock the exact identity gate

The list below remains the concrete unblock requirement for canonical verified
identity; the production code already honors it if such an explicit field is
present.

An authoritative, offline-testable source must expose both identifiers for the same exact
section — for example, a `/v1/notas` field carrying SIGAA's `idTurma`/`courseSectionId`, a
documented mapping endpoint, or a captured response where the same record shows both identifiers
with no name-based inference. That evidence must be documented and covered by deterministic
fixtures before any candidate mapping is promoted to `verified`.

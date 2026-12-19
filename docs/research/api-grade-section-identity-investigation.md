# REST grade identity mapping investigation: `idMatriculaComponente` vs `courseSectionId`

**Date:** 2026-12-18
**Branch:** `api-first-polling` (HEAD `4edcb37a921aa0326053d2ccb81ac86d7801d0f9`)
**Scope:** Read-only investigation. No production code, tests, fixtures, API clients, or parser behavior were changed.

## 1. Executive conclusion

**Conclusion: C — no reliable, exact mapping is exposed by the currently available REST endpoints, classic SIGAA flow, or official-app artifacts.**

- **Verified:** REST `/v1/notas/{idDiscente}` exposes `idMatriculaComponente`, but no `idTurma`, `courseSectionId`, course code, or other section identifier. `/v1/matriculas` and `/v1/horarios/{idDiscente}` expose no component-to-section relationship either.
- **Verified:** Classic SIGAA subject identity is `courseSectionId`, taken from SIGAA's hidden `idTurma` input in the portal/class-listing forms. Classic grade reports themselves do not expose `idMatriculaComponente` or another REST enrollment-component identifier.
- **Verified:** The decompiled official Meu IFSC Android app consumes the same three `/v1` endpoints and displays REST grades directly. It performs no additional request or transformation that maps `idMatriculaComponente` to a SIGAA `idTurma` / `courseSectionId`.
- **Observed (live read-only probe, 2026-12-18):** A current `/v1/notas/{idDiscente}` response contained no section identifier; current REST component IDs had **zero intersection** with the 11 classic `courseSectionId` values in the saved export. This is one snapshot, not proof that equality is impossible in every backend state, but it rules out direct equality as a usable assumption here.
- **Observed (live read-only probe):** `/v3/api-docs`, `/actuator/mappings`, and `/swagger-ui.html` returned **HTTP 404** when authenticated (they returned 401 without auth). No official schema/documentation endpoint is exposed by the inspected hosts.
- **Hypothesis:** The backend may internally associate enrollment-component rows with SIGAA sections, but that relationship is not visible to the app in any checked response or endpoint.

The existing strict identity gate must remain unchanged: do not treat `idMatriculaComponente` as `courseSectionId`, and do not promote description, period, ordering, or grade agreement into identity evidence.

## 2. Identifier definitions and origins

| Identifier | Origin | Meaning | Exact section evidence? |
|---|---|---|---|
| `idMatriculaComponente` | REST `GET /v1/notas/{idDiscente}` | Identifier of a REST enrollment-component/grade record for a student. Opaque; the backend assigns it. | **No.** Appears only as an opaque record key. |
| `idDiscente` | REST `/v1/matriculas` (also path parameter for `/v1/notas` and `/v1/horarios`) | Student identifier used to query the student's data. | No. Identifies the student, not a section. |
| `matricula` | REST `/v1/matriculas` | Student enrollment number. | No. |
| `idNotaUnidade`, `idAvaliacao` | REST `/v1/notas/{idDiscente}` nested unit/assessment objects | Identifiers for a REST grade unit and an assessment row. | No. They identify grade rows, not a SIGAA section. |
| `courseSectionId` | Classic SIGAA hidden input `idTurma` | SIGAA class-section identity used by SPIGAA's classic model and grade callback. | Yes — authoritative classic identity. |
| Course code | Classic SIGAA validation metadata (`#linkCodigoTurma` / report heading) | Course/catalog code used for wrong-course validation. | No. Multiple sections can share a course code. |
| `componenteDescricao` | REST `/v1/notas/{idDiscente}` | Display name of the component. | No. Display metadata only; not an identity key. |

### Classic SIGAA path

- The portal/course listing parses the hidden `idTurma` value from each `form_acessarTurmaVirtual` form into `CourseSection.courseSectionId` (`lib/data/classic/portal_parser.dart:15-39`, `lib/core/models/classic.dart:17-34`).
- The classic target carries `courseSectionId`, course code, description, and the JSF form (`lib/data/classic/classic_api.dart:1128-1152`). JSF submit parameters are merged so the hidden `idTurma` reaches the class-opening request (`lib/data/classic/jsf.dart:45-65`).
- The class-open and grade-report responses are validated by **course code**, not by an independent section identifier returned by the grade report (`lib/data/classic/classic_api.dart:1178-1255`). The grade parser has no field for a REST component ID (`lib/data/classic/grades_parser.dart`).
- Existing fixtures demonstrate why names cannot bridge the gap: distinct sections can share a description while having distinct `idTurma` values, and the fake class-open route selects by `idTurma` while the report itself has no subject identifier (`test/classic_fixtures.dart:97-160`).

### REST path and current model

- `RestGradeRecord` parses `idMatriculaComponente` separately and only accepts an explicitly published `idTurma` or `courseSectionId` as exact section evidence (`lib/core/models/rest_grades.dart:31-55`).
- `mapRestGradesToSections` accepts only a resolved explicit ID that exists uniquely in the current SIGAA section list; records without one stay unmapped (`lib/domain/grade_identity.dart:38-84`).
- Description/period candidate matching exists only for ordering classic scraping priority, never for attaching grades (`lib/domain/grade_scrape_priority.dart`; `docs/api-first-grades-slice0-feasibility.md:80-98`).

## 3. Endpoints, code paths, and artifacts inspected

### REST API contract and live probes

Inspected `lib/data/api_client.dart`, `lib/core/models/rest_grades.dart`, `lib/core/models/grades.dart`, `lib/core/models/schedule.dart`, `lib/core/models/user.dart`, `lib/data/auth_service.dart`, `docs/authentication-and-api.md`, `tool/api_probe.dart`, `tool/grades_diagnostic.dart`, `tool/photo_probe.dart`, and existing sanitized diagnostics under `/tmp/spigaa-grades-diagnostic-GRWSBJ/`.

Live read-only GET-only probes were performed with locally supplied environment credentials, using authenticated requests to:

- `GET /v1/matriculas`
- `GET /v1/notas/{idDiscente}`
- `GET /v1/horarios/{idDiscente}`
- `GET /v3/api-docs`
- `GET /actuator/mappings`
- `GET /swagger-ui.html`

The probe printed only structural metadata (key paths/types and counts), not values, IDs, personal data, tokens, cookies, or credentials. Response key inventory:

- **`/v1/matriculas`** (top-level array):
  - `matriculas[].ano`, `.curso`, `.idDiscente`, `.matricula`, `.periodo`
  - No component or section identifier.
- **`/v1/notas/{idDiscente}`** (top-level array):
  - `notas[].ano`, `.componenteDescricao`, `.idMatriculaComponente`, `.media`, `.periodo`
  - `notas[].notasUnidade[]`: `.idNotaUnidade`, `.nota`, `.avaliacaoUnidades[]`
  - `notas[].notasUnidade[].avaliacaoUnidades[]`: `.abreviacao`, `.denominacao`, `.idAvaliacao`, `.nota`, `.peso`
  - **No** `idTurma`, `courseSectionId`, course code, turma, section, or equivalent field.
- **`/v1/horarios/{idDiscente}`** (top-level array):
  - `horarios[].dia`, `.diaExtenso`, `.horariosDisciplinas[]`
  - `horarios[].horariosDisciplinas[]`: `.ativo`, `.fim`, `.inicio`, `.local`, `.nomeDisciplina`, `.ordem`
  - No component or section identifier.
- **`/v3/api-docs`**, **`/actuator/mappings`**, **`/swagger-ui.html`**: HTTP 404 when authenticated; no OpenAPI/Swagger schema was available. Earlier unauthenticated checks returned 401. No local OpenAPI/Swagger artifact was found in the repository or workspace.

### Existing diagnostic artifacts

The available files under `/tmp/spigaa-grades-diagnostic-GRWSBJ/` were verified to exist:

- `grades-2026-12-18T11-28-24-130879.json` (sanitized REST diagnostic, intentionally pseudonymizes `idMatriculaComponente` and omits unknown raw keys).
- `classic-grades-after-parser-fix.json` (11 successful classic subjects).
- The diagnostic script copies selected known fields only and does not retain raw `idMatriculaComponente` values, so it cannot prove equality or non-equality by itself.

A separate live GET-only comparison against the saved classic export observed:

- 10 REST grade records in the current live response (the saved diagnostic had 11 records; this is a live-state observation, not a production assumption), 10 distinct `idMatriculaComponente` values.
- 11 distinct classic `courseSectionId` values in the saved export.
- Exact string intersection between live REST component IDs and classic section IDs: **0**.
- Unique normalized-description + period candidate pairs: 8; pairs whose IDs were numerically equal: **0**.
- No raw identifiers or personal values were printed or retained in the report.

### Official Meu IFSC APK and research artifacts

Workspace research artifacts exist **outside the repository** at `/home/luizfern12/Dev-Projects/meuifsc-decomp/`:

- `meuifsc.apk`
- `API_ENDPOINTS.md` (full endpoint/data-model analysis)
- `decompiled/sources/...` (JADX output)

Inspected evidence:

- `API_ENDPOINTS.md` lists only these SIGAA-host endpoints for the decompiled app: `GET /v1/horarios/{idDiscente}`, `GET /v1/matriculas/`, and `GET /v1/notas/{idDiscente}` (plus auth-host `/user` and `/logoutapp` and third-party SDK endpoints). No mapping/reference endpoint is present.
- `R0/d.java` defines only those three SIGAA `@GET` paths.
- `C1/a.java` fetches/caches schedule and grade responses in local SQLite; grades are read from `nota_matricula` ordered by `componente_descricao` and are keyed by the REST `id` field, not by a SIGAA section ID.
- `L0/c.java` models the grade response as `id`, `id_discente`, `componente_descricao`, `media`, `ano`, `periodo`, `notas_unidade_json`, `expire_at`; this decompiled app version does not contain a SIGAA section/turma mapping or even an explicit `idMatriculaComponente` field.
- `P0/b.java` loads the grade fragment from the local repository; no SIGAA WebView/class-scrape path is invoked for grades in the decompiled app.
- The official app displays REST grades directly as its own grade list; that behavior does not establish any mapping to SIGAA `courseSectionId`.

## 4. Evidence supporting conclusion C

### Verified facts

1. Every checked REST endpoint and every key in the live `/v1` responses lacks a SIGAA section identifier or deterministic mapping field.
2. Classic `courseSectionId` comes from hidden `idTurma` in SIGAA forms; classic grade content and fixtures contain no REST `idMatriculaComponente` field.
3. The official decompiled app uses only `/v1/notas`, `/v1/matriculas`, and `/v1/horarios` for academic data and does not perform a mapping request; it displays REST data directly.
4. The project’s strict gate accepts only explicit `idTurma`/`courseSectionId`; production REST payloads therefore remain unmapped.
5. No authenticated OpenAPI/Swagger/actuator schema was available on the inspected hosts (404 authenticated), and no authoritative schema artifact exists in the repository.

### Observations

- In the live snapshot, direct ID equality was absent (0 intersection; 0 equal IDs among unique description candidates), though description matching is not identity evidence.
- The live `/v1/notas` response had 10 records at probe time versus 11 in the earlier stored diagnostic; this may reflect backend state changes and is not used to infer identity.
- Earlier exploratory comparison found 9 unique description candidates and 2 unmatched descriptions; grade/assessment agreement is strong but does not prove section identity.

### Hypotheses and ruled-out candidates

- **Possible internal backend join:** the backend may encode a relation internally, but it is not exposed to the client.
- **Ruled out as identity sources:** `componenteDescricao`, course code, academic period (`ano`/`periodo`), enrollment period metadata, record ordering, equal record counts, grade/unit/assessment equality, and numeric resemblance of `idMatriculaComponente` to `idTurma`.
- **Not disproven universally:** direct equality across all possible records/periods cannot be proven impossible from one live snapshot; it is simply unsupported and empirically absent in the observed sample.

## 5. Remaining unknowns

- Whether a future or different Meu IFSC backend response adds an explicit section/turma field, or whether an undocumented authenticated endpoint exists outside the checked paths.
- Whether the official app’s currently shipped version differs from the decompiled artifact; the inspected APK/decompilation is the available version in the workspace.
- Whether raw classic HTML contains an unparsed server-provided bridge field; current parser code, fixtures, and available artifacts show none, and raw HTML is not retained.
- Live backend behavior may vary by period/student; no assumptions should be made about ID format stability or cross-period validity.

## 6. Recommended next step for SPIGAA

1. **Keep the strict identity gate unchanged.** Do not attach REST grades by `idMatriculaComponente`, description, period, ordering, or matching values. Continue authoritative classic SIGAA scraping and use description/period candidates only for scrape ordering.
2. **Ask the backend/API owner for an explicit relationship** — for example, an `idTurma`/`courseSectionId` field on each `/v1/notas/{idDiscente}` record, or a documented authenticated lookup endpoint that returns both identifiers for the same exact enrollment component. No such endpoint exists in the inspected app/API surface.
3. **When backend support exists, validate with a GET-only probe and sanitized fixture** containing both identifiers for the same exact record. Then add a deterministic resolver rule only if the resolved section exists uniquely in the current classic section list, preserving wrong-course validation and per-subject isolation.
4. **Do not promote candidate matching** from `grade_scrape_priority.dart` to
   verified identity or canonical subject state. Description/period matching
   may only drive scrape ordering or the separate, always-unverified
   provisional presentation bridge (`lib/domain/grade_provisional.dart`); it
   must never populate `GradeSource.apiProvisional` canonical rows, verified
   averages, history, notifications, or persistence.

This investigation did not modify production code, tests, fixtures, API clients, or parser behavior, and did not commit anything.

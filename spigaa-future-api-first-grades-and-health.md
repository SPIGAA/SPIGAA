# SPIGAA — Future: API-first Grades and Service Health

> **Status:** deferred. Keep this as a follow-up after the current de-slop work; do not expand the current scope to include it.

## 1. API-first grades

Use `GET /v1/notas/{idDiscente}` as a fast initial source of grade data, **not as the source of truth**. The classic SIGAA Web scraper remains responsible for completing and confirming the academic data.

Proposed flow:

1. Fetch the REST grades endpoint and cache the records that it returns.
2. Determine coverage per course/section. A missing record, `media: null`, empty `notasUnidade`, or otherwise incomplete data must not be treated as proof that the student has no grades.
3. Prioritize scraper work for courses with missing or incomplete API data. Courses with apparently complete API data can have lower priority, but remain unverified until checked through the classic SIGAA flow.
4. Reconcile both sources while preserving provenance, timestamps, and disagreements. An incomplete REST response must never erase previously obtained valid SIGAA Web data.

Before implementation, establish a safe identity mapping between REST `idMatriculaComponente` and SPIGAA's `courseSectionId`. Do not assume the identifiers are equivalent, and do not match courses by description alone. Preserve the existing wrong-course validation and per-course grade isolation.

## 2. Service health monitoring

Add lightweight health monitoring for the services used by SPIGAA:

- **Backend health:** query `GET /actuator/health` on `sigaaws.ifsc.edu.br` with a bounded timeout.
- **REST API availability:** track the outcome of real authenticated academic API requests. Reuse those outcomes where possible instead of issuing duplicate probes.
- **SIGAA Web availability:** track scraper operation outcomes independently.

Keep service availability separate from grade completeness. An Actuator `UP` response does not guarantee that `/v1/notas` or the classic SIGAA Web is working correctly.

Represent health as `healthy`, `degraded`, `unavailable`, or `unknown`, with last-check information and reasonable throttling/backoff. Do not poll aggressively.

## 3. Architectural constraints

- Integrate with the existing `SyncCoordinator` / `SyncEngine`; do not create a parallel synchronization system.
- Keep classic SIGAA operations serialized through `ClassicOperationQueue`.
- Preserve cache-first / stale-while-revalidate behavior and visible user-facing sync status.
- Keep grade identity scoped by `courseSectionId`; never weaken expected-course validation.
- Do not log credentials, tokens, cookies, ViewState, grades, or personal academic data.
- Keep this phase foreground-only. Do not introduce WorkManager, daemon/service processes, native background workers, or an offline write queue as part of this work.

## 4. Suggested follow-up slices

1. **API-first grades integration:** endpoint client, safe identity mapping, per-course coverage classification, scraper prioritization, and source reconciliation.
2. **Service health monitoring:** Actuator health, observed REST API availability, observed SIGAA Web availability, and user-visible degraded/unknown states.

Implement and test these as separate slices after the current de-slop work is complete.

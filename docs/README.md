# Project documentation

## Guides

- [Architecture](architecture.md) — app layers, data flow, navigation, and storage.
- [Authentication and meu IFSC API](authentication-and-api.md) — login flow, endpoints, and response shapes.
- [SIGAA integration](classic-integration.md) — WebView transport, supported features, and
  write-action safeguards.
- [Grade calculations](grade-calculations.md) — formulas, labels, and synthetic examples.
- [Localization](localization.md) — ARB files and `gen-l10n` workflow.
- [Testing](testing.md) — offline test strategy and commands.
- [Current limitations](current-limitations.md) — known platform and release constraints.
- [API-first grades audit](api-first-grades-audit.md) — production grades
  flow, strict REST-to-SIGAA identity gate, candidate-based scraper
  scheduling, and provenance behavior.
- [API-first grades Slice 0 feasibility](api-first-grades-slice0-feasibility.md) — identity-mapping
  gate verdict for REST grades versus SIGAA sections.
- [REST grade ↔ SIGAA section identity investigation](research/api-grade-section-identity-investigation.md) —
  evidence-based verdict on mapping `idMatriculaComponente` to `courseSectionId`.

## Publication

- [Publication checklist](publication-checklist.md) — remaining review items before making the
  repository public or preparing a store release.

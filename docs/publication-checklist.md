# GitHub publication checklist

## Completed in this workspace

- Synthetic test fixtures and account-agnostic scraping assertions
- Redacted student-scoped paths and exception details in diagnostics; release logs are disabled
- Generic schedule previews, root ignore rules for editor state and traffic captures
- README, privacy-notice draft, and GPL-3.0-only license
- Provider authorization for the embedded OAuth client confirmed by the owner; the embedded value is
  still treated as public
- Internal publication audit memo removed at the owner's request

## Before publishing the repository

- Review `PRIVACY.md` and confirm it accurately describes the intended release.
- Review the final staged file list and run a secret/PII scan against the staged working tree.
- Confirm repository visibility and that no local/generated files were force-added.

## Before a store release

- Choose an owned Android application ID and configure production signing; the current project uses
  development placeholders.
- Verify platform support and widget behavior on the actual release targets.
- Review provider requirements, store policies, and the privacy notice for the final distribution.

Commit-history review is intentionally out of scope at the owner's request.

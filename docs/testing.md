# Testing

The normal test suite is offline. meu IFSC API clients and SIGAA page sources use mocks or fakes, and
scraping fixtures contain synthetic data rather than a particular student's records.

Scraping tests check successful parsing, response shape, and broad invariants. They should not depend
on exact names, course lists, schedules, attendance, grades, or other values from a live account.
Exact expected values are appropriate for deterministic logic tests only when their inputs are
synthetic—for example, grade calculations, date parsing, ordering, or schedule merging.

Run the standard checks from the project root:

```sh
flutter analyze
flutter test
```

Live diagnostics are separate tools under `tool/`. They require explicit environment credentials,
contact IFSC, and must not print or persist raw response data, tokens, or student identifiers.

# Classic SIGAA grades parser fix

## 1. Root cause

`parseCourseGrades` treated any missing or unrecognized `tipoUnidN` value as `_UnitType.onlyAverage`. When that unit header had `colspan > 1`, the parser entered its scalar branch and:

- read only the first cell of the unit's column group as `GradeUnit.grade`;
- discarded every other column in that group, including all assessment columns;
- advanced the column offset so later units stayed aligned.

For a multi-column unit whose first column was an evaluation, this turned the first evaluation grade into the unit grade and silently lost every evaluation in the unit. That matches the reported Química/Português shape (first cell value appearing as unit grade with no assessments).

## 2. How unit grades and assessment columns are now distinguished

- A single-column group (`colspan == 1`) remains a scalar unit/column (average-only unit, `Recuperação`, `Média Final`, or `Resultado Final`). If its subheader ID is marked as an evaluation (`aval_*` / `nota_*`), parsing fails instead of treating the evaluation as a unit grade.
- A multi-column group is parsed column-by-column from the second header row:
  - `unid` (or another short aggregate header) is the unit aggregate column and becomes `GradeUnit.grade`.
  - `aval_<id>` / `nota_<id>` columns are evaluation columns and become `Assessment` entries using `denAval_<id>`, `abrevAval_<id>`, and (for weighted/unknown type) `pesoAval_<id>`.
- Every assessment column in the group is read in DOM order. The aggregate column is kept separate and is never inferred from the first evaluation.
- Multiple summary columns (`Média Final`, `Resultado Final`) must be single-column; a multi-column summary is rejected as malformed.

## 3. Missing, unknown, and malformed metadata

- `_UnitType.unknown` replaces the old `onlyAverage` fallback for missing/unrecognized `tipoUnidN`.
- For multi-column units, missing/unknown `tipoUnidN` no longer changes column interpretation: subheader IDs and hidden assessment metadata determine the layout. Available `pesoAval_*` is preserved; explicit arithmetic/sum types still suppress weights as before.
- The parser raises descriptive `ClassicFormatException` failures for:
  - missing or empty evaluation header IDs;
  - unknown header IDs;
  - empty evaluation IDs (`aval_` / `nota_` without suffix);
  - a multi-column unit with no aggregate column or more than one aggregate column;
  - a multi-column unit with no evaluation columns;
  - a scalar column marked as an evaluation;
  - invalid `colspan`;
  - a value row shorter than the header columns.
- Explicit average-only layouts (single-column units), `Recuperação`, and `Resultado Final` retain their previous behavior.

## 4. Real discrepancy status and evidence limitation

The local investigation artifacts available in this workspace are the sanitized JSON exports and comparison report; no raw classic SIGAA HTML file was present in the repository or `/tmp/spigaa-grades-diagnostic-GRWSBJ/`. Therefore:

- The parser defect itself is fixed structurally and covered by synthetic structural fixtures that reproduce the exact failure mechanism (multi-column unit with missing/unknown `tipoUnid`, first cell equal to 0 while aggregate equals 8, later units with multiple assessments, recovery/result columns).
- The Química-like and Português-like cases are fixed for any report following the documented `aval_`/`nota_` + `unid` subheader contract; the old silent first-cell-as-unit-grade path is gone.
- Biologia (unit placement) and Filosofia (unit ordering) were left untouched: the parser still preserves DOM row/column order and does not move assessments between units.
- Literal re-parsing of the original real Química/Português HTML was not possible because that raw HTML was not captured in the available artifacts. A sanitized raw HTML capture of those reports would allow a final direct confirmation.

## 5. Regression fixtures and tests

New sanitized synthetic fixtures in `test/fixtures/classic/`:

- `grades_multi_unit_missing_type.html` — missing `tipoUnid`, two multi-column units, recovery, official average, final result.
- `grades_multi_unit_unknown_type.html` — unknown `tipoUnid`, four assessments plus aggregate column; first assessment 0 must not become unit grade.
- `grades_late_assessment_units.html` — four units, later units missing `tipoUnid`, multiple later assessments, recovery/final result.
- `grades_average_only.html` — explicit single-column average-only units.

New offline tests in `test/classic_grades_parser_test.dart` cover all required cases, including fields of every preserved assessment and malformed/contradictory column metadata. Existing fixture compatibility is also asserted.

## 6. Validation

- `flutter analyze`: passed (`No issues found!`).
- Focused parser tests (`flutter test test/classic_grades_parser_test.dart`): 14 passed.
- Focused classic/API/calc/mapping/diagnostic tests: 158 passed.
- Full `flutter test`: 612 passed, 2 failed. Both failures are pre-existing unrelated `AuthService.login` tests in `test/services_test.dart` (the same failures noted before this change); no auth code was modified.
- `git diff --check`: clean.

## 7. Remaining unresolved discrepancies

- Biologia assessment placement and Filosofia unit ordering remain source/backend representation questions; no parser defect evidence justified changing their behavior.
- Four empty REST records and the two unmatched REST descriptions remain backend/source issues from the prior investigation and were untouched.
- Direct confirmation on raw classic HTML for Química/Português requires the raw structural capture noted above.

## 8. Files changed (uncommitted)

- `lib/data/classic/grades_parser.dart`
- `test/classic_grades_parser_test.dart`
- `test/fixtures/classic/grades_multi_unit_missing_type.html`
- `test/fixtures/classic/grades_multi_unit_unknown_type.html`
- `test/fixtures/classic/grades_late_assessment_units.html`
- `test/fixtures/classic/grades_average_only.html`

No REST models, API-first behavior, identity mapping, scraper scheduling, or project history were changed. Nothing was committed.

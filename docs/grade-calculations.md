# Grade calculations

## Source priority

The app prefers SIGAA's own values over anything it computes. A subject's figure comes from the
classic report's `Resultado Final` column when that column exists, otherwise from SIGAA's official
final average, otherwise from the app's own average of the units. For a unit, it uses SIGAA's
reported unit grade; if that is missing, it can compute a weighted average from the evaluations and
their `peso` values.

```text
unit = round(sum(grade × weight) / sum(weight))
```

Evaluations without a grade are skipped. A missing weight counts as `1`. SIGAA's rounding rule is
half-up: a fractional part of at least `.5` rounds up; below `.5` rounds down. The tests use
hand-authored synthetic examples, including different evaluation weights; they do not use a student's
scraped grades.

For a subject with neither `Resultado Final` nor an official final average, the app averages the
units that have grades and labels the result as calculated. It marks the figure partial when some
units are still ungraded. Subjects with no grades have no average.

## Columns that are not units

Two report columns describe the subject as a whole and are never treated as units:

- **Resultado Final** replaces the figure the app would otherwise show, including an official final
  average. It is stored on the subject and gets no row in the units list, and it only applies when
  the classic report publishes the column — without it the app keeps calculating.
- **Recuperação** keeps its row in the units list under a dedicated, greyed-out label, but it takes
  no unit number and is excluded from the unit count and from every average. It never changes a
  subject's figure and never makes one partial.

The period average is an unweighted mean of subjects that have grades. The grade report does not
provide credits for weighting subjects. The UI labels this as an app-calculated figure and shows its
denominator.

The app uses weights supplied by each SIGAA evaluation; it does not maintain a separate
discipline-specific formula registry. Where SIGAA provides an official value, that value takes
priority.

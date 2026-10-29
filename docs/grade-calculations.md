# Grade calculations

## Source priority

The app prefers SIGAA's official final average when one is present. For a unit, it uses SIGAA's
reported unit grade; if that is missing, it can compute a weighted average from the evaluations and
their `peso` values.

```text
unit = round(sum(grade × weight) / sum(weight))
```

Evaluations without a grade are skipped. A missing weight counts as `1`. SIGAA's rounding rule is
half-up: a fractional part of at least `.5` rounds up; below `.5` rounds down. The tests use
hand-authored synthetic examples, including different evaluation weights; they do not use a student's
scraped grades.

For a subject without an official final average, the app averages the units that have grades and
labels the result as calculated. It marks the figure partial when some units are still ungraded.
Subjects with no grades have no average.

The period average is an unweighted mean of subjects that have grades. The grade report does not
provide credits for weighting subjects. The UI labels this as an app-calculated figure and shows its
denominator.

The app uses weights supplied by each SIGAA evaluation; it does not maintain a separate
discipline-specific formula registry. Where SIGAA provides an official value, that value takes
priority.

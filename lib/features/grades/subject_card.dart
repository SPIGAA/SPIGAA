import 'package:material_ui/material_ui.dart';

import 'package:spigaa/app/l10n.dart';
import 'package:spigaa/models.dart';
import 'package:spigaa/domain/grades_calc.dart';
import 'package:spigaa/features/grades/grade_badge.dart';

/// A subject card, expandable into units -> evaluations.
///
/// Shows SIGAA's own values where it provides them and computed ones (per
/// docs/grade-calculations.md) where it does not, always labelled as such.
class SubjectCard extends StatelessWidget {
  const SubjectCard({super.key, required this.component, required this.accent});

  final GradeComponent component;
  final Color accent;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    final average = subjectAverage(component);
    final hasContent = component.units.any(
      (u) => u.grade != null || u.assessments.isNotEmpty,
    );
    // 1-based position of every counted unit. A recovery row takes no number
    // of its own, so the labels stay aligned with the badge's counts.
    var counted = 0;
    final numbers = <int>[];
    for (final unit in component.units) {
      if (!unit.isRecovery) counted++;
      numbers.add(counted);
    }

    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: ExpansionTile(
        shape: const Border(),
        title: Row(
          children: [
            Expanded(
              child: Text(
                component.description,
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            Text(
              average?.value.toStringAsFixed(1) ?? '—',
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.bold,
                color: average == null
                    ? theme.colorScheme.onSurfaceVariant
                    : accent,
              ),
            ),
          ],
        ),
        subtitle: _subtitle(context, average),
        children: [
          if (!hasContent)
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text(l10n.subjectNoGrades),
            )
          else
            ...component.units.asMap().entries.map((entry) {
              final unit = entry.value;
              final grade = unitGrade(unit);
              final gradeText = grade?.toStringAsFixed(1) ?? '—';
              final label = unit.isRecovery
                  ? l10n.recoveryGradeLabel(gradeText)
                  : l10n.unitGradeLabel(numbers[entry.key], gradeText);
              final color = unit.isRecovery
                  ? theme.colorScheme.onSurfaceVariant
                  : accent;
              return Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      label,
                      style: theme.textTheme.labelLarge?.copyWith(color: color),
                    ),
                    ...unit.assessments.map(
                      (a) => ListTile(
                        dense: true,
                        enabled: !unit.isRecovery,
                        contentPadding: EdgeInsets.zero,
                        title: Text(a.name),
                        subtitle: a.weight == null
                            ? null
                            : Text(
                                l10n.gradesEvalWeight(
                                  a.abbreviation,
                                  '${a.weight}',
                                ),
                              ),
                        trailing: Text(
                          a.grade?.toStringAsFixed(1) ?? '—',
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ),
                    if (unit.grade == null && unit.assessments.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text(
                          l10n.computedUnitGrade(
                            weightedUnitGrade(unit.assessments)
                                    ?.toStringAsFixed(1) ??
                                '—',
                          ),
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                  ],
                ),
              );
            }),
        ],
      ),
    );
  }

  Widget? _subtitle(BuildContext context, SubjectAverage? average) {
    final l10n = context.l10n;
    if (average == null) return Text(l10n.subjectNoGrades);
    final theme = Theme.of(context);
    final base = Text(
      '${component.year}.${component.term}',
      style: theme.textTheme.bodySmall,
    );

    if (average.official) return base;
    return Row(
      children: [
        Expanded(child: base),
        GradeBadge(
          label: average.partial
              ? l10n.gradesBadgePartial(average.gradedUnits, average.totalUnits)
              : l10n.gradesBadgeComputed,
          color: theme.colorScheme.secondary,
        ),
      ],
    );
  }
}

import 'package:material_ui/material_ui.dart';
import 'package:spigaa/app/l10n.dart';
import 'package:spigaa/domain/grades_calc.dart';
import 'package:spigaa/features/grades/grade_badge.dart';
import 'package:spigaa/models.dart';

/// A subject card, expandable into units -> evaluations.
///
/// Shows SIGAA's own values where it provides them and computed ones (per
/// docs/grade-calculations.md) where it does not, always labelled as such.
class SubjectCard extends StatelessWidget {
  const SubjectCard({
    super.key,
    required this.component,
    required this.accent,
    this.isProvisional = false,
    this.displayDescription,
  });

  final GradeComponent component;
  final Color accent;

  /// True for a preliminary Meu IFSC API grade awaiting classic SIGAA
  /// verification. Marked visibly so it never looks like a verified grade.
  final bool isProvisional;

  /// Optional title to use instead of [GradeComponent.description].
  ///
  /// Candidate API rows use the classic subject description while keeping
  /// the REST description in their separate provisional association.
  final String? displayDescription;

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
                displayDescription ?? component.description,
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            Text(
              average?.value.toStringAsFixed(1) ?? '—',
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.bold,
                color: average == null ? theme.colorScheme.onSurfaceVariant : accent,
              ),
            ),
          ],
        ),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _subtitle(context, average, isProvisional: isProvisional),
            if (isProvisional)
              Text(
                l10n.gradesProvisionalUnverified,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: theme.colorScheme.tertiary,
                ),
              ),
          ],
        ),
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
              final color = unit.isRecovery ? theme.colorScheme.onSurfaceVariant : accent;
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
                            weightedUnitGrade(unit.assessments)?.toStringAsFixed(1) ?? '—',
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

  Widget _subtitle(
    BuildContext context,
    SubjectAverage? average, {
    required bool isProvisional,
  }) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final badges = <Widget>[];
    if (isProvisional) {
      badges.add(
        GradeBadge(
          label: l10n.gradesBadgeProvisional,
          color: theme.colorScheme.tertiary,
        ),
      );
    }

    final Widget base;
    if (average == null) {
      base = Text(l10n.subjectNoGrades);
    } else {
      base = Text(
        '${component.year}.${component.term}',
        style: theme.textTheme.bodySmall,
      );
      if (!average.official) {
        badges.add(
          GradeBadge(
            label: average.partial
                ? l10n.gradesBadgePartial(average.gradedUnits, average.totalUnits)
                : l10n.gradesBadgeComputed,
            color: theme.colorScheme.secondary,
          ),
        );
      }
    }

    if (badges.isEmpty) return base;
    return Row(
      children: [
        Expanded(child: base),
        for (var i = 0; i < badges.length; i++) ...[
          if (i > 0) const SizedBox(width: 4),
          badges[i],
        ],
      ],
    );
  }
}

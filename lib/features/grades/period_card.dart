import 'package:material_ui/material_ui.dart';

import 'package:spigaa/app/l10n.dart';
import 'package:spigaa/models.dart';
import 'package:spigaa/domain/grades_calc.dart';
import 'package:spigaa/features/grades/grade_badge.dart';

/// Header card with the period-wide average.
class PeriodCard extends StatelessWidget {
  const PeriodCard({super.key, required this.components});

  final List<GradeComponent> components;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    final pa = periodAverage(components);
    final computed = pa.gradedSubjects - pa.officialSubjects;

    final String subtitle;
    if (pa.mean == null) {
      subtitle = l10n.periodNoGrades;
    } else {
      subtitle = l10n.periodAverageOf(pa.gradedSubjects, pa.totalSubjects);
    }

    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              l10n.periodAverageTitle,
              style: theme.textTheme.titleSmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 4),
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(
                  pa.mean?.toStringAsFixed(1) ?? '—',
                  style: theme.textTheme.displaySmall?.copyWith(
                    fontWeight: FontWeight.bold,
                    color: pa.mean == null
                        ? theme.colorScheme.onSurfaceVariant
                        : theme.colorScheme.primary,
                  ),
                ),
                const SizedBox(width: 8),
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Text(
                    l10n.gradesOutOfTen,
                    style: theme.textTheme.titleMedium,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(subtitle, style: theme.textTheme.bodySmall),
            if (pa.mean != null && computed > 0) ...[
              const SizedBox(height: 8),
              GradeBadge(
                label: l10n.gradesComputedSubjects(computed),
                color: theme.colorScheme.secondary,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

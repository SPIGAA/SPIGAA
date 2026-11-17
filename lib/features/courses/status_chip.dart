import 'package:material_ui/material_ui.dart';

/// Visual tone of a status pill: positive = done, attention = still
/// actionable, neutral = nothing to do yet.
enum StatusTom { positivo, atencao, neutro }

/// Status pill shared by the Tasks and Quizzes tabs (plan M6):
/// colour follows [StatusTom], the label arrives localized from the tile.
class StatusChip extends StatelessWidget {
  const StatusChip({super.key, required this.label, required this.tom});

  final String label;
  final StatusTom tom;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final (bg, fg) = switch (tom) {
      StatusTom.positivo => (
        scheme.primaryContainer,
        scheme.onPrimaryContainer,
      ),
      StatusTom.atencao => (
        scheme.secondaryContainer,
        scheme.onSecondaryContainer,
      ),
      StatusTom.neutro => (
        scheme.surfaceContainerHighest,
        scheme.onSurfaceVariant,
      ),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        label,
        style: theme.textTheme.labelSmall?.copyWith(color: fg),
      ),
    );
  }
}

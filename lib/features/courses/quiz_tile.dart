import 'package:material_ui/material_ui.dart';

import '../../app/l10n.dart';
import '../../models.dart';
import 'status_chip.dart';

/// One quiz row: title + time window on the left, status pill
/// on the right (plan M6 — view-only, so no tap action; the window turns
/// red once it closed unanswered).
class QuizTile extends StatelessWidget {
  const QuizTile({super.key, required this.item});

  final Quiz item;

  StatusTom get _tom => switch (item.status) {
    QuizStatus.answered => StatusTom.positivo,
    QuizStatus.available => StatusTom.atencao,
    QuizStatus.scheduled => StatusTom.neutro,
    QuizStatus.unavailable => StatusTom.neutro,
  };

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    final label = switch (item.status) {
      QuizStatus.answered => l10n.statusAnswered,
      QuizStatus.available => l10n.statusAvailable,
      QuizStatus.scheduled => l10n.statusScheduled,
      QuizStatus.unavailable => l10n.statusUnavailable,
    };
    // Raw start/end cells side by side ("01/10/2026 08:00 ~ 03/10/2026
    // 23:59") — either half may be missing on odd rows.
    final janela = [
      if (item.startText.isNotEmpty) item.startText,
      if (item.endText.isNotEmpty) item.endText,
    ].join(' ~ ');

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  item.title,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w500,
                  ),
                ),
                if (janela.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    janela,
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: item.isPastDeadline
                          ? theme.colorScheme.error
                          : theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 8),
          StatusChip(label: label, tom: _tom),
        ],
      ),
    );
  }
}

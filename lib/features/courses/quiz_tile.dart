import 'package:material_ui/material_ui.dart';

import 'package:spigaa/app/l10n.dart';
import 'package:spigaa/models.dart';
import 'package:spigaa/features/courses/status_chip.dart';

/// One quiz row: title + time window on the left, status pill and an optional
/// secondary action on the right. SIGAA's "Responder" command drives the row
/// tap: an answered quiz with attempts left opens the answering flow, while a
/// quiz with no attempts left opens its read-only summary.
class QuizTile extends StatelessWidget {
  const QuizTile({
    super.key,
    required this.item,
    required this.onTap,
    this.onSecondaryAction,
    this.secondaryLabel,
  });

  final Quiz item;

  /// Primary action: the answering flow while SIGAA still offers it, otherwise
  /// the read-only submitted summary.
  final VoidCallback? onTap;

  /// Secondary action: the submitted summary while another attempt remains.
  final VoidCallback? onSecondaryAction;

  /// Label of [onSecondaryAction]; ignored when it is null.
  final String? secondaryLabel;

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

    final row = Padding(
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
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              StatusChip(label: label, tom: _tom),
              if (onSecondaryAction != null && secondaryLabel != null)
                TextButton(
                  onPressed: onSecondaryAction,
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: Text(
                    secondaryLabel!,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.primary,
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );

    final onTap = this.onTap;
    if (onTap == null) return row;
    return InkWell(onTap: onTap, child: row);
  }
}

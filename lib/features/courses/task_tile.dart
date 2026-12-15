import 'package:material_ui/material_ui.dart';

import 'package:spigaa/app/l10n.dart';
import 'package:spigaa/models.dart';
import 'package:spigaa/features/courses/status_chip.dart';

/// One task row: title, deadline and a description preview on the
/// left; status pill on the right (plan M6 — view-only, so no tap action;
/// the date line turns red once the deadline passed undelivered).
class TaskTile extends StatelessWidget {
  const TaskTile({super.key, required this.item, this.onTap});

  final Task item;
  final VoidCallback? onTap;

  StatusTom get _tom => switch (item.status) {
    TaskStatus.delivered => StatusTom.positivo,
    TaskStatus.pending => StatusTom.atencao,
    TaskStatus.scheduled => StatusTom.neutro,
    TaskStatus.unavailable => StatusTom.neutro,
  };

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    final label = switch (item.status) {
      TaskStatus.delivered => l10n.statusDelivered,
      TaskStatus.pending => l10n.statusPending,
      TaskStatus.scheduled => l10n.statusScheduled,
      TaskStatus.unavailable => l10n.statusUnavailable,
    };

    final tile = Padding(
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
                if (item.dateText.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    item.dateText,
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: item.isPastDeadline
                          ? theme.colorScheme.error
                          : theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
                if (item.description.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    item.description,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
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
    if (onTap == null) return tile;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: tile,
    );
  }
}

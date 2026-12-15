import 'package:material_ui/material_ui.dart';

import 'package:spigaa/models.dart';

/// One "Minhas activities" entry: the deadline on the left (the date the
/// student plans around), course + activity on the right, a check when it's
/// already done — the portal table's columns folded into a row.
class ActivityTile extends StatelessWidget {
  const ActivityTile({super.key, required this.item});

  final Activity item;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    // The type/title pair is rebuilt from the two parsed parts; either
    // half may be missing on odd rows.
    final label = [
      if (item.type.isNotEmpty) item.type,
      if (item.title.isNotEmpty) item.title,
    ].join(': ');

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 76,
            child: Text(
              item.dateText,
              style: theme.textTheme.labelLarge?.copyWith(
                fontWeight: FontWeight.bold,
                color: item.completed
                    ? theme.colorScheme.onSurfaceVariant
                    : theme.colorScheme.primary,
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (item.courseName.isNotEmpty)
                  Text(
                    item.courseName,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                if (label.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    label,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: item.completed
                          ? theme.colorScheme.onSurfaceVariant
                          : null,
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (item.completed) ...[
            const SizedBox(width: 8),
            Icon(
              Icons.check_circle,
              size: 18,
              color: theme.colorScheme.primary,
            ),
          ],
        ],
      ),
    );
  }
}

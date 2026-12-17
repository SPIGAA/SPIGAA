import 'package:material_ui/material_ui.dart';

import 'package:spigaa/core/models/classic.dart';

/// One enrolled class on the Turmas list.
///
/// Mirrors the card rhythm used by the Grades and Attendance lists: a full
/// card, a 16px padded body, a compact bold title and one muted metadata line.
class CourseCard extends StatelessWidget {
  const CourseCard({super.key, required this.courseSection, this.onTap});

  final CourseSection courseSection;

  /// Opens the class detail; the whole card is the tap target.
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final details = [
      if (courseSection.location?.trim().isNotEmpty ?? false)
        courseSection.location!.trim(),
      if (courseSection.scheduleText?.trim().isNotEmpty ?? false)
        courseSection.scheduleText!.trim(),
    ].join(' • ');

    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      courseSection.name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (details.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        details,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Icon(
                Icons.chevron_right,
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

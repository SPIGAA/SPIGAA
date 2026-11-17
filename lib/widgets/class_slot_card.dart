import 'package:material_ui/material_ui.dart';

import '../domain/schedule_merge.dart';

/// One class block: a colored time panel on the left, subject + room on the
/// right.
///
/// Shared by the Schedule screen and the Home today-class list so both
/// render a class identically. The class in progress ([isCurrent]) is hard to
/// miss: the whole card is tinted green, outlined and lifted off the list.
class ClassSlotCard extends StatelessWidget {
  const ClassSlotCard({super.key, required this.slot, this.isCurrent = false});

  final ScheduleSlot slot;

  /// Whether this class is happening right now. The caller checks
  /// [ScheduleSlot.isRunningAt] against the device clock (and only for the
  /// day actually being shown), so this widget stays free of time logic.
  final bool isCurrent;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    // The running card is tinted, outlined and raised as one unit, and its
    // time panel goes solid so it reads as "active" even in a quick scroll.
    final panelColor = isCurrent
        ? theme.colorScheme.primary
        : theme.colorScheme.primaryContainer;
    final timeColor = isCurrent
        ? theme.colorScheme.onPrimary
        : theme.colorScheme.onPrimaryContainer;

    return Card(
      // The whole card turns green, not just the time strip.
      color: isCurrent ? theme.colorScheme.primaryContainer : null,
      elevation: isCurrent ? 6 : null, // plain cards keep the default (1)
      // Clips the background color to match the Card's rounded corners
      clipBehavior: Clip.antiAlias,
      // Same radius Material 3 gives the default Card shape.
      shape: isCurrent
          ? RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: BorderSide(color: theme.colorScheme.primary, width: 2.5),
            )
          : null,
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Left background section spanning from left border to before the subject name
            Container(
              color: panelColor,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    slot.start,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontWeight: FontWeight.bold,
                      color: timeColor,
                    ),
                  ),
                  Text(
                    slot.end,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: timeColor,
                    ),
                  ),
                ],
              ),
            ),

            // Right section containing Subject Name and Location
            Expanded(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      slot.courseName,
                      style: theme.textTheme.titleMedium,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      slot.location,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: theme.hintColor,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

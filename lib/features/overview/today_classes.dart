import 'package:material_ui/material_ui.dart';

import '../../app/l10n.dart';
import '../../domain/schedule_merge.dart';
import '../../widgets/class_slot_card.dart';
import '../../widgets/empty_state_card.dart';

/// Today section: a header plus the day's classes (or an empty card).
///
/// Renders each class with the shared [ClassSlotCard], the same widget the
/// Schedule screen uses, so both look identical.
class TodayClasses extends StatelessWidget {
  const TodayClasses({super.key, required this.slots});

  final List<ScheduleSlot> slots;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    // One clock reading for the whole list, so every card agrees on which
    // class (if any) is in progress right now.
    final now = DateTime.now();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(l10n.todayClasses, style: theme.textTheme.titleMedium),
        const SizedBox(height: 8),
        if (slots.isEmpty)
          EmptyStateCard(l10n.overviewEmptyToday)
        else
          ...slots.map(
            (s) => ClassSlotCard(slot: s, isCurrent: s.isRunningAt(now)),
          ),
      ],
    );
  }
}

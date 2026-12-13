import 'package:material_ui/material_ui.dart';

import '../../app/l10n.dart';
import '../../data/sync/resource_spec.dart';
import '../../domain/schedule_merge.dart';
import '../../state/app_state.dart';
import '../../widgets/class_slot_card.dart';
import '../../widgets/empty_state_card.dart';
import '../../widgets/sync.dart';

/// Today section: a header plus the day's classes (or an empty card).
///
/// Renders each class with the shared [ClassSlotCard], the same widget the
/// Schedule screen uses, so both look identical.
class TodayClasses extends StatelessWidget {
  const TodayClasses({super.key, required this.slots, required this.state});

  final List<ScheduleSlot> slots;
  final AppState state;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    // One clock reading for the whole list, so every card agrees on which
    // class (if any) is in progress right now.
    final now = DateTime.now();
    final syncState = state.syncStateFor(ResourceCatalog.schedule.id);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text(l10n.todayClasses, style: theme.textTheme.titleMedium),
            const SizedBox(width: 8),
            SyncStatusIndicator(
              state: syncState,
              onRetry: () => state.refresh(),
              retryTooltip: l10n.syncTapToRetry,
            ),
          ],
        ),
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

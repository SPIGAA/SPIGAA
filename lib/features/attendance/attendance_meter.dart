import 'package:material_ui/material_ui.dart';

import 'package:spigaa/app/l10n.dart';
import 'package:spigaa/core/models/classic.dart';

/// Shared absence progress bar and remaining/limit label.
///
/// Used by the per-class Attendance tab and by each row of the app-wide
/// Attendance summary so both always use the same threshold and wording.
class AttendanceMeter extends StatelessWidget {
  const AttendanceMeter({super.key, required this.absences});

  final AbsenceList absences;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    final atLimit = absences.totalAbsences >= absences.maxAbsences;
    final color = atLimit ? theme.colorScheme.error : theme.colorScheme.primary;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        LinearProgressIndicator(
          value: absences.absenceRatio,
          color: color,
          backgroundColor: theme.colorScheme.surfaceContainerHighest,
          minHeight: 8,
          borderRadius: BorderRadius.circular(8),
        ),
        const SizedBox(height: 12),
        Text(
          atLimit
              ? l10n.attendanceLimitReached
              : l10n.attendanceRemainingAbsences(absences.remainingAbsences),
          style: theme.textTheme.titleSmall?.copyWith(
            color: color,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    );
  }
}

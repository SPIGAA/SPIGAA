import 'package:material_ui/material_ui.dart';

import 'package:spigaa/app/l10n.dart';
import 'package:spigaa/core/models/classic.dart';
import 'package:spigaa/features/attendance/attendance_meter.dart';

/// One subject row on the app-wide Attendance summary.
class SubjectAttendanceCard extends StatelessWidget {
  const SubjectAttendanceCard({
    super.key,
    required this.subject,
    this.onTap,
    this.onRetry,
    this.retrying = false,
  });

  final SubjectAttendance subject;

  /// Opens the class detail on its attendance tab; only available rows use it.
  final VoidCallback? onTap;

  /// Retries a subject whose page could not be read.
  final VoidCallback? onRetry;

  final bool retrying;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    final absences = subject.absences;
    final atLimit = subject.isAtLimit;

    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: absences == null ? null : onTap,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Text(
                      subject.courseSection.name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  if (absences != null) ...[
                    const SizedBox(width: 12),
                    Text(
                      '${absences.totalAbsences}/${absences.maxAbsences}',
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.bold,
                        color: atLimit
                            ? theme.colorScheme.error
                            : theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 12),
              if (absences != null)
                AttendanceMeter(absences: absences)
              else if (subject.error != null)
                _SubjectError(
                  onRetry: retrying ? null : onRetry,
                  retrying: retrying,
                  message: l10n.attendanceSubjectLoadFailed,
                )
              else
                Text(
                  l10n.attendanceUnavailable,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SubjectError extends StatelessWidget {
  const _SubjectError({
    required this.message,
    required this.retrying,
    this.onRetry,
  });

  final String message;
  final bool retrying;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    return Row(
      children: [
        Expanded(
          child: Text(
            message,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.error,
            ),
          ),
        ),
        const SizedBox(width: 12),
        if (retrying)
          const SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator(strokeWidth: 2),
          )
        else
          TextButton(onPressed: onRetry, child: Text(l10n.retryButton)),
      ],
    );
  }
}

/// Error row for a failed subject with a retry action.
///
/// Reuses existing localization strings: `classicFetchError`, `retryButton`.
library;

import 'package:material_ui/material_ui.dart';

import 'package:spigaa/app/l10n.dart';
import 'package:spigaa/core/models/grade_subjects.dart';
import 'package:spigaa/features/classic/classic_error_text.dart';
import 'package:spigaa/state/app_state.dart';

/// A card shown when a single subject's grades failed to load.
class GradeFailureCard extends StatelessWidget {
  const GradeFailureCard({
    super.key,
    required this.subjectState,
    required this.state,
    required this.accent,
  });

  final GradeSubjectState subjectState;
  final AppState state;
  final Color accent;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;

    // Determine error text using the existing classicErrorText helper
    final errorText = subjectState.error != null
        ? classicErrorText(subjectState.error!, l10n)
        : l10n.classicFetchError;

    // Show a spinner while retrying, otherwise a retry button
    final Widget action = subjectState.retrying
        ? SizedBox(
            width: 20,
            height: 20,
            child: CircularProgressIndicator(strokeWidth: 2, color: accent),
          )
        : TextButton.icon(
            onPressed: () =>
                state.retryGradeSubject(subjectState.courseSectionId),
            icon: const Icon(Icons.refresh, size: 18),
            label: Text(l10n.retryButton),
            style: TextButton.styleFrom(foregroundColor: accent),
          );

    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      color: theme.colorScheme.errorContainer.withValues(alpha: 0.3),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    subjectState.description,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                      color: theme.colorScheme.onErrorContainer,
                    ),
                  ),
                ),
                action,
              ],
            ),
            const SizedBox(height: 8),
            Text(
              errorText,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onErrorContainer.withValues(
                  alpha: 0.8,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

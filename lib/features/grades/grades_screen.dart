import 'package:material_ui/material_ui.dart';

import '../../app/l10n.dart';
import '../../features/classic/classic_error_text.dart';
import '../../features/classic/classic_data_controller.dart';
import '../../models.dart';
import '../../state/app_state.dart';
import '../../widgets/classic_link_prompt.dart';
import '../../widgets/empty_state_card.dart';
import '../../widgets/responsive_content.dart';
import 'period_card.dart';
import 'subject_card.dart';

/// Grades: period average card + subject cards expandable into units ->
/// evaluations.
class GradesScreen extends StatelessWidget {
  const GradesScreen({super.key, required this.state});

  final AppState state;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final components = state.grades;

    return Scaffold(
      appBar: AppBar(title: Text(l10n.gradesTitle)),
      body: RefreshIndicator(
        onRefresh: state.refresh,
        child: ResponsiveContent(
          maxWidth: 960,
          child: _body(state, l10n, theme, components),
        ),
      ),
    );
  }

  Widget _body(
    AppState state,
    AppLocalizations l10n,
    ThemeData theme,
    List<GradeComponent> components,
  ) {
    if (!state.classicLinked) {
      return ListView(
        padding: const EdgeInsets.all(16),
        children: [
          ClassicLinkPrompt(state: state, message: l10n.gradesUnlinked),
        ],
      );
    }
    final specialState = _loadingOrError(state, l10n);
    if (specialState != null) return specialState;
    if (components.isEmpty) {
      return ListView(
        padding: const EdgeInsets.all(16),
        children: [EmptyStateCard(l10n.gradesEmpty)],
      );
    }
    // Keep old grades visible during a refresh, but surface the per-subject
    // progress above them.
    final progressLead = state.gradesLoading ? 1 : 0;
    return ListView.builder(
      padding: const EdgeInsets.all(16),
      itemCount: components.length + 1 + progressLead,
      itemBuilder: (context, i) {
        if (progressLead == 1 && i == 0) {
          return _GradesLoadingCard(progress: state.gradesProgress);
        }
        final index = i - progressLead;
        return index == 0
            ? PeriodCard(components: components)
            : SubjectCard(
                component: components[index - 1],
                accent: theme.colorScheme.primary,
              );
      },
    );
  }

  Widget? _loadingOrError(AppState state, AppLocalizations l10n) {
    final error = state.gradesError;
    if (error != null && state.grades.isEmpty) {
      return ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (classicNeedsRelink(error))
            ClassicLinkPrompt(
              state: state,
              message: classicErrorText(error, l10n),
            )
          else ...[
            EmptyStateCard(classicErrorText(error, l10n)),
            const SizedBox(height: 16),
            FilledButton.tonal(
              onPressed: state.refreshGrades,
              child: Text(l10n.retryButton),
            ),
          ],
        ],
      );
    }

    if (state.classicData.status == ClassicDataStatus.needsRelink &&
        state.grades.isEmpty) {
      return ListView(
        padding: const EdgeInsets.all(16),
        children: [
          ClassicLinkPrompt(state: state, message: l10n.classicRelinkNeeded),
        ],
      );
    }

    if ((state.gradesLoading ||
            (!state.classicData.ready &&
                state.classicSourceOverride == null)) &&
        state.grades.isEmpty) {
      return ListView(
        padding: const EdgeInsets.all(16),
        children: [_GradesLoadingCard(progress: state.gradesProgress)],
      );
    }
    return null;
  }
}

/// Progress card shown while each subject's grade report is fetched.
class _GradesLoadingCard extends StatelessWidget {
  const _GradesLoadingCard({this.progress});

  final GradesLoadProgress? progress;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    final total = progress?.total ?? 0;
    final completed = progress?.completed ?? 0;
    final subject = progress?.currentSubject;

    final String label;
    if (total == 0) {
      label = l10n.loadingGeneric;
    } else if (subject != null && subject.isNotEmpty) {
      final current = completed < total ? completed + 1 : total;
      label = l10n.gradesLoadingSubject(subject, current, total);
    } else {
      label = l10n.gradesLoadingCount(completed, total);
    }

    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(
                  Icons.downloading_outlined,
                  color: theme.colorScheme.primary,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    l10n.gradesLoadingTitle,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            LinearProgressIndicator(
              value: progress?.fraction,
              minHeight: 8,
              borderRadius: BorderRadius.circular(8),
              backgroundColor: theme.colorScheme.surfaceContainerHighest,
            ),
            const SizedBox(height: 8),
            Text(
              label,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

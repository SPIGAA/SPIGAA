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
    return ListView.builder(
      padding: const EdgeInsets.all(16),
      itemCount: components.length + 1,
      itemBuilder: (context, i) => i == 0
          ? PeriodCard(components: components)
          : SubjectCard(
              component: components[i - 1],
              accent: theme.colorScheme.primary,
            ),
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
        children: const [
          SizedBox(
            height: 240,
            child: Center(child: CircularProgressIndicator()),
          ),
        ],
      );
    }
    return null;
  }
}

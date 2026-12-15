import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../app/l10n.dart';
import '../../app/navigation.dart';
import '../../core/models/grade_subjects.dart';
import '../../core/models/grades.dart';
import '../../features/classic/classic_data_controller.dart'
    show ClassicDataStatus;
import '../../features/classic/classic_error_text.dart';
import '../../state/app_state.dart';
import '../../widgets/classic_link_prompt.dart';
import '../../widgets/empty_state_card.dart';
import '../../widgets/load_progress_snack_bar.dart';
import '../../widgets/responsive_content.dart';
import '../home/home_shell.dart';
import 'grade_failure_card.dart';
import 'period_card.dart';
import 'subject_card.dart';

/// Grades: period average card + subject cards expandable into units ->
/// evaluations.
class GradesScreen extends StatefulWidget {
  const GradesScreen({super.key, required this.state});

  final AppState state;

  @override
  State<GradesScreen> createState() => _GradesScreenState();
}

class _GradesScreenState extends State<GradesScreen> {
  static const int _gradesTabIndex = HomeTabs.grades;

  ScaffoldFeatureController<SnackBar, SnackBarClosedReason>? _progressSnackBar;
  bool _snackBarPending = false;
  bool _snackBarDismissed = false;

  @override
  void initState() {
    super.initState();
    widget.state.addListener(_onStateChanged);
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _syncProgressSnackBar(),
    );
  }

  @override
  void didUpdateWidget(covariant GradesScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.state == widget.state) return;
    oldWidget.state.removeListener(_onStateChanged);
    widget.state.addListener(_onStateChanged);
    _syncProgressSnackBar();
  }

  @override
  void dispose() {
    widget.state.removeListener(_onStateChanged);
    _progressSnackBar?.close();
    super.dispose();
  }

  void _onStateChanged() {
    if (!mounted) return;
    setState(() {});
    _syncProgressSnackBar();
  }

  /// Shows one long-lived snackbar while grades load and closes it when the
  /// load ends or the grades tab is no longer selected.
  void _syncProgressSnackBar() {
    if (!mounted) return;
    final loading =
        widget.state.gradesLoading &&
        widget.state.homeTabIndex == _gradesTabIndex;
    if (loading) {
      if (_progressSnackBar != null || _snackBarPending || _snackBarDismissed) {
        return;
      }
      _snackBarPending = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _snackBarPending = false;
        if (!mounted ||
            !widget.state.gradesLoading ||
            widget.state.homeTabIndex != _gradesTabIndex) {
          return;
        }
        final messenger = ScaffoldMessenger.maybeOf(context);
        if (messenger == null) return;
        final controller = messenger.showSnackBar(
          SnackBar(
            duration: const Duration(hours: 1),
            content: _GradesProgressSnackBar(state: widget.state),
          ),
        );
        _progressSnackBar = controller;
        unawaited(
          controller.closed.then((_) {
            if (!identical(_progressSnackBar, controller)) return;
            _progressSnackBar = null;
            _snackBarDismissed = true;
          }),
        );
      });
    } else {
      _snackBarPending = false;
      _snackBarDismissed = false;
      _progressSnackBar?.close();
      _progressSnackBar = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final state = widget.state;

    return Scaffold(
      appBar: AppBar(title: Text(l10n.gradesTitle)),
      body: RefreshIndicator(
        onRefresh: state.refreshGrades,
        child: ResponsiveContent(
          maxWidth: 960,
          child: _body(state, l10n, theme),
        ),
      ),
    );
  }

  Widget _body(AppState state, AppLocalizations l10n, ThemeData theme) {
    // Use dynamic bottom bar clearance so the last card stops cleanly
    // above the floating nav pill. The clearance already includes the
    // pill height + bottom inset/gap.
    final clearance = BottomBarClearanceScope.of(context);

    if (!state.classicLinked) {
      return ListView(
        padding: EdgeInsets.fromLTRB(16, 16, 16, clearance),
        children: [
          ClassicLinkPrompt(state: state, message: l10n.gradesUnlinked),
        ],
      );
    }

    // Build the combined list of subjects: successful + failed
    final allSubjects = _buildAllSubjects(state);

    final specialState = _loadingOrError(state, l10n);
    if (specialState != null) return specialState;

    if (allSubjects.isEmpty) {
      return ListView(
        padding: EdgeInsets.fromLTRB(16, 16, 16, clearance),
        children: [
          if (state.gradesCacheIsStale)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Text(
                Localizations.localeOf(context).languageCode == 'en'
                    ? 'Showing saved grades; they may be out of date.'
                    : 'Exibindo notas salvas; elas podem estar desatualizadas.',
                style: theme.textTheme.bodySmall,
              ),
            ),
          EmptyStateCard(l10n.gradesEmpty),
        ],
      );
    }

    return ListView(
      padding: EdgeInsets.fromLTRB(16, 16, 16, clearance),
      children: [
        if (state.gradesError != null || state.gradesCacheIsStale)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Text(
              (Localizations.localeOf(context).languageCode == 'en'
                  ? (state.gradesError != null
                        ? 'Showing saved grades; SIGAA could not be refreshed.'
                        : 'Showing saved grades; they may be out of date.')
                  : (state.gradesError != null
                        ? 'Exibindo notas salvas; não foi possível atualizar o SIGAA.'
                        : 'Exibindo notas salvas; elas podem estar desatualizadas.')),
              style: theme.textTheme.bodySmall,
            ),
          ),
        PeriodCard(components: state.grades),
        for (final subject in allSubjects)
          _buildSubjectItem(context, state, theme, subject),
      ],
    );
  }

  /// Combines successful grades and failed subjects into a single ordered list.
  ///
  /// Order: first the successful subjects (in the order their grades arrived in
  /// `grades`), then the failed subjects that don't have a successful grade.
  ///
  /// Identity is `courseSectionId` only. `description` is presentation data, so
  /// it only breaks ties when picking the next subject to show — two different
  /// sections can legitimately share a name. Each row is emitted at most once.
  ///
  /// Falls back to creating subject states from [state.grades] when
  /// [state.gradeSubjects] is empty (for backward compatibility with tests
  /// and manual grade setting).
  List<GradeSubjectState> _buildAllSubjects(AppState state) {
    // If gradeSubjects is populated (new recovery-aware flow), use it.
    if (state.gradeSubjects.isNotEmpty) {
      final successful = state.gradeSubjects.where((s) => s.hasGrade).toList();
      final failed = state.gradeSubjects
          .where((s) => s.hasError && !s.hasGrade)
          .toList();

      final emitted = <String>{};
      final successfulOrdered = <GradeSubjectState>[];
      // Preserve the order of successful subjects as they appear in grades,
      // consuming a distinct subject per grade so a shared name cannot make the
      // same row appear twice.
      for (final grade in state.grades) {
        final match = _nextGradeSubject(successful, grade, emitted);
        if (match != null) {
          emitted.add(match.courseSectionId);
          successfulOrdered.add(match);
        }
      }
      // Add any successful subjects not in grades (shouldn't happen, but safe)
      for (final s in successful) {
        if (emitted.add(s.courseSectionId)) successfulOrdered.add(s);
      }

      // Failed subjects: preserve the order they were discovered. Re-check the
      // emitted ids so no subject can be rendered twice.
      failed.removeWhere((s) => emitted.contains(s.courseSectionId));

      return [...successfulOrdered, ...failed];
    }

    // Backward compatibility: build subject states from the grades list directly.
    return state.grades
        .map(
          (grade) => GradeSubjectState(
            courseSectionId: grade.description,
            description: grade.description,
            component: grade,
          ),
        )
        .toList();
  }

  /// The next not-yet-emitted successful subject for [grade].
  ///
  /// Association order:
  /// 1. the exact row that owns this component (the loader stores the very
  ///    instance it delivers), which is unambiguous;
  /// 2. the display name, but **only** when exactly one remaining subject has
  ///    it — with two sections sharing a name there is no way to tell which one
  ///    the grade belongs to, so no association is made and the rows keep their
  ///    own deterministic order instead of an arbitrary one.
  GradeSubjectState? _nextGradeSubject(
    List<GradeSubjectState> successful,
    GradeComponent grade,
    Set<String> emitted,
  ) {
    for (final subject in successful) {
      if (emitted.contains(subject.courseSectionId)) continue;
      if (identical(subject.component, grade)) return subject;
    }
    GradeSubjectState? unique;
    for (final subject in successful) {
      if (emitted.contains(subject.courseSectionId)) continue;
      if (subject.description != grade.description) continue;
      if (unique != null) return null; // ambiguous — never guess
      unique = subject;
    }
    return unique;
  }

  Widget _buildSubjectItem(
    BuildContext context,
    AppState state,
    ThemeData theme,
    GradeSubjectState subject,
  ) {
    if (subject.hasGrade) {
      return SubjectCard(
        component: subject.component!,
        accent: theme.colorScheme.primary,
      );
    } else {
      return GradeFailureCard(
        subjectState: subject,
        state: state,
        accent: theme.colorScheme.primary,
      );
    }
  }

  Widget? _loadingOrError(AppState state, AppLocalizations l10n) {
    final error = state.gradesError;
    final hasSubjects =
        state.gradeSubjects.isNotEmpty || state.grades.isNotEmpty;

    // If there's an error AND no subjects at all (neither successful nor failed),
    // show the full-screen error state.
    if (error != null && !hasSubjects) {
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

    // If we have a needsRelink status and no subjects at all, show link prompt
    if (state.classicData.status == ClassicDataStatus.needsRelink &&
        !hasSubjects) {
      return ListView(
        padding: const EdgeInsets.all(16),
        children: [
          ClassicLinkPrompt(state: state, message: l10n.classicRelinkNeeded),
        ],
      );
    }

    // Loading indicator only when no subjects are visible yet
    if ((state.gradesLoading ||
            (!state.classicData.ready &&
                state.classicSourceOverride == null)) &&
        !hasSubjects) {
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

/// Live grades-loading progress shown inside the snackbar.
class _GradesProgressSnackBar extends StatelessWidget {
  const _GradesProgressSnackBar({required this.state});

  final AppState state;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: state,
      builder: (context, _) {
        final l10n = context.l10n;
        final progress = state.gradesProgress;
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

        return LoadProgressSnackBar(
          title: l10n.gradesLoadingTitle,
          label: label,
          value: progress?.fraction,
        );
      },
    );
  }
}

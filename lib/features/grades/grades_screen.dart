import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:spigaa/app/l10n.dart';
import 'package:spigaa/core/contracts/classic_status.dart';
import 'package:spigaa/core/models/grade_subjects.dart';
import 'package:spigaa/core/models/grades.dart';
import 'package:spigaa/core/navigation.dart';
import 'package:spigaa/domain/grade_provisional.dart';
import 'package:spigaa/features/classic/classic_error_text.dart';
import 'package:spigaa/features/classic/classic_link_screen.dart';
import 'package:spigaa/features/grades/classic_grades_diagnostic_export.dart';
import 'package:spigaa/features/grades/grade_failure_card.dart';
import 'package:spigaa/features/grades/period_card.dart';
import 'package:spigaa/features/grades/subject_card.dart';
import 'package:spigaa/state/app_state.dart';
import 'package:spigaa/widgets/bottom_bar_clearance_scope.dart';
import 'package:spigaa/widgets/classic_link_prompt.dart';
import 'package:spigaa/widgets/empty_state_card.dart';
import 'package:spigaa/widgets/load_progress_snack_bar.dart';
import 'package:spigaa/widgets/responsive_content.dart';

/// One row presented by the grades screen.
///
/// Canonical classic/explicit rows keep their [GradeSubjectState]. Candidate
/// API rows keep their [ProvisionalGradeAssociation] separately and never
/// masquerade as a verified subject.
class _GradeDisplayItem {
  const _GradeDisplayItem({
    required this.component,
    required this.description,
    required this.isProvisional,
    this.subject,
    this.provisional,
    this.failure,
  });

  final GradeComponent? component;
  final String description;
  final bool isProvisional;
  final GradeSubjectState? subject;
  final ProvisionalGradeAssociation? provisional;
  final GradeSubjectState? failure;
}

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
    final loading = widget.state.gradesLoading && widget.state.homeTabIndex == _gradesTabIndex;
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

  /// Temporary local diagnostic: dumps the in-memory classic grade state
  /// without credentials, student identifiers, or raw HTML.
  Future<void> _exportClassicGradesDiagnostic(BuildContext context) async {
    final l10n = context.l10n;
    final messenger = ScaffoldMessenger.maybeOf(context);
    try {
      final location = await ClassicGradesDiagnosticExport.export(
        widget.state,
      );
      if (!mounted) return;
      messenger?.showSnackBar(
        SnackBar(content: Text(l10n.gradesDiagnosticExportSaved(location))),
      );
    } catch (_) {
      if (!mounted) return;
      messenger?.showSnackBar(
        SnackBar(content: Text(l10n.gradesDiagnosticExportFailed)),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final state = widget.state;

    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.gradesTitle),
        actions: [
          if (kDebugMode && state.classicLinked)
            IconButton(
              tooltip: l10n.gradesDiagnosticExportTooltip,
              icon: const Icon(Icons.file_download_outlined),
              onPressed: state.gradesLoading ? null : () => _exportClassicGradesDiagnostic(context),
            ),
        ],
      ),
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
          ClassicLinkPrompt(
            state: state,
            message: l10n.gradesUnlinked,
            onLinkPressed: () => Navigator.push(
              context,
              MaterialPageRoute<void>(
                builder: (_) => ClassicLinkScreen(state: state),
              ),
            ),
          ),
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
        children: [EmptyStateCard(l10n.gradesEmpty)],
      );
    }

    return ListView.builder(
      padding: EdgeInsets.fromLTRB(16, 16, 16, clearance),
      itemCount: allSubjects.length + 1,
      itemBuilder: (context, i) => i == 0
          ? PeriodCard(
              components: _periodComponents(state, allSubjects),
              provisionalCount: allSubjects.where((s) => s.isProvisional).length,
            )
          : _buildSubjectItem(context, state, theme, allSubjects[i - 1]),
    );
  }

  /// Combines canonical grades, candidate-only API grades and failures into a
  /// single ordered list.
  ///
  /// Canonical subjects are ordered by the grade instances in [AppState.grades].
  /// Candidate-only API rows follow in classic-section order. Failed subjects
  /// keep their discovery order and never produce a second card.
  ///
  /// A candidate section id is used only to pair the provisional value with a
  /// possible classic failure. It is not copied into a canonical
  /// [GradeSubjectState] and never becomes verified identity.
  List<_GradeDisplayItem> _buildAllSubjects(AppState state) {
    // If gradeSubjects is populated (new recovery-aware flow), use it.
    if (state.gradeSubjects.isNotEmpty || state.provisionalGradeAssociations.isNotEmpty) {
      final successful = state.gradeSubjects.where((s) => s.hasGrade).toList();
      final failed = state.gradeSubjects.where((s) => s.hasError && !s.hasGrade).toList();

      final emitted = <String>{};
      final items = <_GradeDisplayItem>[];
      // Preserve the order of successful subjects as they appear in grades,
      // consuming a distinct subject per grade so a shared name cannot make the
      // same row appear twice.
      for (final grade in state.grades) {
        final match = _nextGradeSubject(successful, grade, emitted);
        if (match != null) {
          emitted.add(match.courseSectionId);
          items.add(_itemFromSubject(match));
        }
      }
      // Add any successful subjects not in grades (shouldn't happen, but safe).
      for (final subject in successful) {
        if (emitted.add(subject.courseSectionId)) {
          items.add(_itemFromSubject(subject));
        }
      }

      // Candidate-only API rows stay separate from canonical grade subjects.
      for (final association in state.provisionalGradeAssociations) {
        final sectionId = association.candidateSectionId;
        if (emitted.contains(sectionId)) continue;
        final canonical = state.gradeSubjects
            .where((subject) => subject.courseSectionId == sectionId)
            .firstOrNull;
        // A canonical component already owns this section (classic success or
        // an explicitly identified REST record). Never show both.
        if (canonical != null && canonical.component != null) continue;

        emitted.add(sectionId);
        items.add(
          _GradeDisplayItem(
            component: association.record.toProvisionalComponent(
              fallbackDescription: association.candidateDescription,
            ),
            description: association.candidateDescription,
            isProvisional: true,
            provisional: association,
            failure: canonical != null && canonical.hasError ? canonical : null,
          ),
        );
      }

      // Failed subjects: preserve the order they were discovered. Re-check the
      // emitted ids so no subject can be rendered twice. A candidate paired
      // with its failure is rendered by the candidate item above.
      failed.removeWhere((s) => emitted.contains(s.courseSectionId));
      for (final subject in failed) {
        items.add(
          _GradeDisplayItem(
            component: null,
            description: subject.description,
            isProvisional: false,
            subject: subject,
          ),
        );
      }

      return items;
    }

    // Backward compatibility: build display items from the grades list
    // directly. Candidate associations cannot exist without canonical subject
    // state in this compatibility path.
    return state.grades
        .map(
          (grade) => _GradeDisplayItem(
            component: grade,
            description: grade.description,
            isProvisional: false,
          ),
        )
        .toList();
  }

  _GradeDisplayItem _itemFromSubject(GradeSubjectState subject) {
    return _GradeDisplayItem(
      component: subject.component!,
      description: subject.description,
      isProvisional: subject.isProvisional,
      subject: subject,
      failure: subject.hasError ? subject : null,
    );
  }

  /// Components used by the explicitly provisional period summary.
  ///
  /// Canonical grades remain in [AppState.grades]. Candidate API components are
  /// appended only for presentation and the period card marks the summary as
  /// provisional.
  List<GradeComponent> _periodComponents(
    AppState state,
    List<_GradeDisplayItem> items,
  ) {
    final components = <GradeComponent>[...state.grades];
    for (final item in items) {
      if (item.provisional == null) continue;
      final component = item.component;
      if (component == null) continue;
      components.add(component);
    }
    return List<GradeComponent>.unmodifiable(components);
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
    _GradeDisplayItem item,
  ) {
    final component = item.component;
    final failure = item.failure;
    if (component != null) {
      final gradeCard = SubjectCard(
        component: component,
        accent: theme.colorScheme.primary,
        isProvisional: item.isProvisional,
        displayDescription: item.description,
      );
      if (failure == null) return gradeCard;
      return Column(
        children: [
          gradeCard,
          GradeFailureCard(
            subjectState: failure,
            state: state,
            accent: theme.colorScheme.primary,
          ),
        ],
      );
    }

    final subject = item.subject ?? failure;
    if (subject == null) return const SizedBox.shrink();
    return GradeFailureCard(
      subjectState: subject,
      state: state,
      accent: theme.colorScheme.primary,
    );
  }

  Widget? _loadingOrError(AppState state, AppLocalizations l10n) {
    final error = state.gradesError;
    final hasSubjects =
        state.gradeSubjects.isNotEmpty ||
        state.grades.isNotEmpty ||
        state.provisionalGradeAssociations.isNotEmpty;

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
              onLinkPressed: () => Navigator.push(
                context,
                MaterialPageRoute<void>(
                  builder: (_) => ClassicLinkScreen(state: state),
                ),
              ),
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
    if (state.classicData.status == ClassicDataStatus.needsRelink && !hasSubjects) {
      return ListView(
        padding: const EdgeInsets.all(16),
        children: [
          ClassicLinkPrompt(
            state: state,
            message: l10n.classicRelinkNeeded,
            onLinkPressed: () => Navigator.push(
              context,
              MaterialPageRoute<void>(
                builder: (_) => ClassicLinkScreen(state: state),
              ),
            ),
          ),
        ],
      );
    }

    // Loading indicator only when no subjects are visible yet
    if ((state.gradesLoading ||
            (!state.classicData.ready && state.classicSourceOverride == null)) &&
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

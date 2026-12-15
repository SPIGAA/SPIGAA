import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../app/l10n.dart';
import '../../core/models/classic.dart';
import '../../data/classic/classic_errors.dart';
import '../../state/app_state.dart';
import '../../widgets/classic_link_prompt.dart';
import '../../widgets/empty_state_card.dart';
import '../../widgets/load_progress_snack_bar.dart';
import '../../widgets/responsive_content.dart';
import '../classic/classic_content_controller.dart';
import '../classic/classic_data_controller.dart';
import '../classic/classic_error_text.dart';
import '../courses/class_detail_screen.dart';
import '../home/home_shell.dart';
import 'subject_attendance_card.dart';

/// App-wide attendance summary: every current class on one screen.
///
/// Rows load progressively from SIGAA, reusing the same
/// "Frequência" parser as the per-class tab. The screen stays lazy: [active]
/// flips true only when the destination is selected, so opening the app does
/// not start one class-page request per subject.
class AttendanceScreen extends StatefulWidget {
  const AttendanceScreen({
    super.key,
    required this.state,
    required this.active,
  });

  final AppState state;

  /// Whether this destination is currently selected in the home shell.
  final bool active;

  @override
  State<AttendanceScreen> createState() => _AttendanceScreenState();
}

class _AttendanceScreenState extends State<AttendanceScreen> {
  ScaffoldFeatureController<SnackBar, SnackBarClosedReason>? _progressSnackBar;
  bool _snackBarPending = false;
  bool _snackBarDismissed = false;
  late bool _lastLinked = widget.state.classicLinked;

  ClassicContentController get _content => widget.state.classicContent;

  @override
  void initState() {
    super.initState();
    widget.state.addListener(_onStateChanged);
    _content.addListener(_onContentChanged);
    // Deferred: starting a fetch notifies the shared controller, which can
    // rebuild other listeners that are still being mounted this frame.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _maybeLoad();
      _syncProgressSnackBar();
    });
  }

  @override
  void didUpdateWidget(covariant AttendanceScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.state != widget.state) {
      oldWidget.state.removeListener(_onStateChanged);
      oldWidget.state.classicContent.removeListener(_onContentChanged);
      widget.state.addListener(_onStateChanged);
      _content.addListener(_onContentChanged);
      _lastLinked = widget.state.classicLinked;
      _progressSnackBar?.close();
      _progressSnackBar = null;
      _snackBarPending = false;
      _snackBarDismissed = false;
    }
    if (!oldWidget.active && widget.active) _maybeLoad();
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _syncProgressSnackBar(),
    );
  }

  @override
  void dispose() {
    widget.state.removeListener(_onStateChanged);
    _content.removeListener(_onContentChanged);
    _progressSnackBar?.close();
    super.dispose();
  }

  /// Lazy by design: never touches the network until this destination is
  /// selected and the site is linked. `ensure` is idempotent, so repeated
  /// pulses (shell rebuilds, AppState notifications) join the same load.
  void _maybeLoad() {
    if (!widget.active || !widget.state.classicLinked) return;
    unawaited(_content.ensureAttendance());
  }

  void _onStateChanged() {
    if (!mounted) return;
    final linked = widget.state.classicLinked;
    final linkedChanged = linked != _lastLinked;
    _lastLinked = linked;
    // Rebuild for status changes too: the body renders a re-link prompt from
    // `classicData.status` even when cached attendance rows are still present.
    if (linkedChanged || linked) setState(() {});
    if (linked) {
      if (widget.active) _maybeLoad();
    } else {
      _syncProgressSnackBar();
    }
  }

  void _onContentChanged() {
    if (!mounted) return;
    setState(() {});
    _syncProgressSnackBar();
  }

  /// Shows one long-lived snackbar while subjects load and closes it when the
  /// load ends or the Attendance destination is no longer selected.
  void _syncProgressSnackBar() {
    if (!mounted) return;
    final loading = _content.attendanceLoading && widget.active;
    if (loading) {
      if (_progressSnackBar != null || _snackBarPending || _snackBarDismissed) {
        return;
      }
      _snackBarPending = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _snackBarPending = false;
        if (!mounted || !_content.attendanceLoading || !widget.active) return;
        final messenger = ScaffoldMessenger.maybeOf(context);
        if (messenger == null) return;
        final controller = messenger.showSnackBar(
          SnackBar(
            duration: const Duration(hours: 1),
            content: _AttendanceProgressSnackBar(controller: _content),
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

  Future<void> _refresh() {
    if (!widget.state.classicLinked) return Future<void>.value();
    return _content.refreshAttendance();
  }

  void _openSubject(SubjectAttendance subject) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => ClassDetailScreen(
          state: widget.state,
          courseSection: subject.courseSection,
          initialTab: ClassDetailScreen.attendanceTabIndex,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Scaffold(
      appBar: AppBar(title: Text(l10n.attendanceTitle)),
      body: RefreshIndicator(
        onRefresh: _refresh,
        child: ResponsiveContent(maxWidth: 960, child: _body(l10n)),
      ),
    );
  }

  Widget _body(AppLocalizations l10n) {
    // Use dynamic bottom bar clearance so the last card stops cleanly
    // above the floating nav pill. The clearance already includes the
    // pill height + bottom inset/gap.
    final clearance = BottomBarClearanceScope.of(context);

    if (!widget.state.classicLinked) {
      return ListView(
        padding: EdgeInsets.fromLTRB(16, 16, 16, clearance),
        children: [
          ClassicLinkPrompt(
            state: widget.state,
            message: l10n.attendanceUnlinked,
          ),
        ],
      );
    }

    final error = _content.attendanceError;
    final loading = _content.attendanceLoading;
    final subjects = _content.attendance ?? const <SubjectAttendance>[];

    // A dead session wins over cached/partial rows: retries and refreshes
    // cannot succeed until the portal is re-linked.
    if (subjects.isEmpty &&
        widget.state.classicData.status == ClassicDataStatus.needsRelink) {
      return ListView(
        padding: const EdgeInsets.all(16),
        children: [
          ClassicLinkPrompt(
            state: widget.state,
            message: l10n.classicRelinkNeeded,
          ),
        ],
      );
    }

    if (subjects.isEmpty) {
      if (loading) {
        return ListView(
          children: const [
            SizedBox(
              height: 240,
              child: Center(child: CircularProgressIndicator()),
            ),
          ],
        );
      }
      if (error == null && _content.attendance == null) {
        // Inactive destinations stay mounted inside the shell's IndexedStack;
        // avoid an animating spinner (and any fetch) until selected.
        if (!widget.active) return const SizedBox.shrink();
        return ListView(
          children: const [
            SizedBox(
              height: 240,
              child: Center(child: CircularProgressIndicator()),
            ),
          ],
        );
      }
      if (error != null) return _errorBody(error, l10n);
      return ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (_content.attendanceCacheIsStale)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Text(
                Localizations.localeOf(context).languageCode == 'en'
                    ? 'Showing saved attendance; it may be out of date.'
                    : 'Exibindo frequência salva; ela pode estar desatualizada.',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
          EmptyStateCard(l10n.coursesEmpty),
        ],
      );
    }

    // A per-subject page can fail with a dead session while the summary itself
    // succeeded. Promote that to the same re-link prompt the old screen showed
    // instead of leaving rows with a generic retry that cannot work.
    if (_content.attendanceNeedsRelink) {
      for (final subject in subjects) {
        final rowError = subject.error;
        if (rowError != null && classicNeedsRelink(rowError)) {
          return _errorBody(rowError, l10n);
        }
      }
    }

    return ListView(
      padding: EdgeInsets.fromLTRB(16, 16, 16, clearance),
      children: [
        if (error != null)
          _InlineError(state: widget.state, error: error, onRetry: _refresh)
        else if (widget.state.classicData.status == ClassicDataStatus.needsRelink)
          _InlineError(
            state: widget.state,
            error: const ClassicNeedsRelinkException(),
            onRetry: _refresh,
          ),
        if (_content.attendanceCacheIsStale ||
            subjects.any(
              (subject) => subject.error != null && subject.absences != null,
            ))
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Text(
              (Localizations.localeOf(context).languageCode == 'en'
                  ? (error != null ||
                          subjects.any(
                            (subject) =>
                                subject.error != null && subject.absences != null,
                          )
                        ? 'Some attendance data could not be refreshed; showing saved values.'
                        : 'Showing saved attendance; it may be out of date.')
                  : (error != null ||
                          subjects.any(
                            (subject) =>
                                subject.error != null && subject.absences != null,
                          )
                        ? 'Não foi possível atualizar algumas frequências; exibindo os dados salvos.'
                        : 'Exibindo frequência salva; ela pode estar desatualizada.')),
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        for (final subject in subjects)
          SubjectAttendanceCard(
            subject: subject,
            retrying: _content.attendanceRetrying.contains(
              subject.courseSection.courseSectionId,
            ),
            onTap: () => _openSubject(subject),
            onRetry: () => _content.retryAttendance(subject.courseSection),
          ),
      ],
    );
  }

  Widget _errorBody(Object error, AppLocalizations l10n) {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        if (classicNeedsRelink(error))
          ClassicLinkPrompt(
            state: widget.state,
            message: classicErrorText(error, l10n),
          )
        else ...[
          EmptyStateCard(classicErrorText(error, l10n)),
          const SizedBox(height: 16),
          FilledButton.tonal(
            onPressed: _refresh,
            child: Text(l10n.retryButton),
          ),
        ],
      ],
    );
  }
}

class _AttendanceProgressSnackBar extends StatelessWidget {
  const _AttendanceProgressSnackBar({required this.controller});

  final ClassicContentController controller;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        final progress = controller.attendanceProgress;
        final l10n = context.l10n;
        final total = progress?.total ?? 0;
        final completed = progress?.completed ?? 0;
        final subject = progress?.currentSubject;

        final String label;
        if (total == 0) {
          label = l10n.loadingGeneric;
        } else if (subject != null && subject.isNotEmpty) {
          final current = completed < total ? completed + 1 : total;
          label = l10n.attendanceLoadingSubject(subject, current, total);
        } else {
          label = l10n.attendanceLoadingCount(completed, total);
        }

        return LoadProgressSnackBar(
          title: l10n.attendanceLoadingTitle,
          label: label,
          value: progress?.fraction ?? 0,
        );
      },
    );
  }
}

class _InlineError extends StatelessWidget {
  const _InlineError({
    required this.state,
    required this.error,
    required this.onRetry,
  });

  final AppState state;
  final Object error;
  final Future<void> Function() onRetry;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: classicNeedsRelink(error)
          ? ClassicLinkPrompt(
              state: state,
              message: classicErrorText(error, l10n),
            )
          : Column(
              children: [
                EmptyStateCard(classicErrorText(error, l10n)),
                const SizedBox(height: 12),
                FilledButton.tonal(
                  onPressed: onRetry,
                  child: Text(l10n.retryButton),
                ),
              ],
            ),
    );
  }
}

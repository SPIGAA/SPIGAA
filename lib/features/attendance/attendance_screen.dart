import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../app/l10n.dart';
import '../../core/models/classic.dart';
import '../../data/classic/classic.dart';
import '../../state/app_state.dart';
import '../../widgets/classic_link_prompt.dart';
import '../../widgets/empty_state_card.dart';
import '../../widgets/load_progress_snack_bar.dart';
import '../../widgets/responsive_content.dart';
import '../classic/classic_error_text.dart';
import '../courses/class_detail_screen.dart';
import 'subject_attendance_card.dart';

/// App-wide attendance summary: every current class on one screen.
///
/// Rows load progressively from the classic site, reusing the same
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
  late final ClassicApi _api = ClassicApi(widget.state.classicSource);

  List<SubjectAttendance> _subjects = const [];
  final Set<String> _retrying = {};
  final ValueNotifier<AttendanceLoadProgress?> _progress = ValueNotifier(null);
  ScaffoldFeatureController<SnackBar, SnackBarClosedReason>? _progressSnackBar;
  bool _snackBarPending = false;
  bool _snackBarDismissed = false;
  Object? _fatalError;
  bool _loading = false;
  bool _attempted = false;
  int _request = 0;

  @override
  void initState() {
    super.initState();
    widget.state.addListener(_onStateChanged);
    _maybeLoad();
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _syncProgressSnackBar(),
    );
  }

  @override
  void didUpdateWidget(covariant AttendanceScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.state != widget.state) {
      oldWidget.state.removeListener(_onStateChanged);
      widget.state.addListener(_onStateChanged);
    }
    if (!oldWidget.active && widget.active) _maybeLoad();
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _syncProgressSnackBar(),
    );
  }

  @override
  void dispose() {
    widget.state.removeListener(_onStateChanged);
    _progressSnackBar?.close();
    _progress.dispose();
    _request++;
    super.dispose();
  }

  void _maybeLoad() {
    if (!widget.active || !widget.state.classicLinked || _loading) return;
    if (!_attempted) {
      unawaited(_load());
      return;
    }
    final error = _fatalError;
    if (error != null &&
        classicNeedsRelink(error) &&
        (widget.state.classicSourceOverride != null ||
            widget.state.classicData.ready)) {
      unawaited(_load());
    }
  }

  void _onStateChanged() {
    if (!mounted) return;
    if (!widget.state.classicLinked) {
      if (_attempted ||
          _subjects.isNotEmpty ||
          _fatalError != null ||
          _loading) {
        setState(_clear);
        _syncProgressSnackBar();
      }
      return;
    }
    _maybeLoad();
  }

  void _clear() {
    _request++;
    _loading = false;
    _attempted = false;
    _subjects = const [];
    _progress.value = null;
    _fatalError = null;
    _retrying.clear();
  }

  /// Shows one long-lived snackbar while subjects load and closes it when the
  /// load ends or the Attendance destination is no longer selected.
  void _syncProgressSnackBar() {
    if (!mounted) return;
    final loading = _loading && widget.active;
    if (loading) {
      if (_progressSnackBar != null || _snackBarPending || _snackBarDismissed) {
        return;
      }
      _snackBarPending = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _snackBarPending = false;
        if (!mounted || !_loading || !widget.active) return;
        final messenger = ScaffoldMessenger.maybeOf(context);
        if (messenger == null) return;
        final controller = messenger.showSnackBar(
          SnackBar(
            duration: const Duration(hours: 1),
            content: _AttendanceProgressSnackBar(progress: _progress),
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

  Future<void> _load() async {
    if (!widget.state.classicLinked) return;
    final request = ++_request;
    final loaded = <SubjectAttendance>[];
    setState(() {
      _loading = true;
      _attempted = true;
      _fatalError = null;
      _progress.value = null;
      _retrying.clear();
    });
    _syncProgressSnackBar();

    try {
      final result = await _api.attendanceSummary(
        onProgress: (progress) {
          if (!mounted || request != _request) return;
          _progress.value = progress;
        },
        onSubjectLoaded: (subject) {
          if (!mounted || request != _request) return;
          loaded.add(subject);
          setState(() => _subjects = List.unmodifiable(loaded));
        },
      );
      if (!mounted || request != _request) return;
      setState(() {
        _subjects = List.unmodifiable(result);
        _loading = false;
      });
      _syncProgressSnackBar();
    } on ClassicNeedsRelinkException catch (error) {
      if (!mounted || request != _request) return;
      setState(() {
        _fatalError = error;
        _loading = false;
      });
      _syncProgressSnackBar();
    } catch (error) {
      if (!mounted || request != _request) return;
      setState(() {
        _fatalError = error;
        _loading = false;
      });
      _syncProgressSnackBar();
    }
  }

  Future<void> _retry(SubjectAttendance subject) async {
    final id = subject.courseSection.courseSectionId;
    if (_retrying.contains(id)) return;
    final request = _request;
    setState(() => _retrying.add(id));
    try {
      final updated = await _api.attendanceFor(subject.courseSection);
      if (!mounted || request != _request) return;
      setState(() {
        _subjects = [
          for (final item in _subjects)
            if (item.courseSection.courseSectionId == id) updated else item,
        ];
      });
    } on ClassicNeedsRelinkException catch (error) {
      if (!mounted || request != _request) return;
      setState(() => _fatalError = error);
    } catch (error) {
      if (!mounted || request != _request) return;
      setState(() {
        _subjects = [
          for (final item in _subjects)
            if (item.courseSection.courseSectionId == id)
              SubjectAttendance(
                courseSection: subject.courseSection,
                error: error,
              )
            else
              item,
        ];
      });
    } finally {
      if (mounted && request == _request) {
        setState(() => _retrying.remove(id));
      }
    }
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
        onRefresh: _load,
        child: ResponsiveContent(maxWidth: 960, child: _body(l10n)),
      ),
    );
  }

  Widget _body(AppLocalizations l10n) {
    if (!widget.state.classicLinked) {
      return ListView(
        padding: const EdgeInsets.all(16),
        children: [
          ClassicLinkPrompt(
            state: widget.state,
            message: l10n.attendanceUnlinked,
          ),
        ],
      );
    }

    final error = _fatalError;
    if (_subjects.isEmpty) {
      if (_loading) {
        return ListView(
          children: const [
            SizedBox(
              height: 240,
              child: Center(child: CircularProgressIndicator()),
            ),
          ],
        );
      }
      if (!_attempted) {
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
        children: [EmptyStateCard(l10n.coursesEmpty)],
      );
    }

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
      children: [
        if (error != null)
          _InlineError(state: widget.state, error: error, onRetry: _load),
        for (final subject in _subjects)
          SubjectAttendanceCard(
            subject: subject,
            retrying: _retrying.contains(subject.courseSection.courseSectionId),
            onTap: () => _openSubject(subject),
            onRetry: () => _retry(subject),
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
          FilledButton.tonal(onPressed: _load, child: Text(l10n.retryButton)),
        ],
      ],
    );
  }
}

class _AttendanceProgressSnackBar extends StatelessWidget {
  const _AttendanceProgressSnackBar({required this.progress});

  final ValueNotifier<AttendanceLoadProgress?> progress;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<AttendanceLoadProgress?>(
      valueListenable: progress,
      builder: (context, progress, _) {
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

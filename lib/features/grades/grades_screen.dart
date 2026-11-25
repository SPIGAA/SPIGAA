import 'dart:async';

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
class GradesScreen extends StatefulWidget {
  const GradesScreen({super.key, required this.state});

  final AppState state;

  @override
  State<GradesScreen> createState() => _GradesScreenState();
}

class _GradesScreenState extends State<GradesScreen> {
  static const int _gradesTabIndex = 2;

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
    final components = widget.state.grades;

    return Scaffold(
      appBar: AppBar(title: Text(l10n.gradesTitle)),
      body: RefreshIndicator(
        onRefresh: widget.state.refresh,
        child: ResponsiveContent(
          maxWidth: 960,
          child: _body(widget.state, l10n, theme, components),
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

/// Live grades-loading progress shown inside the snackbar.
class _GradesProgressSnackBar extends StatelessWidget {
  const _GradesProgressSnackBar({required this.state});

  final AppState state;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final baseStyle = DefaultTextStyle.of(context).style;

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

        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              l10n.gradesLoadingTitle,
              style: baseStyle.copyWith(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 2),
            Text(label, style: baseStyle),
            const SizedBox(height: 8),
            LinearProgressIndicator(
              value: progress?.fraction,
              minHeight: 4,
              borderRadius: BorderRadius.circular(4),
              color: theme.colorScheme.inversePrimary,
              backgroundColor: theme.colorScheme.onInverseSurface.withValues(
                alpha: 0.2,
              ),
            ),
          ],
        );
      },
    );
  }
}

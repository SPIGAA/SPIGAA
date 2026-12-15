import 'package:material_ui/material_ui.dart';

import '../../app/l10n.dart';
import '../../state/app_state.dart';
import '../../widgets/classic_link_prompt.dart';
import '../../widgets/empty_state_card.dart';
import '../../widgets/responsive_content.dart';
import '../classic/classic_error_text.dart';
import '../classic/classic_data_controller.dart';
import '../home/home_shell.dart';
import 'class_detail_screen.dart';
import 'course_card.dart';

/// Courses: classes enrolled in the current period, straight from the
/// portal's "Componente Curricular" table (one portal fetch — the same page
/// feeds the Home news card).
class CoursesScreen extends StatefulWidget {
  const CoursesScreen({super.key, required this.state});

  final AppState state;

  @override
  State<CoursesScreen> createState() => _CoursesScreenState();
}

class _CoursesScreenState extends State<CoursesScreen> {
  late bool _lastLinked = widget.state.classicLinked;

  @override
  void initState() {
    super.initState();
    widget.state.addListener(_onStateChanged);
    widget.state.classicContent.addListener(_onContentChanged);
    // Deferred: starting a fetch notifies the shared controller, which can
    // rebuild other listeners that are still being mounted this frame.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (widget.state.classicLinked) {
        widget.state.classicContent.ensureCourses();
      }
    });
  }

  @override
  void dispose() {
    widget.state.removeListener(_onStateChanged);
    widget.state.classicContent.removeListener(_onContentChanged);
    super.dispose();
  }

  /// On every AppState move (link, warm-up, relink, logout) the controller is
  /// asked for its data again; `ensure` is idempotent and joins in-flight
  /// work, so this reloads only when an invalidation cleared the cache.
  void _onStateChanged() {
    if (!mounted) return;
    final linked = widget.state.classicLinked;
    final linkedChanged = linked != _lastLinked;
    _lastLinked = linked;
    // Rebuild for status changes too: the body renders a re-link prompt from
    // `classicData.status` even when cached courses are still present.
    if (linkedChanged || linked) setState(() {});
    if (linked) widget.state.classicContent.ensureCourses();
  }

  void _onContentChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _refresh() {
    if (!widget.state.classicLinked) return Future<void>.value();
    return widget.state.classicContent.refreshCourses();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Scaffold(
      appBar: AppBar(title: Text(l10n.coursesTitle)),
      body: RefreshIndicator(
        onRefresh: _refresh,
        child: ResponsiveContent(maxWidth: 960, child: _body(context, l10n)),
      ),
    );
  }

  Widget _body(BuildContext context, AppLocalizations l10n) {
    if (!widget.state.classicLinked) {
      return ListView(
        padding: const EdgeInsets.all(16),
        children: [
          ClassicLinkPrompt(state: widget.state, message: l10n.coursesUnlinked),
        ],
      );
    }

    final content = widget.state.classicContent;
    final error = content.coursesError;
    final courseSections = content.courses;

    // A dead session wins over cached rows: a retry cannot work until the
    // portal is re-linked.
    if (courseSections == null &&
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

    if (error != null && courseSections == null) {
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

    if (courseSections == null) {
      return ListView(
        children: const [
          SizedBox(
            height: 240,
            child: Center(child: CircularProgressIndicator()),
          ),
        ],
      );
    }
    if (courseSections.isEmpty) {
      return ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (error != null || content.coursesCacheIsStale)
            _savedDataNotice(context, refreshFailed: error != null),
          EmptyStateCard(l10n.coursesEmpty),
        ],
      );
    }

    // Use dynamic bottom bar clearance so the last card stops cleanly
    // above the floating nav pill. The clearance already includes the
    // pill height + bottom inset/gap.
    final clearance = BottomBarClearanceScope.of(context);

    return ListView.builder(
      padding: EdgeInsets.fromLTRB(16, 16, 16, clearance),
      itemCount: courseSections.length +
          (error != null || content.coursesCacheIsStale ? 1 : 0),
      itemBuilder: (context, index) {
        final showNotice = error != null || content.coursesCacheIsStale;
        if (showNotice && index == 0) {
          return _savedDataNotice(context, refreshFailed: error != null);
        }
        final courseSection = courseSections[index - (showNotice ? 1 : 0)];
        return CourseCard(
          key: ValueKey('course-card-${courseSection.courseSectionId}'),
          courseSection: courseSection,
          onTap: () => Navigator.push(
            context,
            MaterialPageRoute(
              builder: (_) => ClassDetailScreen(
                state: widget.state,
                courseSection: courseSection,
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _savedDataNotice(
    BuildContext context, {
    required bool refreshFailed,
  }) =>
      Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Text(
          (Localizations.localeOf(context).languageCode == 'en'
              ? (refreshFailed
                    ? 'Showing saved data; SIGAA could not be refreshed.'
                    : 'Showing saved data; it may be out of date.')
              : (refreshFailed
                    ? 'Exibindo dados salvos; não foi possível atualizar o SIGAA.'
                    : 'Exibindo dados salvos; eles podem estar desatualizados.')),
          style: Theme.of(context).textTheme.bodySmall,
        ),
      );
}

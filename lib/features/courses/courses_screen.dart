import 'package:material_ui/material_ui.dart';
import 'package:spigaa/app/l10n.dart';
import 'package:spigaa/core/contracts/classic_status.dart';
import 'package:spigaa/features/classic/classic_error_text.dart';
import 'package:spigaa/features/classic/classic_link_screen.dart';
import 'package:spigaa/features/courses/class_detail_screen.dart';
import 'package:spigaa/features/courses/course_card.dart';
import 'package:spigaa/state/app_state.dart';
import 'package:spigaa/widgets/bottom_bar_clearance_scope.dart';
import 'package:spigaa/widgets/classic_link_prompt.dart';
import 'package:spigaa/widgets/empty_state_card.dart';
import 'package:spigaa/widgets/responsive_content.dart';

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
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      if (widget.state.classicLinked) {
        await widget.state.classicContent.ensureCourses();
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
  Future<void> _onStateChanged() async {
    if (!mounted) return;
    final linked = widget.state.classicLinked;
    final linkedChanged = linked != _lastLinked;
    _lastLinked = linked;
    // Rebuild for status changes too: the body renders a re-link prompt from
    // `classicData.status` even when cached courses are still present.
    if (linkedChanged || linked) setState(() {});
    if (linked) await widget.state.classicContent.ensureCourses();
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
          ClassicLinkPrompt(
            state: widget.state,
            message: l10n.coursesUnlinked,
            onLinkPressed: () => Navigator.push(
              context,
              MaterialPageRoute<void>(
                builder: (_) => ClassicLinkScreen(state: widget.state),
              ),
            ),
          ),
        ],
      );
    }

    final content = widget.state.classicContent;
    final error = content.coursesError;
    final courseSections = content.courses;

    // A dead session wins over cached rows: a retry cannot work until the
    // portal is re-linked.
    if (widget.state.classicData.status == ClassicDataStatus.needsRelink) {
      return ListView(
        padding: const EdgeInsets.all(16),
        children: [
          ClassicLinkPrompt(
            state: widget.state,
            message: l10n.classicRelinkNeeded,
            onLinkPressed: () => Navigator.push(
              context,
              MaterialPageRoute<void>(
                builder: (_) => ClassicLinkScreen(state: widget.state),
              ),
            ),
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
              onLinkPressed: () => Navigator.push(
                context,
                MaterialPageRoute<void>(
                  builder: (_) => ClassicLinkScreen(state: widget.state),
                ),
              ),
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
        children: [EmptyStateCard(l10n.coursesEmpty)],
      );
    }

    // Use dynamic bottom bar clearance so the last card stops cleanly
    // above the floating nav pill. The clearance already includes the
    // pill height + bottom inset/gap.
    final clearance = BottomBarClearanceScope.of(context);

    return ListView.builder(
      padding: EdgeInsets.fromLTRB(16, 16, 16, clearance),
      itemCount: courseSections.length,
      itemBuilder: (context, index) {
        final courseSection = courseSections[index];
        return CourseCard(
          key: ValueKey('course-card-${courseSection.courseSectionId}'),
          courseSection: courseSection,
          onTap: () => Navigator.push(
            context,
            MaterialPageRoute<void>(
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
}

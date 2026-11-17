import 'package:material_ui/material_ui.dart';

import '../../app/l10n.dart';
import '../../data/classic/classic.dart';
import '../../models.dart';
import '../../state/app_state.dart';
import '../../widgets/classic_link_prompt.dart';
import '../../widgets/empty_state_card.dart';
import '../../widgets/responsive_content.dart';
import '../classic/classic_data_controller.dart';
import '../classic/classic_error_text.dart';
import 'class_detail_screen.dart';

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
  late final ClassicApi _api = ClassicApi(widget.state.classicSource);

  List<CourseSection>? _courseSections;
  Object? _error;
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    widget.state.addListener(_onStateChanged);
    _load();
  }

  @override
  void dispose() {
    widget.state.removeListener(_onStateChanged);
    super.dispose();
  }

  /// The first load can outlive (or precede) link/warm-up state changes:
  /// retry whenever AppState moves and we still have nothing.
  void _onStateChanged() {
    final relinkCompleted =
        widget.state.classicData.status == ClassicDataStatus.ready &&
        _error != null &&
        classicNeedsRelink(_error!);
    if (widget.state.classicLinked &&
        !_loading &&
        ((_courseSections == null && _error == null) || relinkCompleted)) {
      _load();
    }
  }

  Future<void> _load() async {
    if (!widget.state.classicLinked) {
      setState(() {
        _courseSections = null;
        _error = null;
        _loading = false;
      });
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final courseSections = await _api.courseSections();
      if (!mounted) return;
      setState(() {
        _courseSections = courseSections;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e;
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Scaffold(
      appBar: AppBar(title: Text(l10n.coursesTitle)),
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
          ClassicLinkPrompt(state: widget.state, message: l10n.coursesUnlinked),
        ],
      );
    }

    final error = _error;
    if (error != null && _courseSections == null) {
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

    final courseSections = _courseSections;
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

    return ListView.builder(
      padding: const EdgeInsets.symmetric(vertical: 8),
      itemCount: courseSections.length,
      itemBuilder: (context, index) {
        final courseSection = courseSections[index];
        final details = [
          if (courseSection.location != null) courseSection.location!,
          if (courseSection.scheduleText != null) courseSection.scheduleText!,
        ].join(' • ');
        return ListTile(
          title: Text(courseSection.name),
          subtitle: details.isEmpty ? null : Text(details),
          trailing: const Icon(Icons.chevron_right),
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
}

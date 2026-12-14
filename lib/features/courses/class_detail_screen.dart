import 'package:material_ui/material_ui.dart';
import 'package:html/dom.dart' hide Text;

import '../../app/l10n.dart';
import '../../core/contracts/classic_status.dart';
import '../../data/classic/classic.dart';
import '../../models.dart';
import '../../state/app_state.dart';
import '../../widgets/classic_link_prompt.dart';
import '../../widgets/empty_state_card.dart';
import '../../widgets/responsive_content.dart';
import '../classic/classic_error_text.dart';
import '../classic/classic_link_screen.dart';
import 'class_news_tab.dart';
import 'participants_tab.dart';
import 'principal_tab.dart';
import 'quizzes_tab.dart';
import 'tasks_tab.dart';
import 'attendance_tab.dart';

/// One class with the SIGAA tabs: Principal, Participants, News,
/// Attendance, Tasks, and Quizzes. Attendance is read-only; quiz attempts are
/// opened here but start and send only after explicit user confirmation.
///
/// The base page is fetched once (portal command link → JSF POST); each tab
/// then opens its submenu from it. Reopening the flow after an expired
/// session is offered through [ClassicLinkPrompt]. The TabBar is scrollable so
/// all six labels remain accessible.
class ClassDetailScreen extends StatefulWidget {
  const ClassDetailScreen({
    super.key,
    required this.state,
    required this.courseSection,
    this.initialTab = 0,
  });

  /// Number of tabs in the class detail.
  static const int tabCount = 6;

  /// Position of the Attendance tab in the class detail's TabBar.
  static const int attendanceTabIndex = 3;

  final AppState state;
  final CourseSection courseSection;

  /// Tab shown when the screen opens; used by the app-wide Attendance summary.
  final int initialTab;

  @override
  State<ClassDetailScreen> createState() => _ClassDetailScreenState();
}

class _ClassDetailScreenState extends State<ClassDetailScreen>
    with TickerProviderStateMixin {
  late final ClassicApi _api = ClassicApi(widget.state.classicSource);
  late final TabController _tab = TabController(
    length: ClassDetailScreen.tabCount,
    vsync: this,
    initialIndex: widget.initialTab
        .clamp(0, ClassDetailScreen.tabCount - 1)
        .toInt(),
  );

  Document? _base;
  Object? _error;

  @override
  void initState() {
    super.initState();
    widget.state.addListener(_onStateChanged);
    _load();
  }

  void _onStateChanged() {
    if (widget.state.classicLinked &&
        widget.state.classicData.status == ClassicDataStatus.ready &&
        _error != null &&
        classicNeedsRelink(_error!)) {
      _load();
    }
  }

  @override
  void dispose() {
    widget.state.removeListener(_onStateChanged);
    _tab.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    if (!widget.state.classicLinked) {
      setState(() => _error = const ClassicNeedsRelinkException());
      return;
    }
    setState(() => _error = null);
    try {
      final doc = await _api.openCourseSection(
        widget.courseSection.courseSectionId,
      );
      if (!mounted) return;
      setState(() => _base = doc);
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final base = _base;
    final showTabs = base != null && _error == null;

    return Scaffold(
      appBar: AppBar(
        title: Text(widget.courseSection.name),
        bottom: showTabs
            ? TabBar(
                controller: _tab,
                isScrollable: true,
                tabs: [
                  Tab(text: l10n.classTabLessons),
                  Tab(text: l10n.classTabParticipants),
                  Tab(text: l10n.classTabNews),
                  Tab(text: l10n.classTabAttendance),
                  Tab(text: l10n.classTabTasks),
                  Tab(text: l10n.classTabQuizzes),
                ],
              )
            : null,
      ),
      body: ResponsiveContent(
        maxWidth: 1120,
        child: showTabs
            ? TabBarView(
                controller: _tab,
                children: [
                  PrincipalTab(api: _api, base: base),
                  ParticipantsTab(api: _api, base: base),
                  ClassNewsTab(api: _api, base: base, state: widget.state),
                  AttendanceTab(api: _api, base: base),
                  TasksTab(state: widget.state, api: _api, base: base),
                  QuizzesTab(api: _api, base: base),
                ],
              )
            : _body(l10n),
      ),
    );
  }

  Widget _body(AppLocalizations l10n) {
    final error = _error;
    if (error == null) {
      return const Center(child: CircularProgressIndicator());
    }
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        if (classicNeedsRelink(error))
          ClassicLinkPrompt(
            state: widget.state,
            message: classicErrorText(error, l10n),
            onLinkPressed: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => ClassicLinkScreen(state: widget.state)),
            ),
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

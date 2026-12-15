import 'package:material_ui/material_ui.dart';
import 'package:html/dom.dart' hide Text;

import '../../app/l10n.dart';
import '../../data/classic/classic.dart';
import '../../data/classic/classic_errors.dart';
import '../../models.dart';
import '../../state/app_state.dart';
import '../../widgets/classic_link_prompt.dart';
import '../../widgets/empty_state_card.dart';
import '../../widgets/responsive_content.dart';
import '../classic/classic_data_controller.dart';
import '../classic/classic_error_text.dart';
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
  bool _usingCachedData = false;
  ClassicDataStatus _lastObservedClassicStatus = ClassicDataStatus.idle;
  bool _lastObservedOfflineMode = false;

  @override
  void initState() {
    super.initState();
    _lastObservedOfflineMode = widget.state.offlineCacheMode;
    _lastObservedClassicStatus = widget.state.classicData.status;
    widget.state.addListener(_onStateChanged);
    _load();
  }

  void _onStateChanged() {
    final currentStatus = widget.state.classicData.status;
    final isOffline = widget.state.offlineCacheMode;
    final becameReady =
        currentStatus == ClassicDataStatus.ready &&
        _lastObservedClassicStatus != ClassicDataStatus.ready;
    final cameOnline = _lastObservedOfflineMode && !isOffline;
    _lastObservedClassicStatus = currentStatus;
    _lastObservedOfflineMode = isOffline;
    if ((becameReady || cameOnline) &&
        widget.state.classicLinked &&
        !isOffline) {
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
    final courseId = widget.courseSection.courseSectionId;
    final hasSnapshot = widget.state.hasCachedCourseData(courseId);
    if (widget.state.offlineCacheMode) {
      if (!mounted) return;
      setState(() {
        _base = null;
        _error = hasSnapshot ? null : const ClassicOfflineCacheMissException();
        _usingCachedData = hasSnapshot;
      });
      return;
    }
    if (!widget.state.classicLinked) {
      if (!mounted) return;
      setState(() {
        _base = null;
        _usingCachedData = hasSnapshot;
        _error = hasSnapshot
            ? null
            : const ClassicNeedsRelinkException();
      });
      return;
    }
    setState(() {
      _error = null;
      _usingCachedData = false;
    });
    try {
      final doc = await _api.openCourseSection(courseId);
      if (!mounted) return;
      setState(() {
        _base = doc;
        _usingCachedData = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _base = null;
        _usingCachedData = hasSnapshot;
        _error = hasSnapshot ? null : e;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final base = _base;
    final showTabs = (base != null || _usingCachedData) && _error == null;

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
                  PrincipalTab(
                    api: _api,
                    base: base,
                    state: widget.state,
                    courseSectionId: widget.courseSection.courseSectionId,
                  ),
                  ParticipantsTab(
                    api: _api,
                    base: base,
                    state: widget.state,
                    courseSectionId: widget.courseSection.courseSectionId,
                  ),
                  ClassNewsTab(
                    api: _api,
                    base: base,
                    state: widget.state,
                    courseSectionId: widget.courseSection.courseSectionId,
                  ),
                  AttendanceTab(
                    api: _api,
                    base: base,
                    state: widget.state,
                    courseSectionId: widget.courseSection.courseSectionId,
                  ),
                  TasksTab(
                    state: widget.state,
                    api: _api,
                    base: base,
                    courseSectionId: widget.courseSection.courseSectionId,
                  ),
                  QuizzesTab(
                    api: _api,
                    base: base,
                    state: widget.state,
                    courseSectionId: widget.courseSection.courseSectionId,
                  ),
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
          )
        else ...[
          EmptyStateCard(classicErrorText(error, l10n)),
          if (!widget.state.offlineCacheMode) ...[
            const SizedBox(height: 16),
            FilledButton.tonal(onPressed: _load, child: Text(l10n.retryButton)),
          ],
        ],
      ],
    );
  }
}

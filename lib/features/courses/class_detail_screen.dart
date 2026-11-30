import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:html/dom.dart' hide Text;

import '../../app/l10n.dart';
import '../../data/classic/classic.dart';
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
import 'frequency_tab.dart';

/// One class with the classic-SIGAA tabs: Principal, Participants, News,
/// Frequency, Tasks, and Quizzes. Attendance is read-only; quiz attempts are
/// opened here but start and send only after explicit user confirmation.
///
/// Opening the class and loading the selected tab is one exclusive session
/// operation. The remaining tabs are loaded lazily when selected and cached,
/// so opening a subject no longer fires six competing submenu POSTs. While
/// this screen is alive, automatic background grade fetching is deferred.
class ClassDetailScreen extends StatefulWidget {
  const ClassDetailScreen({
    super.key,
    required this.state,
    required this.courseSection,
  });

  final AppState state;
  final CourseSection courseSection;

  @override
  State<ClassDetailScreen> createState() => _ClassDetailScreenState();
}

class _TabSlot {
  Object? data;
  Object? error;
  bool loaded = false;
  bool loading = false;

  /// The subject whose content this slot belongs to. A widget reused for a
  /// different class must never display a previous class's cached tab.
  String? courseSectionId;

  _TabSlot({this.courseSectionId});
}

class _ClassDetailScreenState extends State<ClassDetailScreen>
    with TickerProviderStateMixin {
  late final ClassicApi _api = ClassicApi(widget.state.classicSource);
  late final TabController _tab = TabController(length: 6, vsync: this);

  final List<_TabSlot> _slots = List.generate(6, (_) => _TabSlot());
  ClassicBackgroundGuard? _backgroundGuard;

  Document? _base;
  Object? _error;
  int _loadGeneration = 0;

  @override
  void initState() {
    super.initState();
    widget.state.addListener(_onStateChanged);
    _tab.addListener(_onTabChanged);
    _backgroundGuard = _api.coordinator.suppressBackground('class detail');
    _load();
  }

  @override
  void didUpdateWidget(ClassDetailScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.courseSection.courseSectionId !=
        widget.courseSection.courseSectionId) {
      _base = null;
      for (var index = 0; index < _slots.length; index++) {
        _slots[index] = _TabSlot();
      }
      unawaited(_load());
    }
  }

  void _onStateChanged() {
    if (widget.state.classicLinked &&
        widget.state.classicData.status == ClassicDataStatus.ready &&
        _error != null &&
        classicNeedsRelink(_error!)) {
      _load();
    }
  }

  void _onTabChanged() {
    if (_tab.indexIsChanging || _base == null) return;
    unawaited(_ensureTab(_tab.index));
  }

  @override
  void dispose() {
    _tab.removeListener(_onTabChanged);
    widget.state.removeListener(_onStateChanged);
    _backgroundGuard?.release();
    _tab.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    if (!widget.state.classicLinked) {
      setState(() => _error = const ClassicNeedsRelinkException());
      return;
    }
    setState(() => _error = null);
    final generation = ++_loadGeneration;
    final sectionId = widget.courseSection.courseSectionId;
    try {
      final result = await _api.openCourseSectionAndTab(sectionId, _tab.index);
      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        _base = result.course;
        for (var index = 0; index < _slots.length; index++) {
          _slots[index] = _TabSlot(courseSectionId: sectionId);
        }
        final slot = _slots[_tab.index];
        slot.data = result.tab;
        slot.loaded = true;
      });
      // A tab change during the initial load had no base document to load
      // from; pick up the currently selected tab now.
      unawaited(_ensureTab(_tab.index));
    } catch (e) {
      // A late failure from a class the user already left must not replace the
      // newly selected class's state with a stale error.
      if (!mounted || generation != _loadGeneration) return;
      setState(() => _error = e);
    }
  }

  Future<void> _ensureTab(int index) async {
    final base = _base;
    if (base == null || !mounted) return;
    final slot = _slots[index];
    final sectionId = widget.courseSection.courseSectionId;
    // Defensive check in addition to didUpdateWidget: a slot from another
    // subject must never be rendered, even if a widget reuse was missed.
    if (slot.courseSectionId != null &&
        slot.courseSectionId != sectionId &&
        !slot.loading) {
      _slots[index] = _TabSlot(courseSectionId: sectionId);
      return _ensureTab(index);
    }
    if (slot.loaded || slot.loading) return;
    final generation = _loadGeneration;
    slot.loading = true;
    try {
      final data = await _api.loadClassTab(base, sectionId, index);
      if (!mounted ||
          generation != _loadGeneration ||
          !identical(_slots[index], slot)) {
        return;
      }
      slot.data = data;
      slot.courseSectionId = sectionId;
      slot.error = null;
      slot.loaded = true;
    } catch (e) {
      if (!mounted ||
          generation != _loadGeneration ||
          !identical(_slots[index], slot)) {
        return;
      }
      slot.error = e;
    } finally {
      if (identical(_slots[index], slot)) slot.loading = false;
      if (mounted) setState(() {});
    }
  }

  void _retryTab(int index) {
    if (!mounted) return;
    _slots[index] = _TabSlot(
      courseSectionId: widget.courseSection.courseSectionId,
    );
    unawaited(_ensureTab(index));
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
                  Tab(text: l10n.classTabFrequency),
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
                    data: _slots[0].data as List<LessonPlanEntry>?,
                    error: _slots[0].error,
                    onRetry: () => _retryTab(0),
                  ),
                  ParticipantsTab(
                    data: _slots[1].data as ParticipantsPage?,
                    error: _slots[1].error,
                    onRetry: () => _retryTab(1),
                  ),
                  ClassNewsTab(
                    api: _api,
                    data: _slots[2].data as List<CourseNews>?,
                    error: _slots[2].error,
                    onRetry: () => _retryTab(2),
                  ),
                  FrequencyTab(
                    data: _slots[3].data as AbsenceList?,
                    unavailable: _slots[3].loaded && _slots[3].data == null,
                    error: _slots[3].error,
                    onRetry: () => _retryTab(3),
                  ),
                  TasksTab(
                    state: widget.state,
                    api: _api,
                    data: _slots[4].data as List<Task>?,
                    error: _slots[4].error,
                    onRetry: () => _retryTab(4),
                  ),
                  QuizzesTab(
                    api: _api,
                    data: _slots[5].data as List<Quiz>?,
                    error: _slots[5].error,
                    onRetry: () => _retryTab(5),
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
          const SizedBox(height: 16),
          FilledButton.tonal(onPressed: _load, child: Text(l10n.retryButton)),
        ],
      ],
    );
  }
}

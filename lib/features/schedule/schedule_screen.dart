import 'dart:async';
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/gestures.dart'
    show GestureBinding, PointerScrollEvent, PointerSignalEvent;
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../../app/l10n.dart';
import '../../data/sync/resource_spec.dart';
import '../../domain/schedule_merge.dart';
import '../../models.dart';
import '../../state/app_state.dart';
import '../../widgets/class_slot_card.dart';
import '../../widgets/empty_state_card.dart';
import '../../widgets/responsive_content.dart';
import '../../widgets/sync.dart';
import '../home/home_shell.dart';

/// Schedule: a continuously repeating weekday strip and day pager (opening on
/// today), with the selected day's classes below.
class ScheduleScreen extends StatefulWidget {
  const ScheduleScreen({super.key, required this.state});

  final AppState state;

  @override
  State<ScheduleScreen> createState() => _ScheduleScreenState();
}

class _ScheduleScreenState extends State<ScheduleScreen> {
  static const _desktopGridBreakpoint = 1200.0;
  static const _dayTabExtent = 104.0;
  static const _initialCycles = 10000;

  /// Large virtual indexes leave room to swipe many weeks in either
  /// direction. The builder stays lazy, so only visible tabs/pages are built.
  PageController? _dayPages;
  ScrollController? _dayTabs;
  List<ScheduleDay> _tabDays = const [];
  int _selectedVirtualPage = 0;

  /// API weekday is 1=Sunday..7=Saturday; DateTime.weekday is 1=Monday..7=Sunday.
  int get _todayWeekday => DateTime.now().weekday % 7 + 1;

  @override
  void initState() {
    super.initState();
    // Pull-to-refresh (and login/logout) replace `schedule` in place — the
    // tabs must follow without waiting for an unrelated rebuild.
    widget.state.addListener(_onStateChanged);
  }

  @override
  void dispose() {
    widget.state.removeListener(_onStateChanged);
    _dayPages?.dispose();
    _dayTabs?.dispose();
    super.dispose();
  }

  void _onStateChanged() => setState(() {});

  /// Rebuild virtual week controllers only when the API changes how many days
  /// it supplies. On first load or a length change, start near today with
  /// ample virtual weeks before and after it.
  void _configureDays(List<ScheduleDay> days, double viewportWidth) {
    if (days.isEmpty) {
      _dayPages?.dispose();
      _dayTabs?.dispose();
      _dayPages = null;
      _dayTabs = null;
      _tabDays = const [];
      return;
    }
    if (_dayPages != null &&
        _dayTabs != null &&
        _tabDays.length == days.length) {
      _tabDays = days;
      return;
    }

    _dayPages?.dispose();
    _dayTabs?.dispose();
    final today = days.indexWhere((day) => day.weekday == _todayWeekday);
    _selectedVirtualPage =
        _initialCycles * days.length + (today < 0 ? 0 : today);
    _tabDays = days;
    _dayPages = PageController(initialPage: _selectedVirtualPage);
    _dayTabs = ScrollController(
      initialScrollOffset:
          _selectedVirtualPage * _dayTabExtent -
          (viewportWidth - _dayTabExtent) / 2,
    );
  }

  int _weekdayIndex(int virtualPage, int dayCount) => virtualPage % dayCount;

  void _onDayPageChanged(int virtualPage) {
    if (_selectedVirtualPage != virtualPage) {
      setState(() => _selectedVirtualPage = virtualPage);
    }
    _centerSelectedTab(virtualPage);
  }

  void _onDayTabTapped(int virtualPage) {
    if (_selectedVirtualPage != virtualPage) {
      setState(() => _selectedVirtualPage = virtualPage);
    }
    _centerSelectedTab(virtualPage);
    final pages = _dayPages;
    if (pages != null && pages.hasClients) {
      pages.animateToPage(
        virtualPage,
        duration: const Duration(milliseconds: 250),
        curve: Curves.ease,
      );
    }
  }

  void _centerSelectedTab(int virtualPage) {
    final tabs = _dayTabs;
    if (tabs == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !tabs.hasClients) return;
      final position = tabs.position;
      final target =
          (virtualPage * _dayTabExtent -
                  (position.viewportDimension - _dayTabExtent) / 2)
              .clamp(position.minScrollExtent, position.maxScrollExtent)
              .toDouble();
      if ((target - position.pixels).abs() < 1) return;
      tabs.animateTo(
        target,
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOut,
      );
    });
  }

  Widget _dayTab(List<ScheduleDay> days, int virtualPage) {
    final selected = virtualPage == _selectedVirtualPage;
    final day = days[_weekdayIndex(virtualPage, days.length)];
    final colorScheme = Theme.of(context).colorScheme;
    return SizedBox(
      width: _dayTabExtent,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 6),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          decoration: BoxDecoration(
            color: selected
                ? colorScheme.secondaryContainer
                : Colors.transparent,
            borderRadius: BorderRadius.circular(24),
          ),
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              key: ValueKey('schedule-day-tab-$virtualPage'),
              borderRadius: BorderRadius.circular(24),
              onTap: () => _onDayTabTapped(virtualPage),
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  child: AnimatedDefaultTextStyle(
                    duration: const Duration(milliseconds: 180),
                    style: Theme.of(context).textTheme.labelLarge!.copyWith(
                      color: selected
                          ? colorScheme.onSecondaryContainer
                          : colorScheme.onSurfaceVariant,
                      fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                    ),
                    child: Text(
                      _dayLabel(day),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final days = widget.state.schedule;
    final isDesktop =
        MediaQuery.sizeOf(context).width >= _desktopGridBreakpoint;
    if (days.isEmpty) {
      _configureDays(days, MediaQuery.sizeOf(context).width);
      return Scaffold(
        appBar: AppBar(
          title: Text(l10n.scheduleTitle),
          actions: [
            SyncStatusIndicator(
              state: widget.state.syncStateFor(ResourceCatalog.schedule.id),
              onRetry: () => widget.state.refresh(),
              retryTooltip: context.l10n.syncTapToRetry,
            ),
            const SizedBox(width: 8),
          ],
        ),
        body: ScrollConfiguration(
          behavior: const _ScheduleScrollBehavior(),
          child: RefreshIndicator(
            onRefresh: widget.state.refresh,
            child: ResponsiveContent(
              maxWidth: 960,
              child: ListView(
                padding: EdgeInsets.fromLTRB(
                  16,
                  16,
                  16,
                  BottomBarClearanceScope.of(context),
                ),
                children: [EmptyStateCard(l10n.scheduleEmpty)],
              ),
            ),
          ),
        ),
      );
    }

    if (!isDesktop) {
      _configureDays(days, MediaQuery.sizeOf(context).width);
    }
    final todayWeekday = _todayWeekday;
    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.scheduleTitle),
        actions: [
          SyncStatusIndicator(
            state: widget.state.syncStateFor(ResourceCatalog.schedule.id),
            onRetry: () => widget.state.refresh(),
            retryTooltip: context.l10n.syncTapToRetry,
          ),
          const SizedBox(width: 8),
        ],
        bottom: isDesktop
            ? null
            : PreferredSize(
                preferredSize: const Size.fromHeight(52),
                child: SizedBox(
                  height: 52,
                  child: ListView.builder(
                    key: const ValueKey('schedule-day-strip'),
                    controller: _dayTabs,
                    scrollDirection: Axis.horizontal,
                    itemExtent: _dayTabExtent,
                    itemBuilder: (context, page) => _dayTab(days, page),
                  ),
                ),
              ),
      ),
      body: ScrollConfiguration(
        behavior: const _ScheduleScrollBehavior(),
        child: isDesktop
            ? _WeekScheduleGrid(
                days: days,
                refresh: widget.state.refresh,
                todayWeekday: todayWeekday,
              )
            : ResponsiveContent(
                maxWidth: 960,
                child: PageView.builder(
                  controller: _dayPages,
                  // No itemCount: weekday data repeats by modulo, allowing the
                  // user to swipe through the weekly schedule continuously.
                  itemBuilder: (context, page) => _DayList(
                    state: widget.state,
                    weekday: days[_weekdayIndex(page, days.length)],
                    todayWeekday: todayWeekday,
                  ),
                  onPageChanged: _onDayPageChanged,
                ),
              ),
      ),
    );
  }

  /// "Segunda-feira" → "Segunda" — the label the old day chips used.
  String _dayLabel(ScheduleDay d) => d.weekdayLabel.split('-').first.trim();
}

/// Material excludes mouse drags by default; opt in so desktop users can drag
/// the schedule's vertical and horizontal scroll areas directly.
class _ScheduleScrollBehavior extends MaterialScrollBehavior {
  const _ScheduleScrollBehavior();

  @override
  Set<PointerDeviceKind> get dragDevices => {
    ...super.dragDevices,
    PointerDeviceKind.mouse,
  };

  /// Keep the standard desktop convention: Shift + wheel scrolls sideways,
  /// so users can move across days without reaching for the scrollbar.
  @override
  Set<LogicalKeyboardKey> get pointerAxisModifiers => {
    LogicalKeyboardKey.shiftLeft,
    LogicalKeyboardKey.shiftRight,
  };
}

/// Desktop week overview. The seven day columns scroll horizontally on
/// narrower desktop windows, while class lists remain vertically scrollable.
class _WeekScheduleGrid extends StatefulWidget {
  const _WeekScheduleGrid({
    required this.days,
    required this.refresh,
    required this.todayWeekday,
  });

  static const _dayColumnWidth = 232.0;

  final List<ScheduleDay> days;
  final Future<void> Function() refresh;
  final int todayWeekday;

  @override
  State<_WeekScheduleGrid> createState() => _WeekScheduleGridState();
}

class _WeekScheduleGridState extends State<_WeekScheduleGrid> {
  final ScrollController _horizontalController = ScrollController();

  void _handleMouseWheel(PointerSignalEvent event) {
    if (event is! PointerScrollEvent ||
        event.kind != PointerDeviceKind.mouse ||
        event.scrollDelta.dy == 0 ||
        !_horizontalController.hasClients) {
      return;
    }

    final position = _horizontalController.position;
    final target = (position.pixels + event.scrollDelta.dy)
        .clamp(position.minScrollExtent, position.maxScrollExtent)
        .toDouble();
    if (target == position.pixels) return;

    // This listener sits between the horizontal and vertical scrollables.
    // Claim vertical mouse-wheel input for horizontal day navigation when
    // possible; at either end the vertical list can handle the wheel instead.
    GestureBinding.instance.pointerSignalResolver.register(event, (_) {
      position.pointerScroll(event.scrollDelta.dy);
      event.respond(allowPlatformDefault: false);
    });
  }

  @override
  void dispose() {
    _horizontalController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final now = DateTime.now();

    return RefreshIndicator(
      onRefresh: widget.refresh,
      child: ResponsiveContent(
        maxWidth: 1800,
        child: LayoutBuilder(
          builder: (context, constraints) => SingleChildScrollView(
            physics: const AlwaysScrollableScrollPhysics(),
            child: Scrollbar(
              controller: _horizontalController,
              thumbVisibility: true,
              scrollbarOrientation: ScrollbarOrientation.bottom,
              child: Listener(
                onPointerSignal: _handleMouseWheel,
                child: SingleChildScrollView(
                  controller: _horizontalController,
                  scrollDirection: Axis.horizontal,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      minWidth: constraints.maxWidth,
                      minHeight: constraints.maxHeight,
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        for (final day in widget.days)
                          SizedBox(
                            width: _WeekScheduleGrid._dayColumnWidth,
                            child: Card(
                              margin: const EdgeInsets.all(8),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Padding(
                                    padding: const EdgeInsets.all(12),
                                    child: Text(
                                      day.weekdayLabel.split('-').first.trim(),
                                      style: Theme.of(context)
                                          .textTheme
                                          .titleSmall,
                                      textAlign: TextAlign.center,
                                    ),
                                  ),
                                  const Divider(height: 1),
                                  if (day.classes.isEmpty)
                                    Padding(
                                      padding: const EdgeInsets.all(12),
                                      child: Text(
                                        l10n.scheduleEmpty,
                                        style: Theme.of(context)
                                            .textTheme
                                            .bodySmall,
                                        textAlign: TextAlign.center,
                                      ),
                                    )
                                  else
                                    for (final slot in mergeClassSessions(
                                      day.classes,
                                    ))
                                      ClassSlotCard(
                                        slot: slot,
                                        isCurrent:
                                            day.weekday ==
                                                widget.todayWeekday &&
                                            slot.isRunningAt(now),
                                      ),
                                ],
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// One weekday's classes, with its own pull-to-refresh (the screen used to
/// carry a single list — each tab now owns the gesture).
class _DayList extends StatelessWidget {
  const _DayList({
    required this.state,
    required this.weekday,
    required this.todayWeekday,
  });

  final AppState state;
  final ScheduleDay weekday;

  /// The device clock's day (API numbering); only today's list highlights
  /// the class in progress.
  final int todayWeekday;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final classes = mergeClassSessions(weekday.classes);
    final isToday = weekday.weekday == todayWeekday;
    final now = DateTime.now();

    // Use dynamic bottom bar clearance so the last class card stops cleanly
    // above the floating nav pill.
    final clearance = BottomBarClearanceScope.of(context);

    return RefreshIndicator(
      onRefresh: state.refresh,
      child: ListView(
        padding: EdgeInsets.fromLTRB(16, 16, 16, clearance),
        children: [
          if (classes.isEmpty)
            EmptyStateCard(l10n.scheduleEmpty)
          else
            ...classes.map(
              (a) => ClassSlotCard(
                slot: a,
                isCurrent: isToday && a.isRunningAt(now),
              ),
            ),
        ],
      ),
    );
  }
}

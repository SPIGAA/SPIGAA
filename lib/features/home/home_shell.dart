import 'package:material_ui/material_ui.dart';
import 'package:spigaa/app/l10n.dart';
import 'package:spigaa/core/navigation.dart';
import 'package:spigaa/features/attendance/attendance_screen.dart';
import 'package:spigaa/features/courses/courses_screen.dart';
import 'package:spigaa/features/grades/grades_screen.dart';
import 'package:spigaa/features/overview/overview_screen.dart';
import 'package:spigaa/features/profile/profile_screen.dart';
import 'package:spigaa/features/schedule/schedule_screen.dart';
import 'package:spigaa/integration/classic/classic_data_host.dart';
import 'package:spigaa/state/app_state.dart';
import 'package:spigaa/widgets/bottom_bar_clearance_scope.dart';
import 'package:spigaa/widgets/user_avatar.dart';

/// Bottom navigation shell: Home, Schedule, Grades, Attendance, Classes.
///
/// Also hosts [ClassicDataHost] — the off-screen WebView session that feeds
/// Courses/news, the Attendance summary, and the Home news card while the site
/// is linked.
class HomeShell extends StatefulWidget {
  const HomeShell({super.key, required this.state});

  final AppState state;

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  static const _tabletBreakpoint = 600.0;
  static const _extendedRailBreakpoint = 1200.0;

  int _index = 0;

  final _floatingNavKey = GlobalKey();
  final _clearanceNotifier = ValueNotifier<double>(0.0);
  bool _clearanceMeasured = false;

  @override
  void initState() {
    super.initState();
    _index = widget.state.homeTabIndex;
    widget.state.addListener(_syncSelectedTab);
  }

  @override
  void dispose() {
    widget.state.removeListener(_syncSelectedTab);
    _clearanceNotifier.dispose();
    super.dispose();
  }

  void _syncSelectedTab() {
    if (_index != widget.state.homeTabIndex) {
      setState(() => _index = widget.state.homeTabIndex);
    }
  }

  void _measureClearance(bool compact) {
    if (!compact) {
      if (_clearanceNotifier.value != 0.0) {
        _clearanceNotifier.value = 0.0;
      }
      _clearanceMeasured = false;
      return;
    }
    if (_clearanceMeasured) return;

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final renderBox = _floatingNavKey.currentContext?.findRenderObject() as RenderBox?;
      if (renderBox == null || !renderBox.hasSize) return;

      final pillHeight = renderBox.size.height;
      final bottomInset = MediaQuery.of(context).padding.bottom;
      // The floating bar has a 12px bottom margin in its SafeArea minimum.
      // Use the max of the system inset and 12px to account for the gap.
      final gap = bottomInset > 12 ? bottomInset : 12.0;
      _clearanceNotifier.value = pillHeight + gap;
      _clearanceMeasured = true;
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final destinations = [
      _Destination(Icons.home_outlined, Icons.home, l10n.navHome),
      _Destination(Icons.schedule_outlined, Icons.schedule, l10n.navSchedule),
      _Destination(Icons.grading_outlined, Icons.grading, l10n.navGrades),
      _Destination(
        Icons.fact_check_outlined,
        Icons.fact_check,
        l10n.navAttendance,
      ),
      _Destination(Icons.school_outlined, Icons.school, l10n.navCourses),
    ];
    final content = Stack(
      children: [
        IndexedStack(
          index: _index,
          children: [
            OverviewScreen(state: widget.state),
            ScheduleScreen(state: widget.state),
            GradesScreen(state: widget.state),
            AttendanceScreen(
              state: widget.state,
              active: _index == HomeTabs.attendance,
            ),
            CoursesScreen(state: widget.state),
          ],
        ),
      ],
    );

    final navigationDestinations = [
      for (final item in destinations)
        NavigationDestination(
          icon: Icon(item.icon),
          selectedIcon: Icon(item.selectedIcon),
          label: item.label,
        ),
    ];

    final showOfflineBanner = widget.state.status == AppStatus.restoreError;
    return Stack(
      children: [
        Positioned.fill(
          child: Column(
            children: [
              if (showOfflineBanner)
                SafeArea(
                  bottom: false,
                  child: Material(
                    key: const ValueKey('offline-cache-banner'),
                    elevation: 4,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            l10n.restoreFailureMessage,
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                          // The actions wrap to a second line on narrow
                          // screens instead of overflowing the row.
                          OverflowBar(
                            alignment: MainAxisAlignment.end,
                            spacing: 8,
                            overflowSpacing: 0,
                            children: [
                              TextButton(
                                onPressed: widget.state.restore,
                                child: Text(l10n.retryButton),
                              ),
                              TextButton(
                                onPressed: widget.state.signInInstead,
                                child: Text(l10n.restoreSignInButton),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              Expanded(
                key: const ValueKey('home-shell-scaffold'),
                child: MediaQuery.removePadding(
                  context: context,
                  removeTop: showOfflineBanner,
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final compact = constraints.maxWidth < _tabletBreakpoint;
                      final extended = constraints.maxWidth >= _extendedRailBreakpoint;

                      _measureClearance(compact);

                      return Scaffold(
                        extendBody: compact,
                        body: SafeArea(
                          top: !compact,
                          bottom: !compact,
                          left: !compact,
                          right: !compact,
                          child: Row(
                            children: [
                              if (!compact)
                                NavigationRail(
                                  selectedIndex: _index,
                                  onDestinationSelected: widget.state.selectHomeTab,
                                  extended: extended,
                                  labelType: extended ? null : NavigationRailLabelType.all,
                                  leading: SizedBox(
                                    width: extended ? 256 : 72,
                                    child: Padding(
                                      padding: const EdgeInsets.only(
                                        top: 12,
                                        bottom: 16,
                                      ),
                                      child: _ProfileRailCard(
                                        state: widget.state,
                                        extended: extended,
                                      ),
                                    ),
                                  ),
                                  destinations: [
                                    for (final item in destinations)
                                      NavigationRailDestination(
                                        icon: Icon(item.icon),
                                        selectedIcon: Icon(item.selectedIcon),
                                        label: Text(item.label),
                                      ),
                                  ],
                                ),
                              if (!compact) const VerticalDivider(width: 1),
                              // Wrap content with BottomBarClearanceScope so screens can
                              // read the dynamic clearance for bottom padding.
                              Expanded(
                                key: const ValueKey('home-content'),
                                child: BottomBarClearanceScope(
                                  notifier: _clearanceNotifier,
                                  child: content,
                                ),
                              ),
                            ],
                          ),
                        ),
                        bottomNavigationBar: compact
                            ? _FloatingNavigationBar(
                                key: _floatingNavKey,
                                selectedIndex: _index,
                                onDestinationSelected: widget.state.selectHomeTab,
                                destinations: navigationDestinations,
                              )
                            : null,
                      );
                    },
                  ),
                ),
              ),
            ],
          ),
        ),
        Positioned.fill(child: ClassicDataHost(state: widget.state)),
      ],
    );
  }
}

/// Floating pill-style bottom bar used on phones.
class _FloatingNavigationBar extends StatelessWidget {
  const _FloatingNavigationBar({
    super.key,
    required this.selectedIndex,
    required this.onDestinationSelected,
    required this.destinations,
  });

  final int selectedIndex;
  final ValueChanged<int> onDestinationSelected;
  final List<NavigationDestination> destinations;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    const barHeight = 64.0;
    const radius = barHeight / 2;

    final pillColor = theme.colorScheme.surfaceContainerHigh.withValues(
      alpha: 0.65,
    );

    return SafeArea(
      top: false,
      minimum: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(radius),
          boxShadow: [
            BoxShadow(
              color: theme.colorScheme.shadow.withValues(alpha: 0.18),
              blurRadius: 18,
              offset: const Offset(0, 6),
            ),
          ],
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(radius),
          child: Material(
            color: pillColor,
            child: NavigationBarTheme(
              data: const NavigationBarThemeData(
                iconTheme: WidgetStatePropertyAll(IconThemeData(size: 28)),
              ),
              child: NavigationBar(
                selectedIndex: selectedIndex,
                onDestinationSelected: onDestinationSelected,
                destinations: destinations,
                labelBehavior: NavigationDestinationLabelBehavior.alwaysHide,
                indicatorColor: Colors.transparent,
                overlayColor: const WidgetStatePropertyAll(Colors.transparent),
                backgroundColor: Colors.transparent,
                surfaceTintColor: Colors.transparent,
                elevation: 0,
                height: barHeight,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ProfileRailCard extends StatelessWidget {
  const _ProfileRailCard({required this.state, required this.extended});

  final AppState state;
  final bool extended;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final name = state.userProfile?.fullName ?? l10n.profileTitle;
    void openProfile() => Navigator.push(
      context,
      MaterialPageRoute<void>(builder: (_) => ProfileScreen(state: state)),
    );

    final avatar = UserAvatar(
      photoUrl: state.classicPhotoUrl,
      radius: extended ? 24 : 20,
      child: Icon(Icons.person, color: theme.colorScheme.onPrimaryContainer),
    );

    return Tooltip(
      message: l10n.profileTooltip,
      child: Card(
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: openProfile,
          child: Padding(
            padding: EdgeInsets.all(extended ? 12 : 6),
            child: extended
                ? Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      avatar,
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.titleSmall,
                            ),
                            Text(
                              state.userProfile?.email ?? l10n.profileTooltip,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  )
                : avatar,
          ),
        ),
      ),
    );
  }
}

class _Destination {
  const _Destination(this.icon, this.selectedIcon, this.label);

  final IconData icon;
  final IconData selectedIcon;
  final String label;
}

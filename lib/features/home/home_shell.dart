import 'package:material_ui/material_ui.dart';

import '../../app/l10n.dart';
import '../../app/navigation.dart';
import '../../state/app_state.dart';
import '../classic/classic_data_host.dart';
import '../grades/grades_screen.dart';
import '../overview/overview_screen.dart';
import '../schedule/schedule_screen.dart';
import '../courses/courses_screen.dart';
import '../attendance/attendance_screen.dart';
import '../profile/profile_screen.dart';
import '../../widgets/user_avatar.dart';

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

  @override
  void initState() {
    super.initState();
    _index = widget.state.homeTabIndex;
    widget.state.addListener(_syncSelectedTab);
  }

  @override
  void dispose() {
    widget.state.removeListener(_syncSelectedTab);
    super.dispose();
  }

  void _syncSelectedTab() {
    if (_index != widget.state.homeTabIndex) {
      setState(() => _index = widget.state.homeTabIndex);
    }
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
    // The tabbed screens keep one element identity for the whole shell
    // lifetime. Only the surrounding scaffold/navigation adapts to width, so
    // crossing a breakpoint never disposes a screen or its state.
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

    // One outer Stack: the scaffold (responsive chrome only) and the hidden
    // SIGAA host are siblings, so the host survives every width change and
    // detaches only when the shell itself unmounts (logout / sign-in).
    return Stack(
      children: [
        Positioned.fill(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final compact = constraints.maxWidth < _tabletBreakpoint;
              final extended = constraints.maxWidth >= _extendedRailBreakpoint;

              return Scaffold(
                body: SafeArea(
                  // The phone layout keeps its old behavior: the screens' own
                  // AppBars paint the status bar, and the floating bar handles
                  // the bottom inset. The desktop layout insets all sides
                  // around the rail. Only the insets change here — the
                  // SafeArea stays in the same position, so the content keeps
                  // its element identity.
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
                          labelType: extended
                              ? null
                              : NavigationRailLabelType.all,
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
                      // Keyed so the content element is matched across the
                      // rail insertion/removal as the row's children change.
                      Expanded(
                        key: const ValueKey('home-content'),
                        child: content,
                      ),
                    ],
                  ),
                ),
                bottomNavigationBar: compact
                    ? _FloatingNavigationBar(
                        selectedIndex: _index,
                        onDestinationSelected: widget.state.selectHomeTab,
                        destinations: navigationDestinations,
                      )
                    : null,
              );
            },
          ),
        ),
        Positioned.fill(child: ClassicDataHost(state: widget.state)),
      ],
    );
  }
}

/// Floating pill-style bottom bar used on phones.
///
/// The [NavigationBar] keeps its semantics (and selected index), while the
/// surrounding material supplies the inset, rounded shape and shadow that
/// lift it off the page background.
class _FloatingNavigationBar extends StatelessWidget {
  const _FloatingNavigationBar({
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
            color: theme.colorScheme.surfaceContainerHigh,
            child: NavigationBarTheme(
              data: const NavigationBarThemeData(
                iconTheme: WidgetStatePropertyAll(IconThemeData(size: 28)),
              ),
              child: NavigationBar(
                selectedIndex: selectedIndex,
                onDestinationSelected: onDestinationSelected,
                destinations: destinations,
                labelBehavior: NavigationDestinationLabelBehavior.alwaysHide,
                // Only the filled/unfilled icon marks the active destination.
                indicatorColor: Colors.transparent,
                // No ripple/press highlight when a destination is tapped.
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
      MaterialPageRoute(builder: (_) => ProfileScreen(state: state)),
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

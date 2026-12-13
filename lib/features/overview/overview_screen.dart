import 'package:material_ui/material_ui.dart';

import '../../app/l10n.dart';
import '../../domain/schedule_merge.dart';
import '../../state/app_state.dart';
import '../../widgets/user_avatar.dart';
import '../../widgets/responsive_content.dart';
import '../../widgets/sync.dart';
import '../activities/activities_card.dart';
import '../news/portal_news_card.dart';
import '../home/home_shell.dart';
import 'academic_summary_card.dart';
import '../profile/profile_screen.dart';
import 'today_classes.dart';

/// Home: greeting, today's classes, activities, portal news, and the academic
/// summary at the end.
class OverviewScreen extends StatelessWidget {
  static const _desktopBreakpoint = 1024.0;

  const OverviewScreen({super.key, required this.state});

  final AppState state;

  /// API weekday is 1=Sunday..7=Saturday; DateTime.weekday is 1=Monday..7=Sunday.
  int get _todayWeekday => DateTime.now().weekday % 7 + 1;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final firstName = (state.userProfile?.name ?? '')
        .trim()
        .split(RegExp(r'\s+'))
        .first;
    // mergeClassSessions sorts by start time and collapses genuine collisions, and its
    // output feeds the shared ClassSlotCard (same widget as Schedule).
    final today = mergeClassSessions(
      state.schedule
          .where((d) => d.weekday == _todayWeekday)
          .expand((d) => d.classes)
          .where((a) => a.active)
          .toList(),
    );

    return Scaffold(
      appBar: AppBar(
        title: Text(
          firstName.isEmpty
              ? l10n.overviewTitle
              : l10n.overviewGreeting(firstName),
        ),
        actions: MediaQuery.sizeOf(context).width < 600
            ? [
                GlobalSyncIndicator(state: state),
                const SizedBox(width: 8),
                IconButton(
                  icon: UserAvatar(
                    photoUrl: state.classicPhotoUrl,
                    radius: 18,
                    child: Icon(
                      Icons.person,
                      size: 22,
                      color: theme.colorScheme.onPrimaryContainer,
                    ),
                  ),
                  onPressed: () => Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => ProfileScreen(state: state),
                    ),
                  ),
                  tooltip: l10n.profileTooltip,
                ),
              ]
            : null,
      ),
      body: RefreshIndicator(
        onRefresh: state.refresh,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final content = constraints.maxWidth >= _desktopBreakpoint
                ? ListView(
                    padding: const EdgeInsets.all(24),
                    children: [
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                TodayClasses(slots: today, state: state),
                              ],
                            ),
                          ),
                          const SizedBox(width: 24),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                ActivitiesCard(state: state),
                                const SizedBox(height: 16),
                                PortalNewsCard(state: state),
                              ],
                            ),
                          ),
                        ],
                      ),
                      if (state.classicLinked) ...[
                        const SizedBox(height: 16),
                        AcademicSummaryCard(state: state),
                      ],
                    ],
                  )
                : ListView(
                    padding: EdgeInsets.fromLTRB(
                      16,
                      16,
                      16,
                      BottomBarClearanceScope.of(context),
                    ),
                    children: [
                      TodayClasses(slots: today, state: state),
                      const SizedBox(height: 16),
                      // Deadlines before news: what needs preparation comes first.
                      ActivitiesCard(state: state),
                      const SizedBox(height: 16),
                      PortalNewsCard(state: state),
                      if (state.classicLinked) ...[
                        const SizedBox(height: 16),
                        AcademicSummaryCard(state: state),
                      ],
                    ],
                  );
            return ResponsiveContent(maxWidth: 1360, child: content);
          },
        ),
      ),
    );
  }
}

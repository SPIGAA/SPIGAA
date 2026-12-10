// Shell: the five destinations and the off-screen SIGAA host staying out
// of the way while unlinked.

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webview_all/webview_all.dart';

import 'package:student_portal/features/classic/classic_data_host.dart';
import 'package:student_portal/features/grades/grades_screen.dart';
import 'package:student_portal/features/home/home_shell.dart';
import 'package:student_portal/features/schedule/schedule_screen.dart';
import 'package:student_portal/app/navigation.dart';
import 'package:student_portal/state/app_state.dart';
import 'package:student_portal/widgets/user_avatar.dart';

import 'localized_app.dart';

void main() {
  testWidgets('renders the five icon-only navigation destinations', (
    tester,
  ) async {
    final state = AppState();
    await pumpLocalized(tester, HomeShell(state: state));

    final nav = find.byType(NavigationBar);
    expect(
      find.descendant(of: nav, matching: find.byType(NavigationDestination)),
      findsNWidgets(5),
    );
    for (final icon in [
      Icons.home,
      Icons.schedule_outlined,
      Icons.grading_outlined,
      Icons.fact_check_outlined,
      Icons.school_outlined,
    ]) {
      expect(
        find.descendant(of: nav, matching: find.byIcon(icon)),
        findsOneWidget,
      );
    }
    // Labels are hidden; destinations keep them only for accessibility.
    expect(
      tester.widget<NavigationBar>(nav).labelBehavior,
      NavigationDestinationLabelBehavior.alwaysHide,
    );
    // Enlarged icons for the compact, icon-only bar.
    expect(
      tester
          .getSize(find.descendant(of: nav, matching: find.byIcon(Icons.home)))
          .width,
      28,
    );
    // No selected-pill highlight; active state is the filled icon only.
    expect(
      tester.widget<NavigationBar>(nav).indicatorColor,
      Colors.transparent,
    );
    // Taps must not paint a ripple/overlay either.
    expect(
      tester.widget<NavigationBar>(nav).overlayColor?.resolve({}),
      Colors.transparent,
    );
    expect(find.byType(WebViewWidget), findsNothing);
  });

  testWidgets('switching to Courses shows the link prompt', (tester) async {
    final state = AppState();
    await pumpLocalized(tester, HomeShell(state: state));

    await tester.tap(
      find.descendant(
        of: find.byType(NavigationBar),
        matching: find.byIcon(Icons.school_outlined),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Vincule o SIGAA para ver suas turmas.'), findsOneWidget);
  });

  testWidgets('an external schedule request selects the Schedule destination', (
    tester,
  ) async {
    final state = AppState();
    await pumpLocalized(tester, HomeShell(state: state));

    state.selectHomeTab(1);
    await tester.pump();

    expect(
      tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
      1,
    );
  });

  testWidgets('the Attendance destination opens its unlinked prompt', (
    tester,
  ) async {
    final state = AppState();
    await pumpLocalized(tester, HomeShell(state: state));

    await tester.tap(
      find.descendant(
        of: find.byType(NavigationBar),
        matching: find.byIcon(Icons.fact_check_outlined),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.text('Vincule o SIGAA para ver sua frequência.'),
      findsOneWidget,
    );
  });

  testWidgets(
    'selectHomeTab accepts Attendance and ignores out-of-range values',
    (tester) async {
      final state = AppState();
      await pumpLocalized(tester, HomeShell(state: state));

      state.selectHomeTab(HomeTabs.attendance);
      await tester.pump();
      expect(
        tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
        HomeTabs.attendance,
      );

      state.selectHomeTab(HomeTabs.count);
      await tester.pump();
      expect(
        tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
        HomeTabs.attendance,
      );
    },
  );

  testWidgets('the phone bar floats inset from the screen edges', (
    tester,
  ) async {
    final state = AppState();
    await pumpLocalized(tester, HomeShell(state: state));

    final nav = find.byType(NavigationBar);
    final rect = tester.getRect(nav);
    final screen = tester.view.physicalSize / tester.view.devicePixelRatio;

    // Inset on both sides and lifted off the bottom edge.
    expect(rect.left, greaterThan(0));
    expect(rect.right, lessThan(screen.width));
    expect(rect.bottom, lessThan(screen.height));
  });

  testWidgets('wide sidebar profile card lays out at the top of the rail', (
    tester,
  ) async {
    final state = AppState();
    await pumpLocalized(tester, HomeShell(state: state));

    tester.view.physicalSize = const Size(1440, 900);
    await tester.pumpAndSettle();

    expect(find.byType(NavigationRail), findsOneWidget);
    expect(find.byType(NavigationBar), findsNothing);
    expect(find.byType(UserAvatar), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('navigation chrome matches each width', (tester) async {
    final state = AppState();
    await pumpLocalized(tester, HomeShell(state: state));

    // Phone: floating bottom bar only.
    expect(find.byType(NavigationBar), findsOneWidget);
    expect(find.byType(NavigationRail), findsNothing);
    expect(find.byKey(const ValueKey('home-content')), findsOneWidget);
    expect(tester.takeException(), isNull);

    // Tablet/desktop: rail only, labels next to icons.
    tester.view.physicalSize = const Size(800, 900);
    await tester.pumpAndSettle();
    expect(find.byType(NavigationBar), findsNothing);
    expect(find.byType(NavigationRail), findsOneWidget);
    final rail800 = tester.widget<NavigationRail>(find.byType(NavigationRail));
    expect(rail800.extended, isFalse);
    expect(rail800.labelType, NavigationRailLabelType.all);
    expect(find.byKey(const ValueKey('home-content')), findsOneWidget);
    expect(tester.takeException(), isNull);

    // Large desktop: extended rail.
    tester.view.physicalSize = const Size(1440, 900);
    await tester.pumpAndSettle();
    expect(find.byType(NavigationBar), findsNothing);
    expect(find.byType(NavigationRail), findsOneWidget);
    final rail1440 = tester.widget<NavigationRail>(find.byType(NavigationRail));
    expect(rail1440.extended, isTrue);
    expect(find.byKey(const ValueKey('home-content')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('crossing the breakpoint keeps content and host state', (
    tester,
  ) async {
    final state = AppState();
    await pumpLocalized(tester, HomeShell(state: state));

    // Plain (unlinked) AppState: the hidden host still builds a State, but no
    // WebView/platform view is created.
    // Non-selected IndexedStack children are offstage, so the finders must
    // include offstage widgets to reach their State objects.
    final scheduleFinder = find.byType(ScheduleScreen, skipOffstage: false);
    final gradesFinder = find.byType(GradesScreen, skipOffstage: false);
    final hostFinder = find.byType(ClassicDataHost, skipOffstage: false);
    final indexedStackFinder = find.byType(IndexedStack, skipOffstage: false);

    final scheduleBefore = tester.state(scheduleFinder);
    final gradesBefore = tester.state(gradesFinder);
    final hostBefore = tester.state(hostFinder);
    final indexedStackBefore = tester.element(indexedStackFinder);

    // Phone → desktop: the rail is inserted around the same content element.
    tester.view.physicalSize = const Size(800, 900);
    await tester.pumpAndSettle();

    expect(tester.state(scheduleFinder), same(scheduleBefore));
    expect(tester.state(gradesFinder), same(gradesBefore));
    expect(tester.state(hostFinder), same(hostBefore));
    expect(tester.element(indexedStackFinder), same(indexedStackBefore));
    expect(tester.takeException(), isNull);

    // Desktop → phone: removing the rail must not recreate the subtree.
    tester.view.physicalSize = const Size(390, 844);
    await tester.pumpAndSettle();

    expect(tester.state(scheduleFinder), same(scheduleBefore));
    expect(tester.state(gradesFinder), same(gradesBefore));
    expect(tester.state(hostFinder), same(hostBefore));
    expect(tester.element(indexedStackFinder), same(indexedStackBefore));
    expect(tester.takeException(), isNull);
  });
}

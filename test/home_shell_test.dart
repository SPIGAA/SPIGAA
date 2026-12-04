// Shell: the five destinations and the off-screen classic host staying out
// of the way while unlinked.

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webview_all/webview_all.dart';

import 'package:student_portal/features/home/home_shell.dart';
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

    expect(
      find.text('Vincule o site clássico para ver suas turmas.'),
      findsOneWidget,
    );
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
      find.text('Vincule o site clássico para ver sua frequência.'),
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
}

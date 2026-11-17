// Shell: the four destinations and the off-screen classic host staying out
// of the way while unlinked.

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webview_all/webview_all.dart';

import 'package:student_portal/features/home/home_shell.dart';
import 'package:student_portal/state/app_state.dart';
import 'package:student_portal/widgets/user_avatar.dart';

import 'localized_app.dart';

void main() {
  testWidgets('renders the four navigation destinations', (tester) async {
    final state = AppState();
    await pumpLocalized(tester, HomeShell(state: state));

    // IndexedStack builds every screen, so each label also exists as an
    // AppBar title — scope the check to the bar itself.
    final nav = find.byType(NavigationBar);
    expect(
      find.descendant(of: nav, matching: find.text('Início')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: nav, matching: find.text('Horários')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: nav, matching: find.text('Notas')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: nav, matching: find.text('Turmas')),
      findsOneWidget,
    );

    // Unlinked: the host renders nothing — no platform WebView is created
    // (it can't exist in tests, so any instance would throw).
    expect(find.byType(WebViewWidget), findsNothing);
  });

  testWidgets('switching to Courses shows the link prompt', (tester) async {
    final state = AppState();
    await pumpLocalized(tester, HomeShell(state: state));

    await tester.tap(find.text('Turmas'));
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

  testWidgets('wide sidebar profile card lays out at the top of the rail', (
    tester,
  ) async {
    final state = AppState();
    await pumpLocalized(tester, HomeShell(state: state));

    tester.view.physicalSize = const Size(1440, 900);
    await tester.pumpAndSettle();

    expect(find.byType(NavigationRail), findsOneWidget);
    expect(find.byType(UserAvatar), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

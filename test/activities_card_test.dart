// Home activity card + full screen: hidden while unlinked,
// pending-first preview of three when linked, the "see all" route, the
// done-row fallback and the empty state. The synthetic portal carries only
// the activities box, so the news card next to it stays empty — one
// "Ver todas" on screen, tapped unambiguously.

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:student_portal/data/classic/classic.dart';
import 'package:student_portal/features/activities/activities_card.dart';
import 'package:student_portal/features/activities/activities_screen.dart';
import 'package:student_portal/features/overview/overview_screen.dart';
import 'package:student_portal/state/app_state.dart';

import 'classic_fixtures.dart';
import 'localized_app.dart';

/// Portal HTML carrying only the `#assessment-portal` box.
String portalActivities(String rows) =>
    '<html><body><div id="avaliacao-portal" class="simple-panel">'
    '<h4> Minhas atividades </h4><table><tbody>$rows</tbody></table>'
    '</div></body></html>';

/// One row; dates far in the future (pending) or past (done) so the tests
/// don't depend on the clock.
String activityRow({required String date, required String title}) =>
    '''
<tr>
  <td></td>
  <td>$date</td>
  <td><small>SYNTHETIC COURSE<br><strong>Tarefa:</strong> $title</small></td>
</tr>''';

void main() {
  testWidgets('hidden while the site is not linked', (tester) async {
    final state = AppState(classicSourceOverride: FakeClassicSource());
    await pumpLocalized(tester, OverviewScreen(state: state));
    await tester.pumpAndSettle();

    expect(find.text('Minhas atividades'), findsNothing);
  });

  testWidgets('linked previews three, pending earliest first', (tester) async {
    final fake = FakeClassicSource()
      ..onGet(
        ClassicApi.portalPath,
        portalActivities(
          [
            activityRow(date: '04/01/2099', title: 'P4'),
            activityRow(date: '03/01/2099', title: 'P3'),
            activityRow(date: '01/01/2099', title: 'P1'),
            activityRow(date: '02/01/2099', title: 'P2'),
            activityRow(date: '01/01/2000', title: 'Conferido'),
          ].join(),
        ),
      );
    final state = AppState(classicSourceOverride: fake)..classicLinked = true;

    await pumpLocalized(tester, OverviewScreen(state: state));
    await tester.pumpAndSettle();

    expect(find.text('Minhas atividades'), findsOneWidget);
    expect(find.text('Tarefa: P1'), findsOneWidget);
    expect(find.text('Tarefa: P2'), findsOneWidget);
    expect(find.text('Tarefa: P3'), findsOneWidget);
    // Beyond the preview: the later pending row and the done one.
    expect(find.text('Tarefa: P4'), findsNothing);
    expect(find.text('Tarefa: Conferido'), findsNothing);
    expect(find.text('Ver todas'), findsOneWidget);
  });

  testWidgets('"see all" opens the full list, done rows included', (
    tester,
  ) async {
    final fake = FakeClassicSource()
      ..onGet(
        ClassicApi.portalPath,
        portalActivities(
          [
            activityRow(date: '02/01/2099', title: 'P2'),
            activityRow(date: '01/01/2099', title: 'P1'),
            activityRow(date: '03/01/2099', title: 'P3'),
            activityRow(date: '01/01/2000', title: 'Conferido'),
          ].join(),
        ),
      );
    final state = AppState(classicSourceOverride: fake)..classicLinked = true;

    await pumpLocalized(tester, OverviewScreen(state: state));
    await tester.pumpAndSettle();

    // The card preview fills up with pending rows…
    expect(find.text('Tarefa: Conferido'), findsNothing);

    await tester.tap(find.text('Ver todas'));
    await tester.pumpAndSettle();

    expect(find.byType(ActivitiesScreen), findsOneWidget);
    // …the screen goes further: the done row and every pending one. The
    // card below is offstage after the push, hence skipOffstage: false.
    expect(find.text('Tarefa: Conferido', skipOffstage: false), findsOneWidget);
    expect(find.text('Tarefa: P1', skipOffstage: false), findsNWidgets(2));
    expect(find.text('Tarefa: P3', skipOffstage: false), findsNWidgets(2));
  });

  testWidgets('an all-done box still previews the finished rows', (
    tester,
  ) async {
    final fake = FakeClassicSource()
      ..onGet(
        ClassicApi.portalPath,
        portalActivities(activityRow(date: '01/01/2000', title: 'Conferido')),
      );
    final state = AppState(classicSourceOverride: fake)..classicLinked = true;

    await pumpLocalized(tester, OverviewScreen(state: state));
    await tester.pumpAndSettle();

    expect(find.text('Tarefa: Conferido'), findsOneWidget);
    expect(find.text('Nenhuma atividade registrada.'), findsNothing);
    expect(find.text('Ver todas'), findsOneWidget);
  });

  testWidgets('an empty box shows the registered message', (tester) async {
    final fake = FakeClassicSource()
      ..onGet(ClassicApi.portalPath, portalActivities(''));
    final state = AppState(classicSourceOverride: fake)..classicLinked = true;

    await pumpLocalized(tester, OverviewScreen(state: state));
    await tester.pumpAndSettle();

    expect(find.text('Nenhuma atividade registrada.'), findsOneWidget);
    expect(find.text('Ver todas'), findsNothing);
  });

  testWidgets('the card itself tolerates an unlinked state', (tester) async {
    final state = AppState(classicSourceOverride: FakeClassicSource());
    await pumpLocalized(tester, ActivitiesCard(state: state));
    await tester.pumpAndSettle();

    expect(find.byType(Card), findsNothing);
  });

  testWidgets('the course is shown above the activity name', (tester) async {
    final fake = FakeClassicSource()
      ..onGet(
        ClassicApi.portalPath,
        portalActivities(activityRow(date: '01/01/2099', title: 'P1')),
      );
    final state = AppState(classicSourceOverride: fake)..classicLinked = true;

    await pumpLocalized(tester, ActivitiesCard(state: state));
    await tester.pumpAndSettle();

    final course = tester.getTopLeft(find.text('SYNTHETIC COURSE'));
    final activity = tester.getTopLeft(find.text('Tarefa: P1'));
    expect(course.dy, lessThan(activity.dy));
  });
}

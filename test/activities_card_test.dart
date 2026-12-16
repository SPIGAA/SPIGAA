// Home activity card + full screen: hidden while unlinked,
// pending-first preview of three when linked, the "see all" route, the
// done-row fallback and the empty state. The synthetic portal carries only
// the activities box, so the news card next to it stays empty — one
// "Ver todas" on screen, tapped unambiguously.

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:spigaa/core/contracts/classic_status.dart';
import 'package:spigaa/data/classic/classic.dart';
import 'package:spigaa/features/activities/activities_card.dart';
import 'package:spigaa/features/activities/activities_screen.dart';
import 'package:spigaa/features/overview/overview_screen.dart';
import 'package:spigaa/state/app_state.dart';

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
  testWidgets('refresh remains pending until readiness recovery finishes', (
    tester,
  ) async {
    final response = portalActivities(
      activityRow(date: '01/01/2099', title: 'Recovered'),
    );
    final source = _RefreshRecoverySource(response);
    final state = AppState(classicSourceOverride: source)..classicLinked = true;
    state.classicData.status = ClassicDataStatus.ready;
    await pumpLocalized(tester, ActivitiesScreen(state: state));

    state.classicData.status = ClassicDataStatus.warming;
    state.notifyListeners();
    final refresh = tester.widget<RefreshIndicator>(
      find.byType(RefreshIndicator),
    );
    var refreshCompleted = false;
    final refreshFuture = refresh.onRefresh().then((_) {
      refreshCompleted = true;
    });
    await source.refreshStarted.future;

    state.classicData.status = ClassicDataStatus.ready;
    state.notifyListeners();
    source.failRefresh.complete();
    await source.recoveryStarted.future;
    await tester.pump();
    expect(refreshCompleted, isFalse);

    source.finishRecovery.complete();
    await refreshFuture;
    await tester.pumpAndSettle();

    expect(refreshCompleted, isTrue);
    expect(find.text('Tarefa: Recovered'), findsOneWidget);
  });

  testWidgets(
    'activity load started before readiness retries after its first failure',
    (tester) async {
      final source = _ReadinessRaceSource(
        portalActivities(activityRow(date: '01/01/2099', title: 'Ready')),
      );
      final state = AppState(classicSourceOverride: source)
        ..classicLinked = true;
      state.classicData.status = ClassicDataStatus.warming;
      await pumpLocalized(
        tester,
        ActivitiesScreen(state: state),
        settle: false,
      );
      await source.firstRequestStarted.future;

      state.classicData.status = ClassicDataStatus.ready;
      state.notifyListeners();
      source.failFirstRequest.complete();
      await tester.pumpAndSettle();

      expect(source.calls, 2);
      expect(find.text('Tarefa: Ready'), findsOneWidget);
    },
  );

  testWidgets('full activity list reloads when the portal is linked', (
    tester,
  ) async {
    final fake = FakeClassicSource()
      ..onGet(
        ClassicApi.portalPath,
        portalActivities(activityRow(date: '01/01/2099', title: 'Linked')),
      );
    final state = AppState(classicSourceOverride: fake);
    state.classicData.status = ClassicDataStatus.ready;
    await pumpLocalized(tester, ActivitiesScreen(state: state));
    await tester.pumpAndSettle();
    expect(fake.log, isEmpty);

    state.classicLinked = true;
    state.notifyListeners();
    await tester.pumpAndSettle();

    expect(fake.log, contains('GET ${ClassicApi.portalPath}'));
    expect(find.text('Tarefa: Linked'), findsOneWidget);
  });

  testWidgets('activity list waits for the source to become ready', (
    tester,
  ) async {
    final fake = FakeClassicSource()
      ..onGet(
        ClassicApi.portalPath,
        portalActivities(activityRow(date: '01/01/2099', title: 'Ready')),
      );
    final state = AppState(classicSourceOverride: fake);
    state.classicData.status = ClassicDataStatus.warming;
    await pumpLocalized(tester, ActivitiesScreen(state: state));
    await tester.pumpAndSettle();

    state.classicLinked = true;
    state.notifyListeners();
    await tester.pumpAndSettle();
    expect(fake.log, isEmpty);

    state.classicData.status = ClassicDataStatus.ready;
    state.notifyListeners();
    await tester.pumpAndSettle();

    expect(fake.log, ['GET ${ClassicApi.portalPath}']);
    expect(find.text('Tarefa: Ready'), findsOneWidget);
  });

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

class _ReadinessRaceSource extends FakeClassicSource {
  _ReadinessRaceSource(this.response);

  final String response;
  final firstRequestStarted = Completer<void>();
  final failFirstRequest = Completer<void>();
  var calls = 0;

  @override
  Future<String> get(String path) async {
    calls++;
    if (calls == 1) {
      firstRequestStarted.complete();
      await failFirstRequest.future;
      throw StateError('synthetic pre-ready request failure');
    }
    return response;
  }
}

class _RefreshRecoverySource extends FakeClassicSource {
  _RefreshRecoverySource(this.response);

  final String response;
  final refreshStarted = Completer<void>();
  final failRefresh = Completer<void>();
  final recoveryStarted = Completer<void>();
  final finishRecovery = Completer<void>();
  var calls = 0;

  @override
  Future<String> get(String path) async {
    calls++;
    if (calls == 1) return response;
    if (calls == 2) {
      refreshStarted.complete();
      await failRefresh.future;
      throw StateError('synthetic pre-ready refresh failure');
    }
    if (calls == 3) {
      recoveryStarted.complete();
      await finishRecovery.future;
      return response;
    }
    throw StateError('unexpected portal request');
  }
}

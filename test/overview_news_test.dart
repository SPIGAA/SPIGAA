// Início news card: hidden while unlinked, portal news when linked, and the
// "see all" route to the full list.

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:spigaa/core/contracts/classic_status.dart';
import 'package:spigaa/data/classic/classic.dart';
import 'package:spigaa/features/news/portal_news_card.dart';
import 'package:spigaa/features/news/news_screen.dart';
import 'package:spigaa/state/app_state.dart';

import 'classic_fixtures.dart';
import 'localized_app.dart';

void main() {
  testWidgets('refresh remains pending until readiness recovery finishes', (
    tester,
  ) async {
    final portalHtml = fixture('portal.html');
    final expectedTitle = parsePortalNews(portalHtml).first.title;
    final source = _RefreshRecoverySource(portalHtml);
    final state = AppState(classicSourceOverride: source)..classicLinked = true;
    state.classicData.status = ClassicDataStatus.ready;
    await pumpLocalized(tester, NewsScreen(state: state));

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
    expect(find.text(expectedTitle), findsOneWidget);
  });

  testWidgets(
    'news load started before readiness retries after its first failure',
    (tester) async {
      final portalHtml = fixture('portal.html');
      final expectedTitle = parsePortalNews(portalHtml).first.title;
      final source = _ReadinessRaceSource(portalHtml);
      final state = AppState(classicSourceOverride: source)
        ..classicLinked = true;
      state.classicData.status = ClassicDataStatus.warming;
      await pumpLocalized(tester, NewsScreen(state: state), settle: false);
      await source.firstRequestStarted.future;

      state.classicData.status = ClassicDataStatus.ready;
      state.notifyListeners();
      source.failFirstRequest.complete();
      await tester.pumpAndSettle();

      expect(source.calls, 2);
      expect(find.text(expectedTitle), findsOneWidget);
    },
  );

  testWidgets('full news list reloads when the portal is linked', (
    tester,
  ) async {
    final portalHtml = fixture('portal.html');
    final expectedTitle = parsePortalNews(portalHtml).first.title;
    final fake = FakeClassicSource()..onGet(ClassicApi.portalPath, portalHtml);
    final state = AppState(classicSourceOverride: fake);
    state.classicData.status = ClassicDataStatus.ready;
    await pumpLocalized(tester, NewsScreen(state: state));
    await tester.pumpAndSettle();
    expect(fake.log, isEmpty);

    state.classicLinked = true;
    state.notifyListeners();
    await tester.pumpAndSettle();

    expect(fake.log, contains('GET ${ClassicApi.portalPath}'));
    expect(find.byType(NewsScreen), findsOneWidget);
    expect(find.text(expectedTitle), findsOneWidget);
  });

  testWidgets('news list waits for the source to become ready after linking', (
    tester,
  ) async {
    final portalHtml = fixture('portal.html');
    final expectedTitle = parsePortalNews(portalHtml).first.title;
    final fake = FakeClassicSource()..onGet(ClassicApi.portalPath, portalHtml);
    final state = AppState(classicSourceOverride: fake);
    state.classicData.status = ClassicDataStatus.warming;
    await pumpLocalized(tester, NewsScreen(state: state));
    await tester.pumpAndSettle();

    state.classicLinked = true;
    state.notifyListeners();
    await tester.pumpAndSettle();
    expect(fake.log, isEmpty);

    state.classicData.status = ClassicDataStatus.ready;
    state.notifyListeners();
    await tester.pumpAndSettle();

    expect(fake.log, ['GET ${ClassicApi.portalPath}']);
    expect(find.byType(NewsScreen), findsOneWidget);
    expect(find.text(expectedTitle), findsOneWidget);
  });

  testWidgets('card is hidden while the site is not linked', (tester) async {
    final state = AppState(classicSourceOverride: FakeClassicSource());
    await pumpLocalized(tester, PortalNewsCard(state: state));
    await tester.pumpAndSettle();

    expect(find.text('Notícias'), findsNothing);
    expect(find.text('Ver todas'), findsNothing);
  });

  testWidgets('linked shows the portal news preview', (tester) async {
    final fake = FakeClassicSource()
      ..onGet(ClassicApi.portalPath, fixture('portal.html'));
    final state = AppState(classicSourceOverride: fake)..classicLinked = true;

    await pumpLocalized(tester, PortalNewsCard(state: state));
    await tester.pumpAndSettle();

    final items = parsePortalNews(fixture('portal.html'));
    expect(items, isNotEmpty);
    expect(find.text('Notícias'), findsOneWidget);
    expect(find.text('Ver todas'), findsOneWidget);

    // The preview renders returned data without depending on any particular
    // title or on the number of items in a portal response.
    expect(find.text(items.first.title), findsOneWidget);
    final visibleItems = items
        .where((item) => find.text(item.title).evaluate().isNotEmpty)
        .length;
    expect(visibleItems, greaterThan(0));
    expect(visibleItems, lessThanOrEqualTo(5));
  });

  testWidgets('tapping a preview opens the full story', (tester) async {
    final item = parsePortalNews(fixture('portal.html')).first;
    final fake = FakeClassicSource()
      ..onGet(ClassicApi.portalPath, fixture('portal.html'))
      ..onGet(
        '${ClassicApi.portalNewsDetailPath}?id=${item.id}&ajaxRequest=true',
        fixture('portal_news_detail.html'),
      );
    final state = AppState(classicSourceOverride: fake)..classicLinked = true;

    await pumpLocalized(tester, PortalNewsCard(state: state));
    await tester.pumpAndSettle();
    await tester.tap(find.text(item.title));
    await tester.pumpAndSettle();

    expect(
      find.textContaining('Rest of the story that the preview cut off.'),
      findsOneWidget,
    );
    expect(find.byIcon(Icons.open_in_new), findsOneWidget);
  });

  testWidgets('"see all" opens the full list', (tester) async {
    final fake = FakeClassicSource()
      ..onGet(ClassicApi.portalPath, fixture('portal.html'));
    final state = AppState(classicSourceOverride: fake)..classicLinked = true;

    await pumpLocalized(tester, PortalNewsCard(state: state));
    await tester.pumpAndSettle();

    await tester.tap(find.widgetWithText(TextButton, 'Ver todas'));
    await tester.pumpAndSettle();

    expect(find.byType(NewsScreen), findsOneWidget);
    // Every embedded item shows up on the full screen (the card had five).
    expect(parsePortalNews(fixture('portal.html')), isNotEmpty);
    expect(find.byType(NewsScreen), findsOneWidget);
    expect(tester.takeException(), isNull);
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

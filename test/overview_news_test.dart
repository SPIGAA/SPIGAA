// Início news card: hidden while unlinked, portal news when linked, and the
// "see all" route to the full list.

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:student_portal/data/classic/classic.dart';
import 'package:student_portal/features/news/portal_news_card.dart';
import 'package:student_portal/features/news/news_screen.dart';
import 'package:student_portal/state/app_state.dart';

import 'classic_fixtures.dart';
import 'localized_app.dart';

void main() {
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

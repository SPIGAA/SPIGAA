import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:student_portal/data/classic/classic.dart';
import 'package:student_portal/features/overview/overview_screen.dart';
import 'package:student_portal/state/app_state.dart';

import 'classic_fixtures.dart';
import 'localized_app.dart';

void main() {
  testWidgets(
    'academic sections stay hidden until the classic site is linked',
    (tester) async {
      final state = AppState(classicSourceOverride: FakeClassicSource());
      await pumpLocalized(tester, OverviewScreen(state: state));

      expect(find.text('Integralizações'), findsNothing);
      expect(find.text('Índices Acadêmicos'), findsNothing);
    },
  );

  testWidgets('renders summary sections from returned portal data', (
    tester,
  ) async {
    final fake = FakeClassicSource()
      ..onGet(ClassicApi.portalPath, fixture('portal.html'));
    final state = AppState(classicSourceOverride: fake)..classicLinked = true;

    await pumpLocalized(tester, OverviewScreen(state: state));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('Resumo acadêmico'),
      400,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();

    expect(find.text('Resumo acadêmico'), findsOneWidget);
    expect(find.text('Integralizações'), findsOneWidget);
    expect(find.text('Índices Acadêmicos'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    expect(find.byType(GridView), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

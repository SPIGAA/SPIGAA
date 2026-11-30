import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:student_portal/data/classic/classic.dart';
import 'package:student_portal/features/courses/frequency_tab.dart';

import 'classic_fixtures.dart';
import 'localized_app.dart';

void main() {
  testWidgets('shows the frequency summary and attendance records', (
    tester,
  ) async {
    final absenceList = parseAbsences(
      parseDocument(fixture('frequency.html')),
    );
    expect(absenceList, isNotNull);
    await pumpLocalized(
      tester,
      FrequencyTab(
        data: absenceList,
        unavailable: false,
        error: null,
        onRetry: () {},
      ),
    );

    expect(find.text('Faltas registradas'), findsOneWidget);
    expect(find.text('Máximo permitido'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    expect(find.byType(ListTile), findsWidgets);
    expect(tester.takeException(), isNull);
  });
}

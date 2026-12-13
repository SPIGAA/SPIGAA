import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:student_portal/data/classic/classic.dart';
import 'package:student_portal/features/courses/attendance_tab.dart';

import 'classic_fixtures.dart';
import 'localized_app.dart';

void main() {
  testWidgets('shows the attendance summary and attendance records', (
    tester,
  ) async {
    final source = FakeClassicSource()
      ..onPost(
        '/sigaa/ensino/turma/consultar_turma.jsf',
        fixture('attendance.html'),
      );
    await pumpLocalized(
      tester,
      AttendanceTab(
        api: ClassicApi(source),
        base: parseDocument(fixture('course_base.html')),
        runner: testRunner(),
      ),
    );

    expect(find.text('Faltas registradas'), findsOneWidget);
    expect(find.text('Máximo permitido'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    expect(find.byType(ListTile), findsWidgets);
    expect(tester.takeException(), isNull);
  });
}

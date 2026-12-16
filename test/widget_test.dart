// Smoke test: the app boots to the login screen.

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:spigaa/app/app.dart';
import 'package:spigaa/data/session_record_store.dart';

void main() {
  SessionRecordStore.fileLockEnabled = false;

  testWidgets('boots to the login screen', (WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
    // Pin to Portuguese so the text assertion is stable regardless of the
    // host machine's locale (flutter_test defaults to en_US).
    await tester.pumpWidget(const SPIGAAApp(locale: Locale('pt')));
    await tester.pumpAndSettle();

    expect(find.text('A revolução começa aqui'), findsOneWidget);
    expect(find.text('Acesse sua conta'), findsNothing);
    expect(find.byIcon(Icons.school_rounded), findsOneWidget);
    final subtitle = find.text('Use seu usuário e senha do SIGAA');
    expect(subtitle, findsOneWidget);
    expect(tester.widget<Text>(subtitle).style?.fontSize, greaterThan(12));
    expect(find.byType(TextField), findsNWidgets(2));
    // Password managers need the fields grouped to offer saving on success.
    expect(find.byType(AutofillGroup), findsOneWidget);

    final fields = tester
        .widgetList<TextField>(find.byType(TextField))
        .toList();
    expect(fields[0].autofillHints, contains(AutofillHints.username));
    expect(fields[1].autofillHints, contains(AutofillHints.password));
  });
}

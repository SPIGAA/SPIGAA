import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:student_portal/app/l10n.dart';
import 'package:student_portal/features/profile/profile_screen.dart';
import 'package:student_portal/state/app_state.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('language preference persists and restores', () async {
    SharedPreferences.setMockInitialValues({});

    final state = AppState();
    await state.setLocalePreference(const Locale('en'));
    expect(state.localePreference, const Locale('en'));

    final rebooted = AppState();
    await rebooted.loadLocalePreference();
    expect(rebooted.localePreference, const Locale('en'));

    await rebooted.setLocalePreference(null);
    final systemDefault = AppState();
    await systemDefault.loadLocalePreference();
    expect(systemDefault.localePreference, isNull);
  });

  testWidgets('profile language setting changes app localization', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final state = AppState()..localePreference = const Locale('pt');
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      ListenableBuilder(
        listenable: state,
        builder: (context, _) => MaterialApp(
          locale: state.localePreference,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: ProfileScreen(state: state),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.drag(find.byType(ListView), const Offset(0, -500));
    await tester.pumpAndSettle();
    expect(find.text('Idioma'), findsOneWidget);
    expect(find.text('Sistema'), findsNWidgets(2));

    await tester.tap(find.text('English'));
    await tester.pumpAndSettle();

    expect(state.localePreference, const Locale('en'));
    expect(find.text('Language'), findsOneWidget);
    expect(find.text('Appearance'), findsOneWidget);
  });
}

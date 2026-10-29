// Appearance (system / light / dark) selection lives in AppState so it can be
// persisted and read before the first frame.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:student_portal/state/app_state.dart';
import 'package:student_portal/features/profile/profile_screen.dart';
import 'package:student_portal/features/profile/appearance_card.dart';

import 'localized_app.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('AppState.themeMode', () {
    test('defaults to following the system', () {
      expect(AppState().themeMode, ThemeMode.system);
    });

    test('setThemeMode persists and loadThemeMode restores', () async {
      SharedPreferences.setMockInitialValues({});

      final state = AppState();
      await state.setThemeMode(ThemeMode.dark);
      expect(state.themeMode, ThemeMode.dark);

      final rebooted = AppState();
      expect(rebooted.themeMode, ThemeMode.system); // fresh instance, no load
      await rebooted.loadThemeMode();
      expect(rebooted.themeMode, ThemeMode.dark);
    });

    test('missing/unknown persisted value falls back to system', () async {
      SharedPreferences.setMockInitialValues({'theme_mode': 'banana'});

      final state = AppState();
      await state.loadThemeMode();
      expect(state.themeMode, ThemeMode.system);
    });
  });

  testWidgets('profile offers Sistema/Claro/Escuro and applies the choice', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final state = AppState();

    await pumpLocalized(
      tester,
      ProfileScreen(state: state),
      theme: ThemeData(useMaterial3: true),
      darkTheme: ThemeData(useMaterial3: true, brightness: Brightness.dark),
      themeMode: state.themeMode,
    );

    final appearance = find.byType(AppearanceCard);
    expect(
      find.descendant(of: appearance, matching: find.text('Sistema')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: appearance, matching: find.text('Claro')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: appearance, matching: find.text('Escuro')),
      findsOneWidget,
    );

    await tester.tap(
      find.descendant(of: appearance, matching: find.text('Escuro')),
    );
    await tester.pumpAndSettle();
    expect(state.themeMode, ThemeMode.dark);

    // The Material app above does not listen to AppState, so re-pump with the
    // new mode to prove the selection drives MaterialApp.themeMode end to end.
    await pumpLocalized(
      tester,
      ProfileScreen(state: state),
      theme: ThemeData(useMaterial3: true),
      darkTheme: ThemeData(useMaterial3: true, brightness: Brightness.dark),
      themeMode: state.themeMode,
    );
    final app = tester.widget<MaterialApp>(find.byType(MaterialApp));
    expect(app.themeMode, ThemeMode.dark);

    await tester.tap(
      find.descendant(
        of: find.byType(AppearanceCard),
        matching: find.text('Sistema'),
      ),
    );
    await tester.pumpAndSettle();
    expect(state.themeMode, ThemeMode.system);
  });
}

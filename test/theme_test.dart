// Appearance preferences live in AppState so they can be persisted and read
// before the first frame.

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:spigaa/app/theme.dart';
import 'package:spigaa/features/profile/appearance_card.dart';
import 'package:spigaa/features/profile/profile_screen.dart';
import 'package:spigaa/state/app_state.dart';
import 'package:spigaa/state/ui/ui_state.dart';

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

    test(
      'load failure is exposed and cleared by a later successful load',
      () async {
        SharedPreferences.setMockInitialValues({'theme_mode': 42});

        final state = AppState();
        await state.loadThemeMode();
        expect(
          state.preferenceErrors[UIPreferenceOperation.loadThemeMode],
          isA<TypeError>(),
        );

        SharedPreferences.setMockInitialValues({'theme_mode': 'dark'});
        await state.loadThemeMode();
        expect(state.themeMode, ThemeMode.dark);
        expect(
          state.preferenceErrors.containsKey(
            UIPreferenceOperation.loadThemeMode,
          ),
          isFalse,
        );
      },
    );
  });

  group('AppState.themeColor', () {
    test('defaults to green', () {
      expect(AppState().themeColor, AppThemeColor.green);
    });

    test('setThemeColor persists and loadThemeColor restores', () async {
      SharedPreferences.setMockInitialValues({});

      final state = AppState();
      await state.setThemeColor(AppThemeColor.purple);
      expect(state.themeColor, AppThemeColor.purple);

      final rebooted = AppState();
      expect(rebooted.themeColor, AppThemeColor.green);
      await rebooted.loadThemeColor();
      expect(rebooted.themeColor, AppThemeColor.purple);
    });

    test('missing/unknown persisted value falls back to green', () async {
      SharedPreferences.setMockInitialValues({'theme_color': 'chartreuse'});

      final state = AppState();
      await state.loadThemeColor();
      expect(state.themeColor, AppThemeColor.green);
    });
  });

  test('selected palette generates light and dark themes', () {
    final light = AppTheme.lightFor(AppThemeColor.purple);
    final dark = AppTheme.darkFor(AppThemeColor.purple);

    expect(light.brightness, Brightness.light);
    expect(dark.brightness, Brightness.dark);
    expect(
      light.colorScheme.primary,
      isNot(AppTheme.light.colorScheme.primary),
    );
  });

  testWidgets('profile offers appearance and color controls', (tester) async {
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
    expect(
      find.descendant(of: appearance, matching: find.text('Cor do app')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: appearance, matching: find.byType(Tooltip)),
      findsNWidgets(8),
    );
    expect(
      find.descendant(of: appearance, matching: find.text('Azul')),
      findsNothing,
    );

    await tester.tap(
      find.descendant(of: appearance, matching: find.byTooltip('Azul')),
    );
    expect(state.themeColor, AppThemeColor.blue);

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

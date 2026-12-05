// Shared pump helper: wraps a widget in a MaterialApp with the app's
// localization wired up, pinned to Portuguese so text assertions are stable.

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:student_portal/app/l10n.dart';

/// Pumps [child] inside a localized MaterialApp (pt locale by default).
Future<void> pumpLocalized(
  WidgetTester tester,
  Widget child, {
  Locale locale = const Locale('pt'),
  ThemeData? theme,
  ThemeData? darkTheme,
  ThemeMode? themeMode,
  bool settle = true,
}) async {
  // Phone-sized surface: the 800x600 default is shorter than real phones and
  // too short for full-screen lists (ListView builds lazily — trailing
  // children like the profile's logout button simply wouldn't exist yet).
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);

  await tester.pumpWidget(
    MaterialApp(
      locale: locale,
      localizationsDelegates: appLocalizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      theme: theme,
      darkTheme: darkTheme,
      themeMode: themeMode,
      home: child,
    ),
  );
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    await tester.pump();
  }
}

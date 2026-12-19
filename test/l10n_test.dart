// The app must render localized strings and follow the active locale, so no
// user-facing label is hardcoded (docs/localization.md).

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:spigaa/app/l10n.dart';
import 'package:spigaa/features/profile/profile_screen.dart';
import 'package:spigaa/state/app_state.dart';

import 'localized_app.dart';

void main() {
  test('AppLocalizations exposes both pt and en', () {
    expect(AppLocalizations.supportedLocales, contains(const Locale('pt')));
    expect(AppLocalizations.supportedLocales, contains(const Locale('en')));
  });

  testWidgets('renders Portuguese labels for the pt locale', (tester) async {
    await pumpLocalized(tester, ProfileScreen(state: AppState()));

    expect(find.text('Perfil'), findsOneWidget);
    expect(find.text('Aparência'), findsOneWidget);
    expect(find.text('Sistema'), findsNWidgets(2));
    expect(find.text('Idioma'), findsOneWidget);
    await tester.drag(find.byType(ListView), const Offset(0, -500));
    await tester.pumpAndSettle();
    await tester.drag(find.byType(ListView), const Offset(0, -500));
    await tester.pumpAndSettle();
    expect(find.text('Sair'), findsWidgets);
    await tester.drag(find.byType(ListView), const Offset(0, -500));
    await tester.pumpAndSettle();
    expect(find.text('Licenças de código aberto'), findsOneWidget);
  });

  testWidgets('renders English labels for the en locale', (tester) async {
    await pumpLocalized(
      tester,
      ProfileScreen(state: AppState()),
      locale: const Locale('en'),
    );

    expect(find.text('Profile'), findsOneWidget);
    expect(find.text('Appearance'), findsOneWidget);
    expect(find.text('System'), findsNWidgets(2));
    expect(find.text('Language'), findsOneWidget);
    await tester.drag(find.byType(ListView), const Offset(0, -500));
    await tester.pumpAndSettle();
    await tester.drag(find.byType(ListView), const Offset(0, -500));
    await tester.pumpAndSettle();
    expect(find.text('Sign out'), findsWidgets);
    await tester.drag(find.byType(ListView), const Offset(0, -500));
    await tester.pumpAndSettle();
    expect(find.text('Open Source Licenses'), findsOneWidget);
    // The Portuguese label must not appear once the locale flips.
    expect(find.text('Perfil'), findsNothing);
    expect(find.text('Licenças de código aberto'), findsNothing);
  });
}

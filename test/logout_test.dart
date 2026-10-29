import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:student_portal/app/l10n.dart';
import 'package:student_portal/features/login/login_screen.dart';
import 'package:student_portal/features/profile/logout_button.dart';
import 'package:student_portal/features/profile/profile_screen.dart';
import 'package:student_portal/state/classic_credentials.dart';
import 'package:student_portal/state/app_state.dart';

void main() {
  testWidgets('logging out from profile returns to the login screen', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({'session_json': 'saved-session'});
    final state = AppState(classicCredentials: _NoopClassicCredentialsStore())
      ..status = AppStatus.ready;
    addTearDown(state.dispose);
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('pt'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: _LogoutTestRoot(state: state),
      ),
    );

    await tester.tap(find.text('Open profile'));
    await tester.pumpAndSettle();
    expect(find.byType(ProfileScreen), findsOneWidget);

    await tester.scrollUntilVisible(
      find.byType(LogoutButton),
      500,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.tap(find.byType(LogoutButton));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    await tester.tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(FilledButton),
      ),
    );
    await tester.pumpAndSettle();

    expect(state.status, AppStatus.loggedOut);
    expect(find.byType(LoginScreen), findsOneWidget);
    expect(find.byType(ProfileScreen), findsNothing);
    expect(
      (await SharedPreferences.getInstance()).getString('session_json'),
      isNull,
    );
  });
}

class _NoopClassicCredentialsStore extends ClassicCredentialsStore {
  @override
  Future<void> clear() async {}
}

class _LogoutTestRoot extends StatelessWidget {
  const _LogoutTestRoot({required this.state});

  final AppState state;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: state,
    builder: (context, _) => state.status == AppStatus.loggedOut
        ? LoginScreen(state: state)
        : Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () => Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => ProfileScreen(state: state),
                  ),
                ),
                child: const Text('Open profile'),
              ),
            ),
          ),
  );
}

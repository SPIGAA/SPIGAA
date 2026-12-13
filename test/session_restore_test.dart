import 'dart:async';
import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:student_portal/app/app.dart';
import 'package:student_portal/features/home/home_shell.dart';
import 'package:student_portal/features/login/login_screen.dart';
import 'package:student_portal/features/login/session_restore_screen.dart';
import 'package:student_portal/state/app_state.dart';

import 'cache/fake_cache_store.dart';

const _syntheticStudentId = 700001;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('restores a saved session without showing the login screen', (
    tester,
  ) async {
    final expiration = DateTime.now()
        .add(const Duration(minutes: 20))
        .millisecondsSinceEpoch;
    SharedPreferences.setMockInitialValues({
      'session_json': 'saved-access|saved-refresh|$expiration',
    });

    final profileRequestStarted = Completer<void>();
    final continueProfileRequest = Completer<void>();
    final client = MockClient((request) async {
      switch (request.url.path) {
        case '/user':
          if (!profileRequestStarted.isCompleted) {
            profileRequestStarted.complete();
          }
          await continueProfileRequest.future;
          return http.Response(
            jsonEncode({
              'usuario': 'student',
              'nome': 'Test',
              'sobrenome': 'Student',
              'email': 'student@example.invalid',
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        case '/v1/matriculas':
          return http.Response(
            jsonEncode([
              {
                'matricula': 1001,
                'idDiscente': _syntheticStudentId,
                'curso': 'Sample course',
                'ano': 2026,
                'periodo': 1,
              },
            ]),
            200,
            headers: {'content-type': 'application/json'},
          );
        case '/v1/horarios/$_syntheticStudentId':
          return http.Response(
            '[]',
            200,
            headers: {'content-type': 'application/json'},
          );
        default:
          return http.Response('Not found', 404);
      }
    });

    final state = AppState(client: client, cacheStore: FakeCacheStore());
    await tester.pumpWidget(
      StudentPortalApp(state: state, locale: const Locale('en')),
    );
    await tester.pump();

    expect(find.byType(SessionRestoreScreen), findsOneWidget);
    expect(find.byType(LoginScreen), findsNothing);
    expect(find.byType(TextField), findsNothing);
    expect(
      find.byKey(const ValueKey('session-restore-app-icon')),
      findsOneWidget,
    );
    expect(find.byIcon(Icons.school_rounded), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.text('Restoring your saved session...'), findsNothing);

    await profileRequestStarted.future;
    continueProfileRequest.complete();
    await tester.pumpAndSettle();

    expect(find.byType(HomeShell), findsOneWidget);
    expect(find.byType(LoginScreen), findsNothing);
  });

  testWidgets(
    'keeps a saved session and offers retry when restore is offline',
    (tester) async {
      const savedSession = 'saved-access|saved-refresh|1900000000000';
      SharedPreferences.setMockInitialValues({'session_json': savedSession});
      final client = MockClient((_) async => http.Response('Unavailable', 503));
      final state = AppState(client: client, cacheStore: FakeCacheStore());

      await tester.pumpWidget(
        StudentPortalApp(state: state, locale: const Locale('en')),
      );
      await tester.pumpAndSettle();

      expect(find.byType(SessionRestoreScreen), findsOneWidget);
      expect(find.byType(LoginScreen), findsNothing);
      expect(find.text("Couldn't restore your session"), findsOneWidget);
      expect(
        (await SharedPreferences.getInstance()).getString('session_json'),
        savedSession,
      );
    },
  );
}

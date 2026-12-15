import 'dart:async';
import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:student_portal/app/app.dart';
import 'package:student_portal/core/models/classic.dart';
import 'package:student_portal/data/classic/classic_cache.dart';
import 'package:student_portal/data/classic/classic_cache_codec.dart';
import 'package:student_portal/features/home/home_shell.dart';
import 'package:student_portal/features/login/login_screen.dart';
import 'package:student_portal/features/login/session_restore_screen.dart';
import 'package:student_portal/state/app_state.dart';
import 'package:student_portal/state/classic_credentials.dart';

import 'classic_fixtures.dart';

const _syntheticStudentId = 700001;

class _MemoryCacheStorage implements ClassicCacheStorage {
  final Map<String, Map<String, dynamic>> snapshots = {};

  @override
  Future<Map<String, dynamic>?> read(String accountScope) async =>
      snapshots[accountScope];

  @override
  Future<void> write(
    String accountScope,
    Map<String, dynamic> value,
  ) async {
    snapshots[accountScope] = Map<String, dynamic>.from(value);
  }

  @override
  Future<void> delete(String accountScope) async {
    snapshots.remove(accountScope);
  }
}

class _StubCredentials extends ClassicCredentialsStore {
  @override
  Future<ClassicCredentials?> read() async => const ClassicCredentials(
    username: 'student',
    password: 'unused-test-password',
  );
}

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

    final state = AppState(client: client);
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
      final state = AppState(client: client);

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

  testWidgets(
    'opens saved SIGAA data offline even when the Meu IFSC token is missing',
    (tester) async {
      SharedPreferences.setMockInitialValues({'classic_linked': true});

      final storage = _MemoryCacheStorage();
      final cache = ClassicCacheRepository(storage: storage);
      await cache.activate('student');
      await cache.writeResource(
        'news',
        ClassicCacheCodec.encodeNews([
          const PortalNews(
            id: 'offline-news-without-token',
            title: 'Notícia disponível sem sessão principal',
            description: 'Conteúdo persistido localmente.',
          ),
        ]),
      );
      cache.deactivate();

      final state = AppState(
        client: MockClient((_) async => http.Response('Unavailable', 503)),
        classicCredentials: _StubCredentials(),
        classicCacheRepository: cache,
        classicSourceOverride: FakeClassicSource(),
      );

      await tester.pumpWidget(
        StudentPortalApp(state: state, locale: const Locale('pt')),
      );
      await tester.pumpAndSettle();

      expect(state.status, AppStatus.ready);
      expect(state.offlineCacheMode, isTrue);
      expect(find.byType(HomeShell), findsOneWidget);
      expect(find.byType(LoginScreen), findsNothing);
      expect(
        find.text('Notícia disponível sem sessão principal'),
        findsOneWidget,
      );
      expect(find.textContaining('Modo offline:'), findsOneWidget);
    },
  );

  testWidgets(
    'opens the home shell with persisted SIGAA data when startup is offline',
    (tester) async {
      final expiration = DateTime.now()
          .add(const Duration(minutes: 20))
          .millisecondsSinceEpoch;
      SharedPreferences.setMockInitialValues({
        'session_json': 'saved-access|saved-refresh|$expiration',
        'classic_linked': true,
      });

      final storage = _MemoryCacheStorage();
      var writeOldTimestamp = true;
      final cache = ClassicCacheRepository(
        storage: storage,
        // Make the snapshot stale so the test proves offline mode suppresses
        // background revalidation instead of only relying on the TTL.
        clock: () => writeOldTimestamp
            ? DateTime.now().subtract(const Duration(days: 2))
            : DateTime.now(),
      );
      await cache.activate('student');
      await cache.writeResource(
        'news',
        ClassicCacheCodec.encodeNews([
          const PortalNews(
            id: 'offline-news-1',
            title: 'Aviso salvo offline',
            description: 'Este aviso precisa aparecer sem rede.',
          ),
        ]),
      );
      writeOldTimestamp = false;
      cache.deactivate();

      final requestStarted = Completer<void>();
      final finishRequest = Completer<http.Response>();
      final client = MockClient((_) {
        if (!requestStarted.isCompleted) requestStarted.complete();
        return finishRequest.future;
      });
      final source = FakeClassicSource();
      final state = AppState(
        client: client,
        classicCredentials: _StubCredentials(),
        classicCacheRepository: cache,
        classicSourceOverride: source,
      );

      await tester.pumpWidget(
        StudentPortalApp(state: state, locale: const Locale('en')),
      );
      await requestStarted.future;
      await tester.pump();

      // The shell and cached content are visible before the primary API
      // responds, so startup does not wait for a network timeout.
      expect(state.status, AppStatus.ready);
      expect(state.offlineCacheMode, isTrue);
      expect(find.byType(HomeShell), findsOneWidget);
      expect(find.text('Aviso salvo offline'), findsOneWidget);

      finishRequest.complete(http.Response('Unavailable', 503));
      await tester.pumpAndSettle();

      expect(state.status, AppStatus.ready);
      expect(state.offlineCacheMode, isTrue);
      expect(state.classicContent.news, hasLength(1));
      expect(state.classicContent.newsCacheIsStale, isTrue);
      expect(source.log, isEmpty);
      expect(find.byType(HomeShell), findsOneWidget);
      expect(find.byType(SessionRestoreScreen), findsNothing);
      expect(find.text('Aviso salvo offline'), findsOneWidget);
      expect(find.textContaining('Offline mode:'), findsOneWidget);
      expect(
        (await SharedPreferences.getInstance()).getString('session_json'),
        'saved-access|saved-refresh|$expiration',
      );
    },
  );

}

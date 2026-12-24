import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:spigaa/app/app.dart';
import 'package:spigaa/core/models/classic.dart';
import 'package:spigaa/data/cache/academic_cache.dart';
import 'package:spigaa/data/session_record_store.dart';
import 'package:spigaa/features/home/home_shell.dart';
import 'package:spigaa/features/login/login_screen.dart';
import 'package:spigaa/features/login/session_restore_screen.dart';
import 'package:spigaa/state/app_state.dart';
import 'package:spigaa/state/classic_credentials.dart';

const _syntheticStudentId = 700001;

/// Secure storage is not available in unit tests; the logout path must not
/// fail because of the missing platform plugin.
class _StubCredentials extends ClassicCredentialsStore {
  _StubCredentials([this.credentials]);

  final ClassicCredentials? credentials;

  @override
  Future<ClassicCredentials?> read() async => credentials;

  @override
  Future<void> save(String username, String password) async {}

  @override
  Future<void> clear() async {}
}

/// Credential store whose read always fails, modeling an unreadable secure
/// storage during restore (distinct from a genuinely missing owner).
class _FailingReadCredentials extends ClassicCredentialsStore {
  _FailingReadCredentials(this.credentials);

  final ClassicCredentials? credentials;

  @override
  Future<ClassicCredentials?> read() async => throw StateError('injected credential read failure');

  @override
  Future<void> save(String username, String password) async {}

  @override
  Future<void> clear() async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('expired restore preserves a newer session record', () async {
    const expiredRecord = 'expired-access|expired-refresh|1900000000000';
    const newerRecord = 'new-access|new-refresh|1900000000000';
    SharedPreferences.setMockInitialValues({'session_json': expiredRecord});
    final client = MockClient((request) async {
      switch (request.url.path) {
        case '/user':
          if (request.headers['Authorization'] == 'Bearer expired-access') {
            return http.Response('unauthorized', 401);
          }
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
        case '/oauth/token':
          final prefs = await SharedPreferences.getInstance();
          await prefs.setString('session_json', newerRecord);
          return http.Response('expired refresh token', 401);
        case '/v1/matriculas':
          return http.Response('[]', 200);
        default:
          return http.Response('Not found', 404);
      }
    });
    final state = AppState(client: client);
    addTearDown(state.dispose);

    await state.restore();

    expect(state.status, AppStatus.ready);
    expect(state.hasSession, isTrue);
    expect(
      (await SharedPreferences.getInstance()).getString('session_json'),
      newerRecord,
    );
  });
  SessionRecordStore.fileLockEnabled = false;

  testWidgets('restores a saved session without showing the login screen', (
    tester,
  ) async {
    final expiration = DateTime.now().add(const Duration(minutes: 20)).millisecondsSinceEpoch;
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
      SPIGAAApp(state: state, locale: const Locale('en')),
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

  test(
    'offline restore hydrates the saved classic cache for the linked account',
    () async {
      final temp = await Directory.systemTemp.createTemp('spigaa-offline-');
      addTearDown(() => temp.delete(recursive: true));
      final cache = ClassicAcademicCache(rootDirectory: temp);
      final sync = ClassicAcademicSyncService(cache: cache);
      await sync.recordCourseSections(
        classicCacheAccountScope('alice'),
        const [
          CourseSection(courseSectionId: 'A', name: 'Cached Course'),
        ],
      );
      SharedPreferences.setMockInitialValues({
        'session_json': 'saved-access|saved-refresh|1900000000000',
        classicLinkedPreferenceKey: true,
      });
      final client = MockClient((_) async => http.Response('Unavailable', 503));
      final state = AppState(
        client: client,
        classicCredentials: _StubCredentials(
          const ClassicCredentials(username: 'alice', password: 'pw'),
        ),
        classicCache: cache,
        classicSync: sync,
      );
      addTearDown(state.dispose);

      await state.restore();

      // The transient failure keeps the retryable status (rendered as the
      // home shell plus offline banner)…
      expect(state.status, AppStatus.restoreError);
      // …while the session-scoped cache is hydrated and viewable offline.
      expect(state.hasCachedClassicData, isTrue);
      expect(state.viewingCachedData, isFalse);
      expect(state.classicContent.courses?.single.name, 'Cached Course');
      state.viewCachedClassicData();
      expect(state.viewingCachedData, isTrue);
    },
  );

  test(
    'a failed credential read defers outstanding cache deletions on restore',
    () async {
      final temp = await Directory.systemTemp.createTemp('spigaa-restore-defer-');
      addTearDown(() => temp.delete(recursive: true));
      final aliceScope = classicCacheAccountScope('alice');
      final bobScope = classicCacheAccountScope('bob');
      final cache = ClassicAcademicCache(rootDirectory: temp);
      final sync = ClassicAcademicSyncService(cache: cache);
      await sync.recordCourseSections(aliceScope, const [
        CourseSection(courseSectionId: 'A', name: 'Alice Cache'),
      ]);
      await sync.recordCourseSections(bobScope, const [
        CourseSection(courseSectionId: 'B', name: 'Bob Cache'),
      ]);
      SharedPreferences.setMockInitialValues({
        'session_json': 'saved-access|saved-refresh|1900000000000',
        classicLinkedPreferenceKey: true,
        classicPendingCacheDeletionsKey: <String>[aliceScope],
      });
      final client = MockClient((_) async => http.Response('Unavailable', 503));
      // Bob is the active account, but the credential read fails: the restore
      // cannot verify which outstanding scope belongs to the offline account.
      final state = AppState(
        client: client,
        classicCredentials: _FailingReadCredentials(
          const ClassicCredentials(username: 'bob', password: 'pw'),
        ),
        classicCache: cache,
        classicSync: sync,
      );
      addTearDown(state.dispose);

      await state.restore();
      expect(state.status, AppStatus.restoreError);

      // An unreadable owner must not authorize draining the ledger: alice's
      // outstanding deletion and both caches stay intact for a later retry.
      expect((await cache.read(aliceScope)).entries, isNotEmpty);
      expect((await cache.read(bobScope)).entries, isNotEmpty);
      expect(
        (await SharedPreferences.getInstance()).getStringList(classicPendingCacheDeletionsKey),
        [aliceScope],
      );
    },
  );

  test(
    'genuinely missing credentials still drain outstanding scopes on restore',
    () async {
      final temp = await Directory.systemTemp.createTemp('spigaa-restore-drain-');
      addTearDown(() => temp.delete(recursive: true));
      final aliceScope = classicCacheAccountScope('alice');
      final cache = ClassicAcademicCache(rootDirectory: temp);
      final sync = ClassicAcademicSyncService(cache: cache);
      await sync.recordCourseSections(aliceScope, const [
        CourseSection(courseSectionId: 'A', name: 'Alice Cache'),
      ]);
      SharedPreferences.setMockInitialValues({
        'session_json': 'saved-access|saved-refresh|1900000000000',
        classicLinkedPreferenceKey: true,
        classicPendingCacheDeletionsKey: <String>[aliceScope],
      });
      final client = MockClient((_) async => http.Response('Unavailable', 503));
      // The read succeeds and reports no owner: nothing is being viewed
      // offline, so the outstanding obligation can be drained safely.
      final state = AppState(
        client: client,
        classicCredentials: _StubCredentials(),
        classicCache: cache,
        classicSync: sync,
      );
      addTearDown(state.dispose);

      await state.restore();
      expect(state.status, AppStatus.restoreError);

      expect((await cache.read(aliceScope)).entries, isEmpty);
      expect(
        (await SharedPreferences.getInstance()).getStringList(classicPendingCacheDeletionsKey),
        isEmpty,
      );
    },
  );

  testWidgets(
    'keeps a saved session and opens the home shell when restore is offline',
    (tester) async {
      const savedSession = 'saved-access|saved-refresh|1900000000000';
      SharedPreferences.setMockInitialValues({'session_json': savedSession});
      final client = MockClient((_) async => http.Response('Unavailable', 503));
      final state = AppState(client: client);

      await tester.pumpWidget(
        SPIGAAApp(state: state, locale: const Locale('en')),
      );
      await tester.pumpAndSettle();

      expect(find.byType(HomeShell), findsOneWidget);
      expect(find.byType(SessionRestoreScreen), findsNothing);
      expect(find.byType(LoginScreen), findsNothing);
      expect(
        find.byKey(const ValueKey('offline-cache-banner')),
        findsOneWidget,
      );
      expect(
        find.text(
          'Your saved session is still available, but we couldn\'t load your '
          'data. Check your connection and try again.',
        ),
        findsOneWidget,
      );
      expect(
        (await SharedPreferences.getInstance()).getString('session_json'),
        savedSession,
      );
    },
  );

  test('persists a refreshed session before a later request fails', () async {
    const savedSession = 'saved-access|saved-refresh|1900000000000';
    SharedPreferences.setMockInitialValues({'session_json': savedSession});
    final client = MockClient((request) async {
      switch (request.url.path) {
        case '/user':
          if (request.headers['Authorization'] == 'Bearer saved-access') {
            return http.Response('unauthorized', 401);
          }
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
        case '/oauth/token':
          return http.Response(
            jsonEncode({
              'access_token': 'refreshed-access',
              'refresh_token': 'refreshed-refresh',
              'expires_in': 3600,
            }),
            200,
          );
        case '/v1/matriculas':
          return http.Response('Unavailable', 503);
        default:
          return http.Response('Not found', 404);
      }
    });
    final state = AppState(client: client);
    addTearDown(state.dispose);

    await state.restore();

    expect(state.status, AppStatus.restoreError);
    expect(state.hasSession, isTrue);
    expect(
      (await SharedPreferences.getInstance()).getString('session_json'),
      startsWith('refreshed-access|refreshed-refresh|'),
    );
  });

  test('restore follows sign-in path when session expiry and persistence both fail', () async {
    const savedSession = 'saved-access|saved-refresh|1900000000000';
    SharedPreferences.setMockInitialValues({
      'session_json': savedSession,
      sessionOwnerTransferKey: 'malformed',
    });
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final client = MockClient((request) async {
      switch (request.url.path) {
        case '/user':
          return http.Response('unauthorized', 401);
        case '/oauth/token':
          return http.Response(
            jsonEncode({
              'access_token': 'refreshed-access',
              'refresh_token': 'refreshed-refresh',
              'expires_in': 3600,
            }),
            200,
          );
        default:
          return http.Response('Not found', 404);
      }
    });
    final state = AppState(
      client: client,
      classicCredentials: _StubCredentials(),
    );
    addTearDown(state.dispose);

    await state.restore();

    expect(state.status, AppStatus.loggedOut);
    expect(state.hasSession, isFalse);
    expect(
      (await SharedPreferences.getInstance()).getString('session_json'),
      isNull,
    );
  });

  test(
    'successful request still reports refreshed-session persistence failure',
    () async {
      const savedSession = 'saved-access|saved-refresh|1900000000000';
      SharedPreferences.setMockInitialValues({
        'session_json': savedSession,
        sessionOwnerTransferKey: 'malformed',
      });
      var enrollmentRequests = 0;
      final client = MockClient((request) async {
        switch (request.url.path) {
          case '/user':
            if (request.headers['Authorization'] == 'Bearer saved-access') {
              return http.Response('unauthorized', 401);
            }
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
          case '/oauth/token':
            return http.Response(
              jsonEncode({
                'access_token': 'refreshed-access',
                'refresh_token': 'refreshed-refresh',
                'expires_in': 3600,
              }),
              200,
            );
          case '/v1/matriculas':
            enrollmentRequests++;
            return http.Response('[]', 200);
          default:
            return http.Response('Not found', 404);
        }
      });
      final state = AppState(client: client);
      addTearDown(state.dispose);

      await state.restore();

      expect(state.status, AppStatus.restoreError);
      expect(state.hasSession, isTrue);
      expect(enrollmentRequests, 0);
      expect(
        (await SharedPreferences.getInstance()).getString('session_json'),
        savedSession,
      );
    },
  );
}

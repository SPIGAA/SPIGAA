// Tests for the isolation of the SIGAA portal session (CodeRabbit
// architecture finding 2).
//
// The portal does not expose the principal it is serving: the app has no
// identifier for the WebView session, so it cannot prove that the session
// belongs to the account that is signing in. The only fail-closed action
// available is to drop the session itself when the account changes, so a
// later link starts from a clean portal instead of reusing the cookies of a
// previous account.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:student_portal/data/auth_service.dart';
import 'package:student_portal/data/classic/classic_errors.dart';
import 'package:student_portal/data/session.dart';
import 'package:student_portal/features/classic/classic_data_controller.dart';
import 'package:student_portal/state/app_state.dart';

import 'cache/fake_cache_store.dart';

const _studentId = 700001;

/// Records the cookie cleanups the app asks for.
class _CookieRecorder {
  /// How often the portal cookies were dropped.
  int clearCalls = 0;

  /// The cleanup the controller uses.
  Future<void> clear() async {
    clearCalls++;
  }
}

class _StubAuth extends AuthService {
  @override
  Future<Session> login(String username, String password) async => Session(
    accessToken: 'test-access',
    refreshToken: 'test-refresh',
    expiresAt: DateTime.now().add(const Duration(hours: 1)),
  );
}

/// Serves the profile, enrollments and schedule the app loads on sign-in.
http.Client _apiClient({String username = 'aluno-a'}) =>
    MockClient((request) async {
      if (request.url.path == '/user') {
        return http.Response(
          jsonEncode({
            'usuario': username,
            'nome': 'Teste',
            'sobrenome': 'Aluno',
            'email': 'aluno@example.invalid',
          }),
          200,
        );
      }
      if (request.url.path == '/v1/matriculas') {
        return http.Response(
          jsonEncode([
            {
              'matricula': 1001,
              'idDiscente': _studentId,
              'curso': 'Sample course',
              'ano': 2026,
              'periodo': 1,
            },
          ]),
          200,
        );
      }
      if (request.url.path == '/v1/horarios/$_studentId') {
        return http.Response('[]', 200);
      }
      return http.Response('Not found', 404);
    });

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('the portal session can be dropped without the transport', () {
    test('clearPortalCookies asks for the cleanup', () async {
      final recorder = _CookieRecorder();
      final controller = ClassicDataController(clearCookies: recorder.clear);
      addTearDown(controller.dispose);

      await controller.clearPortalCookies();

      expect(recorder.clearCalls, 1);
      expect(controller.status, ClassicDataStatus.needsRelink);
      expect(controller.portalSessionTrusted, isFalse);
    });

    test('a cleanup failure leaves the session untrusted', () async {
      final controller = ClassicDataController(
        clearCookies: () async => throw StateError('no platform'),
      );
      addTearDown(controller.dispose);

      expect(await controller.clearPortalCookies(), isFalse);
      expect(controller.portalSessionTrusted, isFalse);
    });
  });

  group('an account switch drops the previous portal session', () {
    test('the cookies are cleared when the account changes', () async {
      SharedPreferences.setMockInitialValues({});
      final cache = FakeCacheStore();
      final recorder = _CookieRecorder();

      final state = AppState(
        auth: _StubAuth(),
        client: _apiClient(username: 'aluno-a'),
        cacheStore: cache,
        classicDataOverride: ClassicDataController(
          clearCookies: recorder.clear,
        ),
      );
      addTearDown(state.dispose);

      // The first account: nothing to drop yet.
      await state.login('aluno-a', 'secret');
      expect(recorder.clearCalls, 0);

      // The second account signs in on the same installation: the portal
      // session of the first one must not survive the switch.
      final other = AppState(
        auth: _StubAuth(),
        client: _apiClient(username: 'aluno-b'),
        cacheStore: cache,
        classicDataOverride: ClassicDataController(
          clearCookies: recorder.clear,
        ),
      );
      addTearDown(other.dispose);
      await other.login('aluno-b', 'secret');

      expect(recorder.clearCalls, 1);
    });

    test('same-controller switch clears response cache and requires relink', () async {
      SharedPreferences.setMockInitialValues({});
      final cache = FakeCacheStore();
      final recorder = _CookieRecorder();
      final portal = ClassicDataController(clearCookies: recorder.clear);
      final state = AppState(
        auth: _StubAuth(),
        client: _apiClient(),
        cacheStore: cache,
        classicDataOverride: portal,
      );
      addTearDown(state.dispose);

      await state.login('aluno-a', 'secret');
      portal.seedCacheForTest(
        '/sigaa/portal.jsf',
        '<html>account A response</html>',
        DateTime.now(),
      );
      await state.markClassicLinked();

      await state.login('aluno-b', 'secret');

      expect(recorder.clearCalls, 1);
      expect(portal.hasCachedEntry('/sigaa/portal.jsf'), isFalse);
      expect(portal.portalSessionTrusted, isFalse);
      expect(state.classicLinked, isFalse);
      await expectLater(
        portal.get('/sigaa/portal.jsf'),
        throwsA(isA<ClassicNeedsRelinkException>()),
      );
    });

    test('failed cleanup keeps switched portal unusable', () async {
      SharedPreferences.setMockInitialValues({});
      final cache = FakeCacheStore();
      final portal = ClassicDataController(
        clearCookies: () async => throw StateError('cleanup failed'),
      );
      final state = AppState(
        auth: _StubAuth(),
        client: _apiClient(),
        cacheStore: cache,
        classicDataOverride: portal,
      );
      addTearDown(state.dispose);

      await state.login('aluno-a', 'secret');
      portal.seedCacheForTest(
        '/sigaa/portal.jsf',
        '<html>account A response</html>',
        DateTime.now(),
      );
      await state.login('aluno-b', 'secret');

      expect(state.status, AppStatus.ready);
      expect(state.classicLinked, isFalse);
      expect(portal.portalSessionTrusted, isFalse);
      expect(portal.hasCachedEntry('/sigaa/portal.jsf'), isFalse);
      await expectLater(
        portal.get('/sigaa/portal.jsf'),
        throwsA(isA<ClassicNeedsRelinkException>()),
      );
    });

    test('the same account keeps its portal session', () async {
      SharedPreferences.setMockInitialValues({});
      final cache = FakeCacheStore();
      final recorder = _CookieRecorder();

      final state = AppState(
        auth: _StubAuth(),
        client: _apiClient(username: 'aluno-a'),
        cacheStore: cache,
        classicDataOverride: ClassicDataController(
          clearCookies: recorder.clear,
        ),
      );
      addTearDown(state.dispose);

      await state.login('aluno-a', 'secret');
      // The same name signs in again: the portal session still belongs to
      // that account and is kept.
      await state.login('aluno-a', 'secret');

      expect(recorder.clearCalls, 0);
    });
  });
}

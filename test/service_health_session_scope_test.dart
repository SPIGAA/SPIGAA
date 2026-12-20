import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:spigaa/data/auth_failures.dart';
import 'package:spigaa/data/auth_service.dart';
import 'package:spigaa/data/classic/classic.dart';
import 'package:spigaa/data/health/service_health.dart';
import 'package:spigaa/data/session.dart';
import 'package:spigaa/state/app_state.dart';
import 'package:spigaa/state/classic_credentials.dart';

import 'classic_fixtures.dart';

class _FailingAuth extends AuthService {
  @override
  Future<Session> login(String username, String password) async {
    throw AuthException(
      'bad credentials',
      kind: AuthFailure.badCredentials,
      hop: 'POST /login',
    );
  }
}

class _NoopCredentials extends ClassicCredentialsStore {
  @override
  Future<ClassicCredentials?> read() async => null;

  @override
  Future<void> save(String username, String password) async {}

  @override
  Future<void> clear() async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('drops health observations bound to a previous session generation', () async {
    SharedPreferences.setMockInitialValues({});
    final fake = FakeClassicSource()..onGet(ClassicApi.portalPath, fixture('portal.html'));
    final state = AppState(
      auth: _FailingAuth(),
      classicCredentials: _NoopCredentials(),
      classicSourceOverride: fake,
    );
    addTearDown(state.dispose);

    // Bound to the generation before the session transition.
    final staleApi = state.createClassicApi();

    // A login attempt is a session transition and resets traffic state.
    await state.login('user', 'pass');
    expect(state.serviceHealth.sigaaWeb.level, ServiceHealthLevel.unknown);

    await staleApi.courseSections();
    expect(
      state.serviceHealth.sigaaWeb.level,
      ServiceHealthLevel.unknown,
      reason: 'a completion from the previous session must not be recorded',
    );
    expect(state.serviceHealth.sigaaWeb.lastOutcome, isNull);

    // A client created after the transition reports normally.
    final currentApi = state.createClassicApi();
    await currentApi.courseSections();
    expect(state.serviceHealth.sigaaWeb.level, ServiceHealthLevel.healthy);
    expect(state.serviceHealth.sigaaWeb.lastOutcome, ServiceHealthOutcome.success);
  });
}

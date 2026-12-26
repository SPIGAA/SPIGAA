import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:spigaa/data/auth_failures.dart';
import 'package:spigaa/data/auth_service.dart';
import 'package:spigaa/data/cache/academic_cache.dart';
import 'package:spigaa/data/session.dart';
import 'package:spigaa/data/session_record_store.dart';
import 'package:spigaa/integration/classic/classic_data_controller.dart';
import 'package:spigaa/state/app_state.dart';
import 'package:spigaa/state/classic_credentials.dart';

const _oldRecord = 'old-access|old-refresh|1900000000000';
const _freshRecord = 'fresh-access|fresh-refresh|1900000000000';

const _profile = <String, dynamic>{
  'usuario': 'student',
  'nome': 'Test',
  'sobrenome': 'Student',
  'email': 'student@example.invalid',
};

Session _sessionFor(String record) {
  final parts = record.split('|');
  return Session(
    accessToken: parts[0],
    refreshToken: parts[1],
    expiresAt: DateTime.fromMillisecondsSinceEpoch(int.parse(parts[2])),
  );
}

class _ScriptedAuth extends AuthService {
  _ScriptedAuth({this.onLogin});

  Future<Session> Function(String username, String password)? onLogin;
  int loginCalls = 0;
  int refreshCalls = 0;

  @override
  Future<Session> login(String username, String password) async {
    loginCalls++;
    final handler = onLogin;
    if (handler != null) return handler(username, password);
    throw StateError('unexpected login');
  }

  @override
  Future<Session> refresh(Session session) async {
    refreshCalls++;
    throw AuthException(
      friendlyMessage(AuthFailure.sessionExpired),
      kind: AuthFailure.sessionExpired,
      hop: 'refresh',
    );
  }
}

class _MemoryCreds extends ClassicCredentialsStore {
  _MemoryCreds(this.credentials);

  ClassicCredentials? credentials;
  int saves = 0;
  int clears = 0;

  @override
  Future<ClassicCredentials?> read() async => credentials;

  @override
  Future<void> save(String username, String password) async {
    saves++;
    credentials = ClassicCredentials(username: username, password: password);
  }

  @override
  Future<void> clear() async {
    clears++;
    credentials = null;
  }
}

class _FlakyReadCreds extends _MemoryCreds {
  _FlakyReadCreds(super.credentials);

  bool failReads = true;
  int readCalls = 0;

  @override
  Future<ClassicCredentials?> read() async {
    readCalls++;
    if (failReads) {
      throw StateError('injected temporary credential read failure');
    }
    return super.read();
  }
}

MockClient _expiredClient({
  String acceptedToken = 'fresh-access',
  String acceptedProfileUser = 'student',
}) {
  return MockClient((request) async {
    switch (request.url.path) {
      case '/user':
        if (request.headers['Authorization'] != 'Bearer $acceptedToken') {
          return http.Response('unauthorized', 401);
        }
        return http.Response(
          jsonEncode({..._profile, 'usuario': acceptedProfileUser}),
          200,
          headers: {'content-type': 'application/json'},
        );
      case '/v1/matriculas':
        return http.Response('[]', 200);
      default:
        return http.Response('Not found', 404);
    }
  });
}

Future<void> _waitFor(bool Function() check) async {
  for (var i = 0; i < 200; i++) {
    if (check()) return;
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  fail('condition was not met');
}

Future<(ClassicAcademicCache, ClassicAcademicSyncService)> _cacheFor(
  String label,
) async {
  final temp = await Directory.systemTemp.createTemp('spigaa-reauth-$label-');
  addTearDown(() => temp.delete(recursive: true));
  final cache = ClassicAcademicCache(rootDirectory: temp);
  return (cache, ClassicAcademicSyncService(cache: cache));
}

class _VerifyingClassicData extends ClassicDataController {
  final attempted = Completer<ClassicCredentials>();
  final verified = Completer<bool>();

  @override
  Future<bool> verifyAccountForAutoLink(ClassicCredentials credentials) {
    attempted.complete(credentials);
    return verified.future;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SessionRecordStore.fileLockEnabled = false;

  Future<SharedPreferences> seedBoundSession({
    String record = _oldRecord,
    String username = 'student',
  }) async {
    SharedPreferences.setMockInitialValues({sessionRecordKey: record});
    final prefs = await SharedPreferences.getInstance();
    await writeSessionAccountBinding(prefs, record, username);
    return prefs;
  }

  test('expired primary session reauthenticates, persists, and retries', () async {
    final prefs = await seedBoundSession();
    final creds = _MemoryCreds(
      const ClassicCredentials(username: 'student', password: 'pw'),
    );
    var loginUsername = '';
    var loginPassword = '';
    final auth = _ScriptedAuth(
      onLogin: (username, password) async {
        loginUsername = username;
        loginPassword = password;
        return _sessionFor(_freshRecord);
      },
    );
    final state = AppState(
      auth: auth,
      client: _expiredClient(),
      classicCredentials: creds,
    );
    addTearDown(state.dispose);

    await state.restore();

    expect(state.status, AppStatus.ready);
    expect(state.hasSession, isTrue);
    expect(auth.refreshCalls, 1);
    expect(auth.loginCalls, 1);
    expect(loginUsername, 'student');
    expect(loginPassword, 'pw');
    expect(prefs.getString(sessionRecordKey), _freshRecord);
    expect(sessionAccountForRecord(prefs, _freshRecord), 'student');
    expect(sessionAccountForRecord(prefs, _oldRecord), isNull);
  });

  test('concurrent expiries share one reauthentication attempt', () async {
    const initialRecord = 'initial-access|initial-refresh|1900000000000';
    final prefs = await seedBoundSession(record: initialRecord);
    final creds = _MemoryCreds(
      const ClassicCredentials(username: 'student', password: 'pw'),
    );
    var acceptedToken = 'initial-access';
    final enteredLogin = Completer<void>();
    final releaseLogin = Completer<void>();
    final auth = _ScriptedAuth(
      onLogin: (username, password) async {
        if (!enteredLogin.isCompleted) enteredLogin.complete();
        await releaseLogin.future;
        return _sessionFor(_freshRecord);
      },
    );
    final state = AppState(
      auth: auth,
      client: MockClient((request) async {
        switch (request.url.path) {
          case '/user':
            if (request.headers['Authorization'] != 'Bearer $acceptedToken') {
              return http.Response('unauthorized', 401);
            }
            return http.Response(
              jsonEncode(_profile),
              200,
              headers: {'content-type': 'application/json'},
            );
          case '/v1/matriculas':
            return http.Response('[]', 200);
          default:
            return http.Response('Not found', 404);
        }
      }),
      classicCredentials: creds,
    );
    addTearDown(state.dispose);

    await state.restore();
    expect(state.status, AppStatus.ready);
    expect(auth.loginCalls, 0);

    // Expire the session, then let two refreshes race into reauth.
    acceptedToken = 'fresh-access';
    final firstRefresh = state.refresh();
    final secondRefresh = state.refresh();
    await enteredLogin.future;
    for (var i = 0; i < 20; i++) {
      await Future<void>.delayed(Duration.zero);
    }
    expect(auth.loginCalls, 1);
    releaseLogin.complete();
    await Future.wait([firstRefresh, secondRefresh]);

    expect(state.status, AppStatus.ready);
    expect(auth.loginCalls, 1);
    expect(prefs.getString(sessionRecordKey), _freshRecord);
    expect(sessionAccountForRecord(prefs, _freshRecord), 'student');
  });

  test('transient reauth failure keeps the session and remains retryable', () async {
    final prefs = await seedBoundSession();
    final creds = _MemoryCreds(
      const ClassicCredentials(username: 'student', password: 'pw'),
    );
    var attempts = 0;
    final auth = _ScriptedAuth(
      onLogin: (username, password) async {
        attempts++;
        if (attempts == 1) {
          throw AuthException(
            'offline',
            kind: AuthFailure.network,
            hop: 'login',
          );
        }
        return _sessionFor(_freshRecord);
      },
    );
    final state = AppState(
      auth: auth,
      client: _expiredClient(),
      classicCredentials: creds,
    );
    addTearDown(state.dispose);

    await state.restore();
    expect(state.status, AppStatus.restoreError);
    expect(state.failure, AuthFailure.network);
    expect(prefs.getString(sessionRecordKey), _oldRecord);
    expect(sessionAccountForRecord(prefs, _oldRecord), 'student');
    expect(creds.credentials?.username, 'student');

    await state.restore();
    expect(state.status, AppStatus.ready);
    expect(auth.loginCalls, 2);
    expect(prefs.getString(sessionRecordKey), _freshRecord);
    expect(sessionAccountForRecord(prefs, _freshRecord), 'student');
  });

  test('credential store read failure preserves session and recovers later', () async {
    SharedPreferences.setMockInitialValues({
      sessionRecordKey: _oldRecord,
      classicLinkedPreferenceKey: true,
      classicLinkOwnerPreferenceKey: 'student',
      classicPendingCacheDeletionsKey: [classicCacheAccountScope('student')],
    });
    final prefs = await SharedPreferences.getInstance();
    await writeSessionAccountBinding(prefs, _oldRecord, 'student');
    final creds = _FlakyReadCreds(
      const ClassicCredentials(username: 'student', password: 'pw'),
    );
    final auth = _ScriptedAuth(
      onLogin: (username, password) async => _sessionFor(_freshRecord),
    );
    final (cache, sync) = await _cacheFor('read-failure');
    final state = AppState(
      auth: auth,
      client: _expiredClient(),
      classicCredentials: creds,
      classicCache: cache,
      classicSync: sync,
    );
    addTearDown(state.dispose);

    await state.restore();
    expect(state.status, AppStatus.restoreError);
    expect(state.failure, AuthFailure.unknown);
    expect(auth.loginCalls, 0);
    expect(creds.readCalls, greaterThanOrEqualTo(1));
    expect(creds.clears, 0);
    expect(creds.saves, 0);
    expect(creds.credentials?.username, 'student');
    expect(prefs.getString(sessionRecordKey), _oldRecord);
    expect(sessionAccountForRecord(prefs, _oldRecord), 'student');
    expect(prefs.getBool(classicLinkedPreferenceKey), isTrue);
    expect(classicLinkOwnerFor(prefs), 'student');
    expect(prefs.getStringList(classicPendingCacheDeletionsKey), [
      classicCacheAccountScope('student'),
    ]);

    creds.failReads = false;
    await state.restore();
    expect(state.status, AppStatus.ready);
    expect(auth.loginCalls, 1);
    expect(creds.readCalls, greaterThan(1));
    expect(prefs.getString(sessionRecordKey), _freshRecord);
    expect(sessionAccountForRecord(prefs, _freshRecord), 'student');
  });

  test('unbound credential store read failure is retryable, not expiry', () async {
    SharedPreferences.setMockInitialValues({
      sessionRecordKey: _oldRecord,
      classicPendingCacheDeletionsKey: [classicCacheAccountScope('student')],
    });
    final prefs = await SharedPreferences.getInstance();
    final creds = _FlakyReadCreds(
      const ClassicCredentials(username: 'student', password: 'pw'),
    );
    final auth = _ScriptedAuth(
      onLogin: (username, password) async => _sessionFor(_freshRecord),
    );
    final state = AppState(
      auth: auth,
      client: _expiredClient(),
      classicCredentials: creds,
    );
    addTearDown(state.dispose);

    await state.restore();
    expect(state.status, AppStatus.restoreError);
    expect(state.failure, AuthFailure.unknown);
    expect(auth.loginCalls, 0);
    expect(creds.clears, 0);
    expect(creds.credentials?.username, 'student');
    expect(prefs.getString(sessionRecordKey), _oldRecord);
    expect(prefs.getStringList(classicPendingCacheDeletionsKey), [
      classicCacheAccountScope('student'),
    ]);
  });

  test('confirmed absent saved credentials still expire the session', () async {
    final prefs = await seedBoundSession();
    final creds = _MemoryCreds(null);
    final state = AppState(
      auth: _ScriptedAuth(),
      client: _expiredClient(),
      classicCredentials: creds,
    );
    addTearDown(state.dispose);

    await state.restore();
    expect(state.status, AppStatus.loggedOut);
    expect(prefs.getString(sessionRecordKey), isNull);
    expect(sessionAccountForRecord(prefs, _oldRecord), isNull);
  });

  test('rejected saved credentials stop and clear the session', () async {
    final prefs = await seedBoundSession();
    final creds = _MemoryCreds(
      const ClassicCredentials(username: 'student', password: 'wrong'),
    );
    final auth = _ScriptedAuth(
      onLogin: (username, password) async => throw AuthException(
        'bad credentials',
        kind: AuthFailure.badCredentials,
        hop: 'login',
      ),
    );
    final (cache, sync) = await _cacheFor('rejected');
    final state = AppState(
      auth: auth,
      client: _expiredClient(),
      classicCredentials: creds,
      classicCache: cache,
      classicSync: sync,
    );
    addTearDown(state.dispose);

    await state.restore();

    expect(state.status, AppStatus.loggedOut);
    expect(state.hasSession, isFalse);
    expect(auth.loginCalls, 1);
    expect(prefs.getString(sessionRecordKey), isNull);
    expect(sessionAccountForRecord(prefs, _oldRecord), isNull);
    expect(creds.credentials, isNull);
    expect(creds.clears, 1);
  });

  test('mismatched credentials never trigger a login', () async {
    final auth = _ScriptedAuth(
      onLogin: (username, password) async {
        fail('automatic login must not run with mismatched credentials');
      },
    );

    final (cache, sync) = await _cacheFor('mismatched');
    final prefs = await seedBoundSession();
    final mismatched = _MemoryCreds(
      const ClassicCredentials(username: 'other', password: 'pw'),
    );
    final state = AppState(
      auth: auth,
      client: _expiredClient(),
      classicCredentials: mismatched,
      classicCache: cache,
      classicSync: sync,
    );
    addTearDown(state.dispose);
    await state.restore();
    expect(state.status, AppStatus.loggedOut);
    expect(auth.loginCalls, 0);
    expect(prefs.getString(sessionRecordKey), isNull);
  });

  test('unbound legacy session signs in with saved credentials', () async {
    // Sessions saved before account bindings existed have no binding; the
    // saved credentials are then the only account identity on the device.
    // A pending deletion for a DIFFERENT scope must not block this account.
    SharedPreferences.setMockInitialValues({
      sessionRecordKey: _oldRecord,
      classicPendingCacheDeletionsKey: [classicCacheAccountScope('other')],
    });
    final prefs = await SharedPreferences.getInstance();
    final creds = _MemoryCreds(
      const ClassicCredentials(username: 'student', password: 'pw'),
    );
    var loginUsername = '';
    var loginPassword = '';
    final auth = _ScriptedAuth(
      onLogin: (username, password) async {
        loginUsername = username;
        loginPassword = password;
        return _sessionFor(_freshRecord);
      },
    );
    final state = AppState(auth: auth, client: _expiredClient(), classicCredentials: creds);
    addTearDown(state.dispose);

    await state.restore();

    expect(state.status, AppStatus.ready);
    expect(auth.loginCalls, 1);
    expect(loginUsername, 'student');
    expect(loginPassword, 'pw');
    expect(prefs.getString(sessionRecordKey), _freshRecord);
    expect(sessionAccountForRecord(prefs, _freshRecord), 'student');
    expect(creds.credentials?.username, 'student');
  });

  test('unbound credentials claimed by a pending logout never log in', () async {
    // A logout records the cache-deletion obligation BEFORE clearing the
    // account binding, so a pending scope for the credentials' account marks
    // them as leftovers from an interrupted logout, not a legacy install.
    SharedPreferences.setMockInitialValues({
      sessionRecordKey: _oldRecord,
      classicPendingCacheDeletionsKey: [classicCacheAccountScope('student')],
    });
    final prefs = await SharedPreferences.getInstance();
    final creds = _MemoryCreds(
      const ClassicCredentials(username: 'student', password: 'pw'),
    );
    final auth = _ScriptedAuth(
      onLogin: (username, password) async {
        fail('automatic login must not run with claimed credentials');
      },
    );
    final (cache, sync) = await _cacheFor('claimed');
    final state = AppState(
      auth: auth,
      client: _expiredClient(),
      classicCredentials: creds,
      classicCache: cache,
      classicSync: sync,
    );
    addTearDown(state.dispose);

    await state.restore();

    expect(state.status, AppStatus.loggedOut);
    expect(auth.loginCalls, 0);
    expect(prefs.getString(sessionRecordKey), isNull);
    expect(creds.credentials, isNull);
  });

  test('logout during reauthentication cannot resurrect the session', () async {
    final prefs = await seedBoundSession();
    final creds = _MemoryCreds(
      const ClassicCredentials(username: 'student', password: 'pw'),
    );
    final enteredLogin = Completer<void>();
    final releaseLogin = Completer<void>();
    final auth = _ScriptedAuth(
      onLogin: (username, password) async {
        if (!enteredLogin.isCompleted) enteredLogin.complete();
        await releaseLogin.future;
        return _sessionFor(_freshRecord);
      },
    );
    final (cache, sync) = await _cacheFor('logout-race');
    final state = AppState(
      auth: auth,
      client: _expiredClient(),
      classicCredentials: creds,
      classicCache: cache,
      classicSync: sync,
    );
    addTearDown(state.dispose);

    final restore = state.restore();
    await enteredLogin.future;
    final logout = state.logout();
    await logout;
    releaseLogin.complete();
    await restore;

    expect(state.status, AppStatus.loggedOut);
    expect(state.hasSession, isFalse);
    expect(prefs.getString(sessionRecordKey), isNull);
    expect(sessionAccountForRecord(prefs, _freshRecord), isNull);
    expect(creds.credentials, isNull);
  });

  test('validated sign-in auto-authorizes matching SIGAA credentials', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final creds = _MemoryCreds(null);
    final auth = _ScriptedAuth(
      onLogin: (username, password) async => _sessionFor(_freshRecord),
    );
    final classicData = _VerifyingClassicData();
    final state = AppState(
      auth: auth,
      client: _expiredClient(),
      classicCredentials: creds,
      classicDataOverride: classicData,
    );
    addTearDown(state.dispose);

    await state.login('student', 'pw');
    expect((await classicData.attempted.future).username, 'student');
    expect(prefs.containsKey(classicLinkedPreferenceKey), isFalse);
    expect(state.classicLinked, isFalse);
    classicData.verified.complete(true);
    expect(state.status, AppStatus.ready);
    await _waitFor(
      () =>
          classicLinkOwnerFor(prefs) == 'student' &&
          prefs.getBool(classicLinkedPreferenceKey) == true &&
          state.classicLinked,
    );
    expect(sessionAccountForRecord(prefs, prefs.getString(sessionRecordKey)), 'student');
    expect(creds.credentials?.username, 'student');
  });

  test('restore auto-authorizes matching SIGAA credentials', () async {
    final prefs = await seedBoundSession();
    final creds = _MemoryCreds(
      const ClassicCredentials(username: 'student', password: 'pw'),
    );
    final classicData = _VerifyingClassicData();
    final state = AppState(
      auth: _ScriptedAuth(),
      client: MockClient((request) async {
        switch (request.url.path) {
          case '/user':
            return http.Response(
              jsonEncode(_profile),
              200,
              headers: {'content-type': 'application/json'},
            );
          case '/v1/matriculas':
            return http.Response('[]', 200);
          default:
            return http.Response('Not found', 404);
        }
      }),
      classicCredentials: creds,
      classicDataOverride: classicData,
    );
    addTearDown(state.dispose);

    await state.restore();
    expect((await classicData.attempted.future).username, 'student');
    expect(prefs.containsKey(classicLinkedPreferenceKey), isFalse);
    expect(state.classicLinked, isFalse);
    classicData.verified.complete(true);
    expect(state.status, AppStatus.ready);
    await _waitFor(
      () =>
          classicLinkOwnerFor(prefs) == 'student' &&
          prefs.getBool(classicLinkedPreferenceKey) == true &&
          state.classicLinked,
    );
    expect(sessionAccountForRecord(prefs, _oldRecord), 'student');
  });

  test('unverified browser account cannot create a SIGAA link', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final classicData = _VerifyingClassicData();
    final state = AppState(
      auth: _ScriptedAuth(onLogin: (username, password) async => _sessionFor(_freshRecord)),
      client: _expiredClient(),
      classicCredentials: _MemoryCreds(null),
      classicDataOverride: classicData,
    );
    addTearDown(state.dispose);

    await state.login('student', 'pw');
    await classicData.attempted.future;
    classicData.verified.complete(false);
    // Refresh queues an authorization recheck behind the rejected attempt.
    await state.refresh();
    expect(state.status, AppStatus.ready);
    expect(state.classicLinked, isFalse);
    expect(classicLinkOwnerFor(prefs), isNull);
    expect(prefs.containsKey(classicLinkedPreferenceKey), isFalse);
  });

  test('stale SIGAA owner is cleared when saved credentials mismatch', () async {
    SharedPreferences.setMockInitialValues({
      sessionRecordKey: _oldRecord,
      classicLinkedPreferenceKey: true,
      classicLinkOwnerPreferenceKey: 'other',
      'classic_photo': 'https://example.invalid/other.png',
    });
    final prefs = await SharedPreferences.getInstance();
    await writeSessionAccountBinding(prefs, _oldRecord, 'student');
    final creds = _MemoryCreds(
      const ClassicCredentials(username: 'other', password: 'pw'),
    );
    final state = AppState(
      auth: _ScriptedAuth(),
      client: MockClient((request) async {
        switch (request.url.path) {
          case '/user':
            return http.Response(
              jsonEncode(_profile),
              200,
              headers: {'content-type': 'application/json'},
            );
          case '/v1/matriculas':
            return http.Response('[]', 200);
          default:
            return http.Response('Not found', 404);
        }
      }),
      classicCredentials: creds,
    )..classicLinked = true;
    addTearDown(state.dispose);

    await state.restore();
    expect(state.status, AppStatus.ready);
    await _waitFor(
      () =>
          classicLinkOwnerFor(prefs) == null &&
          prefs.getBool(classicLinkedPreferenceKey) != true &&
          state.classicLinked == false,
    );
  });
}

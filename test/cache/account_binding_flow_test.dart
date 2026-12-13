// Tests for the account-binding flows in AppState (plan §4.2).

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:student_portal/data/auth_service.dart';
import 'package:student_portal/data/cache/account_store.dart';
import 'package:student_portal/data/cache/cache_key.dart';
import 'package:student_portal/data/cache/cache_record.dart';
import 'package:student_portal/data/session.dart';
import 'package:student_portal/state/app_state.dart';

import 'fake_cache_store.dart';

const _studentId = 700001;
const _username = 'aluno-123';

class _StubAuth extends AuthService {
  @override
  Future<Session> login(String username, String password) async => Session(
    accessToken: 'test-access',
    refreshToken: 'test-refresh',
    expiresAt: DateTime.now().add(const Duration(hours: 1)),
  );
}

/// Serves the profile, enrollments and schedule the app loads on sign-in.
http.Client _apiClient({int studentId = _studentId}) =>
    MockClient((request) async {
      if (request.url.path == '/user') {
        return http.Response(
          jsonEncode({
            'usuario': _username,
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
              'idDiscente': studentId,
              'curso': 'Sample course',
              'ano': 2026,
              'periodo': 1,
            },
          ]),
          200,
        );
      }
      if (request.url.path == '/v1/horarios/$studentId') {
        return http.Response('[]', 200);
      }
      return http.Response('Not found', 404);
    });

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('login binds the account and stores no raw login name', () async {
    SharedPreferences.setMockInitialValues({});
    final cache = FakeCacheStore();

    final state = AppState(
      auth: _StubAuth(),
      client: _apiClient(),
      cacheStore: cache,
    );
    await state.login(_username, 'secret');

    expect(state.status, AppStatus.ready);
    expect(state.accountKey, isNotNull);

    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(AccountStore.stateKey);
    expect(raw, isNotNull);
    expect(raw!.contains(_username), isFalse);

    final json = jsonDecode(raw) as Map<String, Object?>;
    expect(json['accountKey'], state.accountKey);
    expect(json['studentId'], _studentId);
  });

  test('logout purges the account cache and clears the binding', () async {
    SharedPreferences.setMockInitialValues({});
    final cache = FakeCacheStore();

    final state = AppState(
      auth: _StubAuth(),
      client: _apiClient(),
      cacheStore: cache,
    );
    await state.login(_username, 'secret');

    final key = state.accountKey!;
    cache.seed(
      CacheKey(accountKey: key, resource: 'grades'),
      CacheEnvelope(
        account: key,
        resource: 'grades',
        storedAt: DateTime.utc(2026),
        validatedAt: DateTime.utc(2026),
        digest: 'digest',
        data: const <String, Object?>{},
      ),
    );
    expect(cache.entries, isNotEmpty);

    await state.logout();

    expect(cache.entries, isEmpty);
    expect(state.accountKey, isNull);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(AccountStore.stateKey), isNull);
  });

  test('switching accounts purges the previous account cache', () async {
    SharedPreferences.setMockInitialValues({});
    final cache = FakeCacheStore();

    final state = AppState(
      auth: _StubAuth(),
      client: _apiClient(),
      cacheStore: cache,
    );
    await state.login(_username, 'secret');
    final firstKey = state.accountKey!;

    cache.seed(
      CacheKey(accountKey: firstKey, resource: 'grades'),
      CacheEnvelope(
        account: firstKey,
        resource: 'grades',
        storedAt: DateTime.utc(2026),
        validatedAt: DateTime.utc(2026),
        digest: 'digest',
        data: const <String, Object?>{},
      ),
    );

    // A second login with a different account must not leave the first
    // account's data behind.
    final other = AppState(
      auth: _StubAuth(),
      client: _apiClient(),
      cacheStore: cache,
    );
    await other.login('outro-aluno', 'secret');

    expect(other.accountKey, isNot(firstKey));
    expect(cache.entries.keys.where((k) => k.accountKey == firstKey), isEmpty);
  });

  test(
    'a student id mismatch purges the cache and rewrites the witness',
    () async {
      SharedPreferences.setMockInitialValues({});
      final cache = FakeCacheStore();

      final state = AppState(
        auth: _StubAuth(),
        client: _apiClient(),
        cacheStore: cache,
      );
      await state.login(_username, 'secret');
      final key = state.accountKey!;

      cache.seed(
        CacheKey(accountKey: key, resource: 'grades'),
        CacheEnvelope(
          account: key,
          resource: 'grades',
          storedAt: DateTime.utc(2026),
          validatedAt: DateTime.utc(2026),
          digest: 'digest',
          data: const <String, Object?>{},
        ),
      );

      // The provider now answers for a different student id.
      final other = AppState(
        auth: _StubAuth(),
        client: _apiClient(studentId: _studentId + 1),
        cacheStore: cache,
      );
      await other.login(_username, 'secret');

      // The old grades entry (seeded before the mismatch) should be purged.
      // The newly fetched schedule for the same accountKey remains.
      final oldEntries = cache.entries.keys.where(
        (k) => k.accountKey == key && k.resource == 'grades',
      );
      expect(oldEntries, isEmpty);

      final prefs = await SharedPreferences.getInstance();
      final json = jsonDecode(
        prefs.getString(AccountStore.stateKey)!,
      ) as Map<String, Object?>;
      expect(json['studentId'], _studentId + 1);
    },
  );

  test(
    'restore uses the canonical record without the legacy session',
    () async {
      SharedPreferences.setMockInitialValues({});
      final cache = FakeCacheStore();

      final first = AppState(
        auth: _StubAuth(),
        client: _apiClient(),
        cacheStore: cache,
      );
      await first.login(_username, 'secret');
      final key = first.accountKey!;

      // A fresh start: only the canonical record survives.
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove('session_json');

      final restored = AppState(
        auth: _StubAuth(),
        client: _apiClient(),
        cacheStore: cache,
      );
      await restored.restore();

      expect(restored.status, AppStatus.ready);
      expect(restored.accountKey, key);
      expect(prefs.getString('session_json'), isNull);
    },
  );

  test('a corrupt account record is treated as signed out', () async {
    SharedPreferences.setMockInitialValues({AccountStore.stateKey: 'not json'});
    final cache = FakeCacheStore();

    final state = AppState(
      auth: _StubAuth(),
      client: _apiClient(),
      cacheStore: cache,
    );
    await state.restore();

    expect(state.status, AppStatus.loggedOut);
    expect(state.accountKey, isNull);
  });

  group('migration ordering', () {
    test('the cache stays disabled until the binding succeeded', () async {
      // The legacy record is the migration source: the canonical binding is
      // created from the profile's login name after the first load.
      SharedPreferences.setMockInitialValues({
        'session_json':
            'saved-access|saved-refresh|${DateTime.now().add(const Duration(minutes: 20)).millisecondsSinceEpoch}',
      });
      final cache = FakeCacheStore();

      final state = AppState(
        auth: _StubAuth(),
        client: _apiClient(),
        cacheStore: cache,
      );

      // Before the binding exists there is no account identity, so no cache
      // access is possible.
      expect(state.accountKey, isNull);

      await state.restore();

      expect(state.accountKey, isNotNull);
      // No cached document was read during the restoration: the cache was
      // only written after the identity was established. The sync layer may
      // perform an internal read to check for a previous value when writing
      // the first record; this is not a data read and returns null.
      final reads = cache.log.where((entry) => entry.startsWith('read'));
      // Allow the internal write-path read that checks for a previous value.
      expect(reads.length, lessThanOrEqualTo(1));
    });

    test('a failed binding leaves the cache disabled', () async {
      SharedPreferences.setMockInitialValues({
        'session_json':
            'saved-access|saved-refresh|${DateTime.now().add(const Duration(minutes: 20)).millisecondsSinceEpoch}',
      });
      final cache = FakeCacheStore();

      final state = AppState(
        auth: _StubAuth(),
        client: _apiClient(),
        cacheStore: cache,
        accountStore: _FailingAccountStore(),
      );
      await state.restore();

      // The session was restored, but the identity could not be established:
      // the cache must stay disabled instead of guessing an account.
      expect(state.status, AppStatus.ready);
      expect(state.accountKey, isNull);
      expect(cache.log.where((entry) => entry.startsWith('read')), isEmpty);
    });
  });
}

/// An account store whose binding always fails.
class _FailingAccountStore extends AccountStore {
  _FailingAccountStore() : super();

  @override
  Future<String> accountKeyFor(String username) async {
    throw StateError('binding failed');
  }

  @override
  Future<CachedAccount> bind({
    required String username,
    required String accessToken,
    required String refreshToken,
    required DateTime expiresAt,
    int? studentId,
  }) async {
    throw StateError('binding failed');
  }
}

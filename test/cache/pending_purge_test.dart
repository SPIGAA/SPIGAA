// Tests for the pending-purge obligation of the cache ownership lifecycle
// (plan §4.2, CodeRabbit architecture finding 1).
//
// A cache directory that could not be deleted keeps its records. The
// obligation to delete it must survive the transition that failed: it is
// remembered, retried, and the account it belongs to stays unreachable until
// the deletion succeeds, so no later session can be served those records.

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
import 'package:student_portal/data/sync/classic_operation_queue.dart';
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

/// A store whose purge always fails, so the pending obligation can be
/// observed across several transitions.
class _UnpurgeableStore extends FakeCacheStore {
  @override
  Future<void> purgeAccount(String accountKey) async {
    log.add('purge $accountKey');
    throw StateError('injected purge failure');
  }
}

class _ControllablePurgeAccountStore extends AccountStore {
  bool failMarkerWrite = false;

  @override
  Future<void> markPurgePending(String accountKey) {
    if (failMarkerWrite) throw StateError('injected marker write failure');
    return super.markPurgePending(accountKey);
  }
}

class _UnreadablePurgeAccountStore extends AccountStore {
  @override
  Future<List<String>> pendingPurges() =>
      Future<List<String>>.error(StateError('injected marker read failure'));
}

/// An account store whose durable purge marker can fail to clear.
class _ControllableClearAccountStore extends AccountStore {
  bool failMarkerClear = false;

  @override
  Future<void> clearPurgePending(String accountKey) {
    if (failMarkerClear) throw StateError('injected marker clear failure');
    return super.clearPurgePending(accountKey);
  }
}

/// Serves the profile, enrollments and schedule the app loads on sign-in.
http.Client _apiClient({int studentId = _studentId, String username = _username}) =>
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

/// Seeds a record that belongs to [accountKey].
void _seedRecord(FakeCacheStore cache, String accountKey, {String? resource}) {
  cache.seed(
    CacheKey(accountKey: accountKey, resource: resource ?? 'grades'),
    CacheEnvelope(
      account: accountKey,
      resource: resource ?? 'grades',
      storedAt: DateTime.utc(2026),
      validatedAt: DateTime.utc(2026),
      digest: 'digest',
      data: const <String, Object?>{},
    ),
  );
}

/// The student id stored in the canonical account record, or null.
Future<int?> _storedStudentId() async {
  final prefs = await SharedPreferences.getInstance();
  final raw = prefs.getString(AccountStore.stateKey);
  if (raw == null) return null;
  final json = jsonDecode(raw) as Map<String, Object?>;
  return json['studentId'] as int?;
}

/// The account keys whose deletion is still pending.
Future<List<String>> _pendingPurges() async {
  final prefs = await SharedPreferences.getInstance();
  return prefs.getStringList(AccountStore.pendingPurgesKey) ?? const [];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'a failed logout purge keeps the obligation and the next login deletes '
    'the records',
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
      _seedRecord(cache, key);

      // The deletion of the directory fails.
      cache.failNextPurge = true;
      await state.logout();

      // The session is gone even though the deletion failed.
      expect(state.accountKey, isNull);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(AccountStore.stateKey), isNull);

      // The obligation is not forgotten and the records are still there.
      expect(await _pendingPurges(), contains(key));
      expect(cache.entries.keys.where((k) => k.accountKey == key), isNotEmpty);

      // The next login with the same name deletes them before the cache is
      // used again.
      final next = AppState(
        auth: _StubAuth(),
        client: _apiClient(),
        cacheStore: cache,
      );
      await next.login(_username, 'secret');

      expect(next.accountKey, key);
      expect(await _pendingPurges(), isEmpty);
      // The record of the old session is gone; the new session may of course
      // write its own data under the same key.
      expect(
        cache.entries.keys.where(
          (k) => k.accountKey == key && k.resource == 'grades',
        ),
        isEmpty,
      );
    },
  );

  test('a pending purge keeps the account cache unreachable', () async {
    SharedPreferences.setMockInitialValues({});
    final cache = _UnpurgeableStore();

    final state = AppState(
      auth: _StubAuth(),
      client: _apiClient(),
      cacheStore: cache,
    );
    await state.login(_username, 'secret');
    final key = state.accountKey!;
    _seedRecord(cache, key);

    await state.logout();
    expect(await _pendingPurges(), contains(key));

    // The same name signs in again while the deletion still fails.
    final next = AppState(
      auth: _StubAuth(),
      client: _apiClient(),
      cacheStore: cache,
    );
    await next.login(_username, 'secret');

    // The app is usable, but the cache of that account is closed: the
    // records that survived the failed deletion are never served.
    expect(next.status, AppStatus.ready);
    expect(next.userProfile, isNotNull);
    expect(next.accountKey, isNull);
    expect(next.syncCoordinator.accountKey, isNull);
  });

  test(
    'a failed mismatch purge does not rewrite the witness',
    () async {
      SharedPreferences.setMockInitialValues({});
      final cache = _UnpurgeableStore();

      final state = AppState(
        auth: _StubAuth(),
        client: _apiClient(),
        cacheStore: cache,
      );
      await state.login(_username, 'secret');
      final key = state.accountKey!;
      _seedRecord(cache, key);
      expect(await _storedStudentId(), _studentId);

      // The provider now answers for a different student id.
      final other = AppState(
        auth: _StubAuth(),
        client: _apiClient(studentId: _studentId + 1),
        cacheStore: cache,
      );
      await other.login(_username, 'secret');

      // The witness still describes the old student, so the next verification
      // retries the deletion instead of accepting the old records.
      expect(await _storedStudentId(), _studentId);
      expect(await _pendingPurges(), contains(key));
      expect(other.accountKey, isNull);
      expect(cache.entries.keys.where((k) => k.accountKey == key), isNotEmpty);
    },
  );

  test(
    'a failed switch purge never hands the previous records to the new owner',
    () async {
      SharedPreferences.setMockInitialValues({});
      final cache = FakeCacheStore();

      final first = AppState(
        auth: _StubAuth(),
        client: _apiClient(),
        cacheStore: cache,
      );
      await first.login(_username, 'secret');
      final firstKey = first.accountKey!;
      _seedRecord(cache, firstKey);

      // The deletion of the previous directory fails during the switch.
      cache.failNextPurge = true;
      final second = AppState(
        auth: _StubAuth(),
        client: _apiClient(username: 'outro-aluno'),
        cacheStore: cache,
      );
      await second.login('outro-aluno', 'secret');

      // The new owner has its own key and its own cache.
      final secondKey = second.accountKey!;
      expect(secondKey, isNot(firstKey));
      expect(second.accountKey, secondKey);

      // The previous records survived, but they are not reachable: the
      // repository only ever reads the key of the bound account.
      expect(cache.entries.keys.where((k) => k.accountKey == firstKey),
          isNotEmpty);
      expect(await _pendingPurges(), contains(firstKey));

      // Signing in as the previous account again deletes them first.
      final third = AppState(
        auth: _StubAuth(),
        client: _apiClient(),
        cacheStore: cache,
      );
      await third.login(_username, 'secret');
      expect(
        cache.entries.keys.where(
          (k) => k.accountKey == firstKey && k.resource == 'grades',
        ),
        isEmpty,
      );
      expect(await _pendingPurges(), isEmpty);
    },
  );

  test('marker write failure aborts logout and account rebinding', () async {
    SharedPreferences.setMockInitialValues({});
    final cache = _UnpurgeableStore();
    final accountStore = _ControllablePurgeAccountStore();
    final state = AppState(
      auth: _StubAuth(),
      client: _apiClient(),
      accountStore: accountStore,
      cacheStore: cache,
    );
    await state.login(_username, 'secret');
    final originalKey = state.accountKey!;
    _seedRecord(cache, originalKey);

    accountStore.failMarkerWrite = true;
    await expectLater(state.logout(), throwsStateError);
    expect(await _storedStudentId(), _studentId);

    // After process restart, the durable account record still names A. The
    // next attempted switch to B retries A's purge; A's records are never
    // exposed through B's repository even while deletion remains unavailable.
    final restarted = AppState(
      auth: _StubAuth(),
      client: _apiClient(username: 'aluno-b'),
      accountStore: AccountStore(),
      cacheStore: cache,
    );
    await restarted.login('aluno-b', 'secret');

    expect(restarted.status, AppStatus.ready);
    expect(restarted.accountKey, isNot(originalKey));
    expect(cache.entries.keys.where((key) => key.accountKey == originalKey),
        isNotEmpty);
    expect(await _pendingPurges(), contains(originalKey));
  });

  test('a failed logout leaves the still-bound session usable', () async {
    SharedPreferences.setMockInitialValues({});
    final cache = _UnpurgeableStore();
    final accountStore = _ControllablePurgeAccountStore();
    final state = AppState(
      auth: _StubAuth(),
      client: _apiClient(),
      accountStore: accountStore,
      cacheStore: cache,
    );
    await state.login(_username, 'secret');
    final originalKey = state.accountKey!;
    _seedRecord(cache, originalKey);

    accountStore.failMarkerWrite = true;
    await expectLater(state.logout(), throwsStateError);

    // The account stays durably bound and the session is still ready, so its
    // queue must be reopened: otherwise the still-authenticated session could
    // never issue another SIGAA operation.
    expect(state.status, AppStatus.ready);
    expect(await _storedStudentId(), _studentId);
    expect(state.classicQueue.state, ClassicOperationQueueState.idle);
    final result = await state.classicQueue.run<String>(
      label: 'post-failed-logout',
      priority: ClassicOperationPriority.user,
      body: (token) async => 'ok',
    );
    expect(result, 'ok');
  });

  test(
    'a purge marker that cannot be cleared keeps the same-key cache '
    'unreachable',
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
      _seedRecord(cache, key);

      // The first logout cannot delete the directory, so the durable
      // obligation is written.
      cache.failNextPurge = true;
      await first.logout();
      expect(await _pendingPurges(), contains(key));

      // The next same-key login deletes the directory but cannot retire the
      // durable marker. The account must stay quarantined for this process:
      // otherwise it could write successor data that the stale marker would
      // delete at the next restart.
      final accountStore = _ControllableClearAccountStore()
        ..failMarkerClear = true;
      final second = AppState(
        auth: _StubAuth(),
        client: _apiClient(),
        accountStore: accountStore,
        cacheStore: cache,
      );
      await second.login(_username, 'secret');

      expect(second.status, AppStatus.ready);
      expect(second.userProfile, isNotNull);
      expect(cache.entries.keys.where((k) => k.accountKey == key), isEmpty);
      expect(second.accountKey, isNull);
      expect(second.syncCoordinator.accountKey, isNull);
      expect(await _pendingPurges(), contains(key));
    },
  );

  test('marker read failure quarantines startup cache access', () async {
    SharedPreferences.setMockInitialValues({});
    final base = AccountStore();
    final accountKey = await base.accountKeyFor(_username);
    await base.bind(
      username: _username,
      accessToken: 'access',
      refreshToken: 'refresh',
      expiresAt: DateTime.now().add(const Duration(hours: 1)),
      studentId: _studentId,
    );
    final cache = FakeCacheStore();
    _seedRecord(cache, accountKey, resource: 'profile');

    final state = AppState(
      accountStore: _UnreadablePurgeAccountStore(),
      cacheStore: cache,
      client: MockClient((_) async => throw StateError('offline')),
    );
    await state.restore();

    expect(state.accountKey, isNull);
    expect(cache.log.where((entry) => entry.startsWith('read ')), isEmpty);
    expect(state.userProfile, isNull);
  });
}

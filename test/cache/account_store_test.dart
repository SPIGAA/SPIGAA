// Tests for the canonical account identity and its persisted record (plan §4).

import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

import 'package:student_portal/data/cache/account_store.dart';

import 'inspectable_preferences_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('account key derivation', () {
    test('is stable for the same login name', () async {
      SharedPreferences.setMockInitialValues({});
      final store = AccountStore(random: Random(7));

      final first = await store.accountKeyFor('aluno-123');
      final second = await store.accountKeyFor('aluno-123');

      expect(first, second);
      expect(first, hasLength(20));
      expect(first, matches(RegExp(r'^[a-z2-7]+$')));
    });

    test('normalises case and surrounding whitespace', () async {
      SharedPreferences.setMockInitialValues({});
      final store = AccountStore(random: Random(7));

      final canonical = await store.accountKeyFor('aluno-123');
      final shouted = await store.accountKeyFor('  ALUNO-123 ');
      final lowered = await store.accountKeyFor('aluno-123');

      expect(shouted, canonical);
      expect(lowered, canonical);
    });

    test('differs for different login names', () async {
      SharedPreferences.setMockInitialValues({});
      final store = AccountStore(random: Random(7));

      expect(
        await store.accountKeyFor('aluno-123'),
        isNot(await store.accountKeyFor('aluno-124')),
      );
    });

    test('differs between installs (different salt)', () async {
      SharedPreferences.setMockInitialValues({});
      final first = AccountStore(random: Random(1));
      final firstKey = await first.accountKeyFor('aluno-123');

      // A reinstall starts from empty preferences, so a new salt is generated.
      SharedPreferences.setMockInitialValues({});
      final second = AccountStore(random: Random(2));

      expect(await second.accountKeyFor('aluno-123'), isNot(firstKey));
    });

    test('rejects an empty login name', () async {
      SharedPreferences.setMockInitialValues({});
      final store = AccountStore();

      await expectLater(store.accountKeyFor('   '), throwsArgumentError);
    });
  });

  group('install salt', () {
    test(
      'survives a logout (the record is cleared, the salt is not)',
      () async {
        SharedPreferences.setMockInitialValues({});
        final store = AccountStore(random: Random(3));

        final before = await store.accountKeyFor('aluno-123');
        await store.clear();

        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getString(AccountStore.installSaltKey), isNotNull);
        expect(await store.accountKeyFor('aluno-123'), before);
      },
    );

    test(
      'is shared by two store instances over the same preferences',
      () async {
        SharedPreferences.setMockInitialValues({});
        final first = AccountStore(random: Random(11));
        final second = AccountStore(random: Random(99));

        final fromFirst = await first.accountKeyFor('aluno-123');
        final fromSecond = await second.accountKeyFor('aluno-123');

        expect(fromSecond, fromFirst);
      },
    );

    test('survives an app restart', () async {
      SharedPreferences.setMockInitialValues({});
      final first = AccountStore(random: Random(13));
      final before = await first.accountKeyFor('aluno-123');

      // A restart re-creates every object; the preferences survive.
      final afterRestart = AccountStore(random: Random(29));
      expect(await afterRestart.accountKeyFor('aluno-123'), before);
    });

    test('survives an account switch', () async {
      SharedPreferences.setMockInitialValues({});
      final store = AccountStore(random: Random(17));
      final first = await store.accountKeyFor('aluno-123');

      await store.bind(
        username: 'aluno-123',
        accessToken: 'access',
        refreshToken: 'refresh',
        expiresAt: DateTime.utc(2026),
      );
      await store.bind(
        username: 'outro-aluno',
        accessToken: 'access',
        refreshToken: 'refresh',
        expiresAt: DateTime.utc(2026),
      );

      expect(await store.accountKeyFor('aluno-123'), first);
    });

    test('is generated only once for concurrent initializations', () async {
      SharedPreferences.setMockInitialValues({});
      final first = AccountStore(random: Random(23));
      final second = AccountStore(random: Random(31));

      final keys = await Future.wait([
        first.accountKeyFor('aluno-123'),
        second.accountKeyFor('aluno-123'),
        first.accountKeyFor('outro-aluno'),
      ]);

      expect(keys[0], keys[1]);
      expect(keys[2], isNot(keys[0]));

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(AccountStore.installSaltKey), isNotNull);
    });

    test('is replaced on a fresh install (the cache is empty)', () async {
      SharedPreferences.setMockInitialValues({});
      final store = AccountStore(random: Random(37));

      final key = await store.accountKeyFor('aluno-123');

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(AccountStore.installSaltKey), isNotNull);
      expect(key, hasLength(20));
    });

    test('is not replaced while cached data exists', () async {
      SharedPreferences.setMockInitialValues({});
      final store = AccountStore(
        random: Random(41),
        hasCachedData: () async => true,
      );

      await expectLater(
        store.accountKeyFor('aluno-123'),
        throwsA(isA<AccountStateException>()),
      );

      // Nothing was written: the install keeps its (missing) salt.
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(AccountStore.installSaltKey), isNull);
    });

    test('a malformed salt is not replaced while cached data exists', () async {
      SharedPreferences.setMockInitialValues({
        AccountStore.installSaltKey: 'not-a-valid-salt',
      });
      final store = AccountStore(
        random: Random(43),
        hasCachedData: () async => true,
      );

      await expectLater(
        store.accountKeyFor('aluno-123'),
        throwsA(isA<AccountStateException>()),
      );

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(AccountStore.installSaltKey), 'not-a-valid-salt');
    });

    test('a malformed salt is replaced when the cache is empty', () async {
      SharedPreferences.setMockInitialValues({
        AccountStore.installSaltKey: 'not-a-valid-salt',
      });
      final store = AccountStore(random: Random(47));

      final key = await store.accountKeyFor('aluno-123');

      final prefs = await SharedPreferences.getInstance();
      expect(
        prefs.getString(AccountStore.installSaltKey),
        isNot('not-a-valid-salt'),
      );
      expect(key, hasLength(20));
    });

    test('an unreadable cache counts as existing data', () async {
      SharedPreferences.setMockInitialValues({});
      final store = AccountStore(
        random: Random(53),
        hasCachedData: () async => throw StateError('cache unreadable'),
      );

      await expectLater(
        store.accountKeyFor('aluno-123'),
        throwsA(isA<AccountStateException>()),
      );
    });
  });

  group('record', () {
    test('bind writes one record with the expected fields', () async {
      SharedPreferences.setMockInitialValues({});
      final store = AccountStore(random: Random(5));

      final account = await store.bind(
        username: 'aluno-123',
        accessToken: 'access-token',
        refreshToken: 'refresh-token',
        expiresAt: DateTime.utc(2026, 10, 2, 12),
      );

      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(AccountStore.stateKey);
      expect(raw, isNotNull);

      final json = jsonDecode(raw!) as Map<String, Object?>;
      expect(json['v'], 1);
      expect(json['accountKey'], account.accountKey);
      expect(json['studentId'], isNull);
      expect(json['access'], 'access-token');
      expect(json['refresh'], 'refresh-token');
      expect(
        json['expiresAt'],
        DateTime.utc(2026, 10, 2, 12).millisecondsSinceEpoch,
      );
      expect(json['usernameHash'], startsWith('sha256:'));
    });

    test('never stores the raw login name', () async {
      SharedPreferences.setMockInitialValues({});
      final store = AccountStore(random: Random(5));

      await store.bind(
        username: 'aluno-123',
        accessToken: 'access-token',
        refreshToken: '',
        expiresAt: DateTime.utc(2026, 10, 2, 12),
      );

      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(AccountStore.stateKey)!;
      expect(raw.contains('aluno-123'), isFalse);
    });

    test(
      'a rejected canonical write rolls back the in-process record',
      () async {
        SharedPreferences.setMockInitialValues({});
        // Install the wrapper before SharedPreferences captures its store.
        final platform = InspectablePreferencesStore(
          SharedPreferencesStorePlatform.instance,
        );
        SharedPreferencesStorePlatform.instance = platform;
        final store = AccountStore(random: Random(5));

        final accountA = await store.bind(
          username: 'account-a',
          accessToken: 'token-a',
          refreshToken: 'refresh-a',
          expiresAt: DateTime.utc(2026, 10, 2, 12),
        );

        platform.failNextStringWrite = true;
        await expectLater(
          store.bind(
            username: 'account-b',
            accessToken: 'token-b',
            refreshToken: 'refresh-b',
            expiresAt: DateTime.utc(2026, 10, 2, 12),
          ),
          throwsA(isA<StateError>()),
        );

        // The real setString() == false branch must restore the preference
        // cache, so a read in this process still sees A.
        final prefs = await SharedPreferences.getInstance();
        final cached = jsonDecode(
          prefs.getString(AccountStore.stateKey)!,
        ) as Map<String, Object?>;
        expect(cached['accountKey'], accountA.accountKey);
        expect(cached['access'], 'token-a');
        expect((await store.read())!.accessToken, 'token-a');

        // The durable value was never replaced either.
        await prefs.reload();
        final durable = jsonDecode(
          prefs.getString(AccountStore.stateKey)!,
        ) as Map<String, Object?>;
        expect(durable['accountKey'], accountA.accountKey);
        expect(durable['access'], 'token-a');
      },
    );

    test(
      'a failed save cannot resurrect a record cleared while it was in flight',
      () async {
        SharedPreferences.setMockInitialValues({});
        final platform = InspectablePreferencesStore(
          SharedPreferencesStorePlatform.instance,
        );
        SharedPreferencesStorePlatform.instance = platform;
        final store = AccountStore(random: Random(6));

        final accountA = await store.bind(
          username: 'account-a',
          accessToken: 'token-a',
          refreshToken: 'refresh-a',
          expiresAt: DateTime.utc(2026, 10, 2, 12),
        );
        final replacement = accountA.copyWith(accessToken: 'token-b');

        // Hold the replacement write at the platform boundary so a clear can
        // run while save() still holds the previous canonical value.
        final gate = Completer<void>();
        final started = Completer<void>();
        platform
          ..blockNextStringWrite = gate
          ..stringWriteStarted = started
          ..failBlockedStringWrite = true;
        final save = store.save(replacement);
        await started.future;

        // A logout clears the record while the save is in flight.
        final clear = store.clear();
        await pumpEventQueue();
        gate.complete();

        await expectLater(save, throwsA(isA<StateError>()));
        await clear;

        // The failed save's rollback must not restore the record that the
        // clear already deleted.
        expect(await store.read(), isNull);
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getString(AccountStore.stateKey), isNull);
      },
    );

    test('read round-trips every field', () async {
      SharedPreferences.setMockInitialValues({});
      final store = AccountStore(random: Random(5));
      final expiresAt = DateTime.utc(2026, 10, 2, 12);

      final written = await store.bind(
        username: 'aluno-123',
        accessToken: 'access-token',
        refreshToken: 'refresh-token',
        expiresAt: expiresAt,
        studentId: 4242,
      );
      final read = await store.read();

      expect(read, isNotNull);
      expect(read!.accountKey, written.accountKey);
      expect(read.usernameHash, written.usernameHash);
      expect(read.studentId, 4242);
      expect(read.accessToken, 'access-token');
      expect(read.refreshToken, 'refresh-token');
      expect(
        read.expiresAt.millisecondsSinceEpoch,
        expiresAt.millisecondsSinceEpoch,
      );
    });

    test('read returns null when nothing is stored', () async {
      SharedPreferences.setMockInitialValues({});
      final store = AccountStore();

      expect(await store.read(), isNull);
    });

    test('a corrupt record is removed and reported as absent', () async {
      SharedPreferences.setMockInitialValues({
        AccountStore.stateKey: 'not json at all',
      });
      final store = AccountStore();

      expect(await store.read(), isNull);

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(AccountStore.stateKey), isNull);
    });

    test('a record with an unsupported version is removed', () async {
      SharedPreferences.setMockInitialValues({
        AccountStore.stateKey: jsonEncode({
          'v': 2,
          'accountKey': 'abcdefghijklmnopqrst',
          'usernameHash': 'sha256:00',
          'studentId': null,
          'access': 'a',
          'refresh': 'r',
          'expiresAt': 0,
        }),
      });
      final store = AccountStore();

      expect(await store.read(), isNull);

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(AccountStore.stateKey), isNull);
    });

    test('clear removes the record but keeps the salt', () async {
      SharedPreferences.setMockInitialValues({});
      final store = AccountStore(random: Random(5));
      await store.bind(
        username: 'aluno-123',
        accessToken: 'access-token',
        refreshToken: 'refresh-token',
        expiresAt: DateTime.utc(2026, 10, 2, 12),
      );

      await store.clear();

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(AccountStore.stateKey), isNull);
      expect(prefs.getString(AccountStore.installSaltKey), isNotNull);
    });

    test(
      'save rejects an account key that could escape its directory',
      () async {
        SharedPreferences.setMockInitialValues({});
        final store = AccountStore();

        for (final invalid in [
          '',
          '..',
          '../escape',
          'a/b',
          'a\\b',
          '.hidden',
        ]) {
          expect(
            () => store.save(
              CachedAccount(
                accountKey: invalid,
                usernameHash: 'sha256:00',
                accessToken: 'a',
                refreshToken: 'r',
                expiresAt: DateTime.utc(2026),
              ),
            ),
            throwsArgumentError,
            reason: 'must reject "$invalid"',
          );
        }
      },
    );
  });

  group('CachedAccount.fromJson', () {
    CachedAccount decode(Object? json) => CachedAccount.fromJson(json);

    test('accepts a well-formed record', () {
      final account = decode({
        'v': 1,
        'accountKey': 'abcdefghijklmnopqrst',
        'usernameHash': 'sha256:00',
        'studentId': 7,
        'access': 'a',
        'refresh': 'r',
        'expiresAt': 1767225600000,
      });

      expect(account.accountKey, 'abcdefghijklmnopqrst');
      expect(account.studentId, 7);
      expect(account.expiresAt.isUtc, isTrue);
    });

    test('rejects every malformed shape', () {
      final malformed = <Object?>[
        null,
        'text',
        42,
        <Object?>[],
        <String, Object?>{},
        <String, Object?>{'v': 2},
        <String, Object?>{'v': 1, 'accountKey': '', 'usernameHash': 'h'},
        <String, Object?>{
          'v': 1,
          'accountKey': 'k',
          'usernameHash': '',
          'access': 'a',
          'refresh': 'r',
          'expiresAt': 0,
        },
        <String, Object?>{
          'v': 1,
          'accountKey': 'k',
          'usernameHash': 'h',
          'refresh': 'r',
          'expiresAt': 0,
        },
        <String, Object?>{
          'v': 1,
          'accountKey': 'k',
          'usernameHash': 'h',
          'access': 'a',
          'expiresAt': 0,
        },
        <String, Object?>{
          'v': 1,
          'accountKey': 'k',
          'usernameHash': 'h',
          'access': 'a',
          'refresh': 'r',
          'expiresAt': 'not a number',
        },
        <String, Object?>{
          'v': 1,
          'accountKey': 'k',
          'usernameHash': 'h',
          'access': 'a',
          'refresh': 'r',
          'expiresAt': 0,
          'studentId': 'seven',
        },
      ];

      for (final json in malformed) {
        expect(
          () => decode(json),
          throwsA(isA<AccountStateException>()),
          reason: 'must reject $json',
        );
      }
    });
  });
}

// AppState integration with the persistent classic cache: manual refresh,
// account-isolated logout deletion and visible cache status.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:spigaa/data/auth_service.dart';
import 'package:spigaa/data/cache/academic_cache.dart';
import 'package:spigaa/data/classic/classic.dart';
import 'package:spigaa/data/session.dart';
import 'package:spigaa/data/session_record_store.dart';
import 'package:spigaa/models.dart';
import 'package:spigaa/state/app_state.dart';
import 'package:spigaa/state/classic_credentials.dart';

import 'classic_fixtures.dart';

class _Creds extends ClassicCredentialsStore {
  _Creds(this.credentials);
  ClassicCredentials? credentials;
  int clears = 0;

  @override
  Future<ClassicCredentials?> read() async => credentials;

  @override
  Future<void> clear() async {
    clears++;
    credentials = null;
  }
}

/// Cache double whose deletion of one scope always fails, reproducing a
/// device-level deletion failure for that account only.
class _StubAuth extends AuthService {
  @override
  Future<Session> login(String username, String password) async => Session(
    accessToken: 'test-access',
    refreshToken: 'test-refresh',
    expiresAt: DateTime.now().add(const Duration(hours: 1)),
  );
}

/// Sync whose grade writes can be switched to fail, to prove a failed subject
/// write settles the cached grade pass as partial instead of fresh.
class _FlakyGradeSync extends ClassicAcademicSyncService {
  _FlakyGradeSync({required super.cache});

  var failWrites = false;

  @override
  Future<ClassicCacheWriteResult> recordGradeSuccess(
    String scope, {
    required String courseSectionId,
    required String description,
    required GradeComponent component,
    FutureOr<bool> Function()? isCurrent,
  }) {
    if (failWrites) {
      throw const FileSystemException('injected grade write failure');
    }
    return super.recordGradeSuccess(
      scope,
      courseSectionId: courseSectionId,
      description: description,
      component: component,
      isCurrent: isCurrent,
    );
  }
}

GradeComponent _gradeComponent(String description, {num? average}) =>
    GradeComponent(
      description: description,
      officialAverage: average ?? 8.5,
      finalResult: null,
      year: 2026,
      term: 2,
      units: const [
        GradeUnit(
          grade: 8.5,
          assessments: [
            Assessment(
              abbreviation: 'P1',
              name: 'Prova 1',
              grade: 8.5,
              weight: 1,
            ),
          ],
        ),
      ],
    );

MockClient _loginClient() => MockClient((request) async {
  switch (request.url.path) {
    case '/user':
      return http.Response(
        jsonEncode({
          'usuario': 'student',
          'nome': 'Test',
          'sobrenome': 'Student',
          'email': 'student@example.invalid',
        }),
        200,
      );
    case '/v1/matriculas':
      return http.Response(
        jsonEncode([
          {
            'matricula': 1001,
            'idDiscente': 700001,
            'curso': 'Sample course',
            'ano': 2026,
            'periodo': 2,
          },
        ]),
        200,
      );
    case '/v1/horarios/700001':
    case '/v1/notas/700001':
      return http.Response('[]', 200);
    default:
      return http.Response('Unexpected Meu IFSC request', 500);
  }
});

class _StuckDeletionCache extends ClassicAcademicCache {
  _StuckDeletionCache({required super.rootDirectory, this.stuckScope});

  final String? stuckScope;

  @override
  Future<void> deleteAccount(String scope) {
    if (scope == stuckScope) {
      throw const CacheDeletionException('stuck', ['snapshot.json']);
    }
    return super.deleteAccount(scope);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    SessionRecordStore.fileLockEnabled = false;
  });

  test('refreshClassicCache records classic data and updates visible status', () async {
    final temp = await Directory.systemTemp.createTemp('spigaa-state-cache-');
    addTearDown(() => temp.delete(recursive: true));
    final cache = ClassicAcademicCache(rootDirectory: temp);
    final sync = ClassicAcademicSyncService(cache: cache);
    SharedPreferences.setMockInitialValues({});

    final fake = FakeClassicSource()
      ..onGet(ClassicApi.portalPath, fixture('grades_portal.html'))
      ..onGet(ClassicApi.coursesPath, fixture('turmas.html'))
      ..onPost(
        '/sigaa/portais/discente/turmas.jsf',
        fixture('course_base.html').replaceFirst(
          '/sigaa/ensino/turma/consultar_turma.jsf',
          '/sigaa/ava/index.jsf',
        ),
      )
      ..onPost('/sigaa/ava/index.jsf', fixture('grades.html'));
    final state = AppState(
      classicSourceOverride: fake,
      classicCredentials: _Creds(
        const ClassicCredentials(username: 'alice', password: 'pw'),
      ),
      classicCache: cache,
      classicSync: sync,
    )..classicLinked = true;
    addTearDown(state.dispose);

    final result = await state.refreshClassicCache();
    expect(result, isNotNull);
    expect(result!.skipped, isFalse);
    final snapshot = await cache.read(classicCacheAccountScope('alice'));
    expect(snapshot.entry('courseSections')?.hasData, isTrue);
    expect(snapshot.entry('grades')?.hasData, isTrue);
    expect(state.classicCacheStatus.hasCachedData, isTrue);
    expect(state.classicCacheStatus.phase, isNot(ClassicSyncPhase.idle));
  });

  test('logout deletes only the signed-out account classic cache', () async {
    final temp = await Directory.systemTemp.createTemp('spigaa-state-logout-');
    addTearDown(() => temp.delete(recursive: true));
    final cache = ClassicAcademicCache(rootDirectory: temp);
    final sync = ClassicAcademicSyncService(cache: cache);
    final aliceScope = classicCacheAccountScope('alice');
    final bobScope = classicCacheAccountScope('bob');
    await sync.recordCourseSections(aliceScope, const [
      CourseSection(courseSectionId: 'A', name: 'Math'),
    ]);
    await sync.recordCourseSections(bobScope, const [
      CourseSection(courseSectionId: 'B', name: 'Physics'),
    ]);

    final credentials = _Creds(
      const ClassicCredentials(username: 'alice', password: 'pw'),
    );
    SharedPreferences.setMockInitialValues({
      'session_json': 'saved-access|saved-refresh|1900000000000',
      classicLinkedPreferenceKey: true,
    });
    final state = AppState(
      classicCredentials: credentials,
      classicCache: cache,
      classicSync: sync,
    );
    addTearDown(state.dispose);

    await state.logout();

    expect(credentials.clears, 1);
    expect((await cache.read(aliceScope)).entries, isEmpty);
    expect((await cache.read(bobScope)).entry('courseSections')?.hasData, isTrue);
    expect(state.classicCacheStatus.hasCachedData, isFalse);
  });

  test('logout records the deletion obligation durably before clearing credentials', () async {
    final temp = await Directory.systemTemp.createTemp('spigaa-state-obligation-');
    addTearDown(() => temp.delete(recursive: true));
    final aliceScope = classicCacheAccountScope('alice');
    // Alice's deletion always fails at the storage level.
    final cache = _StuckDeletionCache(rootDirectory: temp, stuckScope: aliceScope);
    final sync = ClassicAcademicSyncService(cache: cache);
    await sync.recordCourseSections(aliceScope, const [
      CourseSection(courseSectionId: 'A', name: 'Math'),
    ]);

    final credentials = _Creds(
      const ClassicCredentials(username: 'alice', password: 'pw'),
    );
    SharedPreferences.setMockInitialValues({
      'session_json': 'saved-access|saved-refresh|1900000000000',
      classicLinkedPreferenceKey: true,
    });
    final state = AppState(
      classicCredentials: credentials,
      classicCache: cache,
      classicSync: sync,
    );
    addTearDown(state.dispose);

    await state.logout();

    // Credentials were cleared (the logout proceeded)…
    expect(credentials.clears, 1);
    // …the durable obligation was recorded BEFORE that…
    final ledger = (await SharedPreferences.getInstance())
        .getStringList(classicPendingCacheDeletionsKey);
    expect(ledger, contains(aliceScope));
    // …and the failure is visible and retryable, not a clean logout.
    expect(state.credentialCleanupStatus, CredentialCleanupStatus.failed);
    expect(state.status, AppStatus.logoutCleanupFailed);
    // The account data remains until the deletion succeeds.
    expect((await cache.read(aliceScope)).entries, isNotEmpty);
  });

  test('a failed deletion for A never redirects B logout away from B', () async {
    final temp = await Directory.systemTemp.createTemp('spigaa-state-redirect-');
    addTearDown(() => temp.delete(recursive: true));
    final aliceScope = classicCacheAccountScope('alice');
    final bobScope = classicCacheAccountScope('bob');
    final cache = _StuckDeletionCache(rootDirectory: temp, stuckScope: aliceScope);
    final sync = ClassicAcademicSyncService(cache: cache);
    await sync.recordCourseSections(aliceScope, const [
      CourseSection(courseSectionId: 'A', name: 'Math'),
    ]);
    await sync.recordCourseSections(bobScope, const [
      CourseSection(courseSectionId: 'B', name: 'Physics'),
    ]);

    // First logout: alice's deletion fails and stays an outstanding
    // obligation.
    final aliceCreds = _Creds(
      const ClassicCredentials(username: 'alice', password: 'pw'),
    );
    SharedPreferences.setMockInitialValues({
      'session_json': 'saved-access|saved-refresh|1900000000000',
      classicLinkedPreferenceKey: true,
    });
    final aliceState = AppState(
      classicCredentials: aliceCreds,
      classicCache: cache,
      classicSync: sync,
    );
    addTearDown(aliceState.dispose);
    await aliceState.logout();
    expect(aliceState.status, AppStatus.logoutCleanupFailed);

    // Bob signs in on a fresh state (as after an app restart with the durable
    // ledger) and then signs out.
    final bobCreds = _Creds(
      const ClassicCredentials(username: 'bob', password: 'pw'),
    );
    final bobState = AppState(
      classicCredentials: bobCreds,
      classicCache: cache,
      classicSync: sync,
    );
    addTearDown(bobState.dispose);
    await bobState.logout();

    // Bob's own cache WAS deleted (the pre-fix bug skipped it in favor of the
    // stale scope)…
    expect((await cache.read(bobScope)).entries, isEmpty);
    // …alice's data is untouched and her obligation is still tracked.
    expect((await cache.read(aliceScope)).entries, isNotEmpty);
    final ledger = (await SharedPreferences.getInstance())
        .getStringList(classicPendingCacheDeletionsKey);
    expect(ledger, contains(aliceScope));
    expect(ledger, isNot(contains(bobScope)));
    expect(bobState.credentialCleanupStatus, CredentialCleanupStatus.idle);
    expect(bobState.status, AppStatus.loggedOut);
  });

  test('an outstanding obligation recorded by a previous process is drained', () async {
    final temp = await Directory.systemTemp.createTemp('spigaa-state-drain-');
    addTearDown(() => temp.delete(recursive: true));
    final aliceScope = classicCacheAccountScope('alice');
    final bobScope = classicCacheAccountScope('bob');
    final cache = ClassicAcademicCache(rootDirectory: temp);
    final sync = ClassicAcademicSyncService(cache: cache);
    await sync.recordCourseSections(aliceScope, const [
      CourseSection(courseSectionId: 'A', name: 'Math'),
    ]);
    await sync.recordCourseSections(bobScope, const [
      CourseSection(courseSectionId: 'B', name: 'Physics'),
    ]);
    // Simulate a previous process that died mid-logout: the durable ledger
    // still owes alice's deletion, and this process has no in-memory state.
    SharedPreferences.setMockInitialValues({
      classicPendingCacheDeletionsKey: <String>[aliceScope],
    });

    final bobCreds = _Creds(
      const ClassicCredentials(username: 'bob', password: 'pw'),
    );
    final state = AppState(
      classicCredentials: bobCreds,
      classicCache: cache,
      classicSync: sync,
    );
    addTearDown(state.dispose);
    await state.logout();

    // Bob's logout deleted the outstanding alice scope from the ledger and
    // its own cache; the ledger is empty afterwards.
    expect((await cache.read(aliceScope)).entries, isEmpty);
    expect((await cache.read(bobScope)).entries, isEmpty);
    expect(
      (await SharedPreferences.getInstance())
          .getStringList(classicPendingCacheDeletionsKey),
      isEmpty,
    );
  });

  test('a skipped refresh settles the running status so controls re-enable', () async {
    final temp = await Directory.systemTemp.createTemp('spigaa-state-skip-');
    addTearDown(() => temp.delete(recursive: true));
    final cache = ClassicAcademicCache(rootDirectory: temp);
    final sync = ClassicAcademicSyncService(cache: cache);
    final credentials = _Creds(
      const ClassicCredentials(username: 'alice', password: 'pw'),
    );
    SharedPreferences.setMockInitialValues({});
    final state = AppState(
      classicSourceOverride: FakeClassicSource(),
      classicCredentials: credentials,
      classicCache: cache,
      classicSync: sync,
    )..classicLinked = true;
    addTearDown(state.dispose);

    // Another classic operation holds the operation lock: the refresh is
    // skipped without running.
    final lock = await cache.tryAcquireOperationLock();
    try {
      final result = await state.refreshClassicCache();
      expect(result, isNotNull);
      expect(result!.skipped, isTrue);
      // The skipped refresh must not leave the UI in a permanently disabled
      // (running) state.
      expect(state.classicCacheStatus.refreshRunning, isFalse);
    } finally {
      await lock!.release();
    }
  });

  test(
    'a failed subject cache write marks the live grade pass partial',
    () async {
      final temp = await Directory.systemTemp.createTemp('spigaa-state-write-');
      addTearDown(() => temp.delete(recursive: true));
      final cache = ClassicAcademicCache(rootDirectory: temp);
      final sync = _FlakyGradeSync(cache: cache);
      final scope = classicCacheAccountScope('alice');
      // Seed known-good grade data so the pass has something to keep fresh.
      await sync.recordGradeSuccess(
        scope,
        courseSectionId: TwoSectionGradeSource.sectionA,
        description: 'Synthetic Course',
        component: _gradeComponent('Seeded', average: 7),
      );
      await sync.finishGradesRefresh(scope, succeededAll: true);
      final seeded = (await cache.read(scope)).entry('grades')!;
      final seededSuccessAt = seeded.lastSuccessAt;
      expect(seededSuccessAt, isNotNull);

      SharedPreferences.setMockInitialValues({});
      final source = TwoSectionGradeSource();
      final state = AppState(
        auth: _StubAuth(),
        client: _loginClient(),
        classicSourceOverride: source,
        classicCredentials: _Creds(
          const ClassicCredentials(username: 'alice', password: 'pw'),
        ),
        classicCache: cache,
        classicSync: sync,
      )..classicLinked = true;
      addTearDown(state.dispose);
      await state.login('student', 'password');
      sync.failWrites = true;

      await state.refreshGrades();

      // Live grades still publish even though the cache write failed.
      expect(state.grades, isNotEmpty);
      expect(state.gradesError, isNull);
      final entry = (await cache.read(scope)).entry('grades')!;
      expect(entry.lastOutcome, isNot(ClassicCacheOutcome.success));
      expect(entry.lastOutcome, ClassicCacheOutcome.partial);
      expect(entry.lastSuccessAt, seededSuccessAt);
    },
  );

  test(
    'a manual refresh publishes only subjects its run validated',
    () async {
      final temp = await Directory.systemTemp.createTemp('spigaa-state-val-');
      addTearDown(() => temp.delete(recursive: true));
      final cache = ClassicAcademicCache(rootDirectory: temp);
      final sync = ClassicAcademicSyncService(cache: cache);
      final scope = classicCacheAccountScope('alice');
      // Section B has an older cached complete grade.
      await sync.recordGradeSuccess(
        scope,
        courseSectionId: TwoSectionGradeSource.sectionB,
        description: 'Synthetic Course',
        component: _gradeComponent('Stale B', average: 6),
      );
      SharedPreferences.setMockInitialValues({});
      // This run succeeds for section A and fails for section B.
      final source = TwoSectionGradeSource(
        failingSubjects: {TwoSectionGradeSource.sectionB},
        maxFailuresBySubject: {TwoSectionGradeSource.sectionB: 10},
      );
      final state = AppState(
        classicSourceOverride: source,
        classicCredentials: _Creds(
          const ClassicCredentials(username: 'alice', password: 'pw'),
        ),
        classicCache: cache,
        classicSync: sync,
      )..classicLinked = true;
      addTearDown(state.dispose);

      final result = await state.refreshClassicCache();
      expect(result, isNotNull);
      expect(result!.skipped, isFalse);

      // Section A was re-fetched this run and is published; section B's
      // older cached row is retained in the cache but never presented as
      // freshly validated for a failed subject.
      final publishedIds = state.gradeSubjects
          .map((subject) => subject.courseSectionId)
          .toSet();
      expect(publishedIds, contains(TwoSectionGradeSource.sectionA));
      expect(publishedIds, isNot(contains(TwoSectionGradeSource.sectionB)));
      final entries = decodeGradeEntries(
        (await cache.read(scope)).entry('grades')?.data,
      );
      expect(entries.keys, containsAll([
        TwoSectionGradeSource.sectionA,
        TwoSectionGradeSource.sectionB,
      ]));
    },
  );
}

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
/// In-memory credential store whose reads can be switched to fail, so tests
/// can exercise real save/clear/read lifecycles without platform channels.
class _MemoryCreds extends ClassicCredentialsStore {
  _MemoryCreds(this.credentials);

  ClassicCredentials? credentials;
  bool failRead = false;
  bool failSave = false;

  @override
  Future<ClassicCredentials?> read() async {
    if (failRead) throw StateError('injected credential read failure');
    return credentials;
  }

  @override
  Future<void> save(String username, String password) async {
    if (failSave) throw StateError('injected credential save failure');
    credentials = ClassicCredentials(username: username, password: password);
  }

  @override
  Future<void> clear() async {
    credentials = null;
  }
}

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

/// The two-section grades fixture, plus a one-shot gate on the portal GET so a
/// test can hold one grades load mid-flight while a newer one completes.
class _GatedTwoSectionSource extends TwoSectionGradeSource {
  Completer<void>? _pendingGate;
  Completer<void>? _heldGate;
  Completer<void>? _enteredGate;

  void holdNextPortal() {
    _pendingGate = Completer<void>();
    _enteredGate = Completer<void>();
  }

  Future<void> waitUntilHeld() => _enteredGate!.future;

  void releaseHeld() => _heldGate!.complete();

  @override
  Future<String> get(String path) async {
    if (path == ClassicApi.portalPath) {
      final pending = _pendingGate;
      if (pending != null) {
        _pendingGate = null;
        _heldGate = pending;
        _enteredGate!.complete();
        await pending.future;
      }
    }
    return super.get(path);
  }
}

/// Credential store that ignores [save], keeping the injected owner stable
/// across a login (login saves the signed-in Meu IFSC account's credentials).
class _FixedOwnerCreds extends ClassicCredentialsStore {
  _FixedOwnerCreds(this.credentials);

  ClassicCredentials? credentials;

  @override
  Future<ClassicCredentials?> read() async => credentials;

  @override
  Future<void> save(String username, String password) async {}

  @override
  Future<void> clear() async {
    credentials = null;
  }
}

GradeComponent _gradeComponent(String description, {num? average}) => GradeComponent(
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

  String? stuckScope;

  @override
  Future<void> deleteAccount(
    String scope, {
    Future<void> Function(Future<void> Function() deleteLocked)? whileLocked,
  }) {
    if (scope == stuckScope) {
      throw const CacheDeletionException('stuck', ['snapshot.json']);
    }
    return super.deleteAccount(scope, whileLocked: whileLocked);
  }
}

class _PausingDeletionCache extends ClassicAcademicCache {
  _PausingDeletionCache({required super.rootDirectory});

  final deleteCalled = Completer<void>();
  final releaseDelete = Completer<void>();
  String? pauseScope;

  @override
  Future<void> deleteAccount(
    String scope, {
    Future<void> Function(Future<void> Function() deleteLocked)? whileLocked,
  }) async {
    if (scope == pauseScope && !deleteCalled.isCompleted) {
      deleteCalled.complete();
      await releaseDelete.future;
    }
    return super.deleteAccount(scope, whileLocked: whileLocked);
  }
}

class _GatedReadCreds extends _MemoryCreds {
  _GatedReadCreds(super.credentials);

  final firstReadEntered = Completer<void>();
  final firstReadRelease = Completer<void>();
  int reads = 0;

  @override
  Future<ClassicCredentials?> read() async {
    reads++;
    if (reads == 1) {
      if (!firstReadEntered.isCompleted) firstReadEntered.complete();
      await firstReadRelease.future;
    }
    return super.read();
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
    final ledger = (await SharedPreferences.getInstance()).getStringList(
      classicPendingCacheDeletionsKey,
    );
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
    final ledger = (await SharedPreferences.getInstance()).getStringList(
      classicPendingCacheDeletionsKey,
    );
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
      (await SharedPreferences.getInstance()).getStringList(classicPendingCacheDeletionsKey),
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
      final publishedIds = state.gradeSubjects.map((subject) => subject.courseSectionId).toSet();
      expect(publishedIds, contains(TwoSectionGradeSource.sectionA));
      expect(publishedIds, isNot(contains(TwoSectionGradeSource.sectionB)));
      final entries = decodeGradeEntries(
        (await cache.read(scope)).entry('grades')?.data,
      );
      expect(
        entries.keys,
        containsAll([
          TwoSectionGradeSource.sectionA,
          TwoSectionGradeSource.sectionB,
        ]),
      );
    },
  );

  test(
    'validated-only publication distinguishes null, empty, and non-empty sets',
    () async {
      final temp = await Directory.systemTemp.createTemp('spigaa-state-sets-');
      addTearDown(() => temp.delete(recursive: true));
      final cache = ClassicAcademicCache(rootDirectory: temp);
      final sync = ClassicAcademicSyncService(cache: cache);
      final scope = classicCacheAccountScope('alice');
      await sync.recordGradeSuccess(
        scope,
        courseSectionId: 'SECTION-A',
        description: 'A',
        component: _gradeComponent('A', average: 7),
      );
      await sync.recordGradeSuccess(
        scope,
        courseSectionId: 'SECTION-B',
        description: 'B',
        component: _gradeComponent('B', average: 8),
      );
      final snapshot = await cache.read(scope);

      AppState makeState() => AppState(
        classicSourceOverride: TwoSectionGradeSource(),
        classicCredentials: _MemoryCreds(
          const ClassicCredentials(username: 'alice', password: 'pw'),
        ),
        classicCache: cache,
        classicSync: sync,
      )..classicLinked = true;

      final nullFilter = makeState();
      addTearDown(nullFilter.dispose);
      nullFilter.publishRefreshedGradesForTest(snapshot);
      expect(
        nullFilter.gradeSubjects.map((s) => s.courseSectionId).toSet(),
        {'SECTION-A', 'SECTION-B'},
      );

      final emptyFilter = makeState();
      addTearDown(emptyFilter.dispose);
      emptyFilter.publishRefreshedGradesForTest(
        snapshot,
        onlyValidatedSubjectIds: const <String>{},
      );
      expect(emptyFilter.gradeSubjects, isEmpty);

      final nonEmpty = makeState();
      addTearDown(nonEmpty.dispose);
      nonEmpty.publishRefreshedGradesForTest(
        snapshot,
        onlyValidatedSubjectIds: const {'SECTION-A'},
      );
      expect(
        nonEmpty.gradeSubjects.map((s) => s.courseSectionId).toSet(),
        {'SECTION-A'},
      );
    },
  );

  test(
    'failed manual refresh publishes no cached subjects and preserves live errors',
    () async {
      final temp = await Directory.systemTemp.createTemp('spigaa-state-fail-');
      addTearDown(() => temp.delete(recursive: true));
      final cache = ClassicAcademicCache(rootDirectory: temp);
      final sync = ClassicAcademicSyncService(cache: cache);
      final scope = classicCacheAccountScope('alice');
      await sync.recordGradeSuccess(
        scope,
        courseSectionId: TwoSectionGradeSource.sectionA,
        description: 'Synthetic Course',
        component: _gradeComponent('Cached A', average: 5),
      );
      await sync.recordGradeSuccess(
        scope,
        courseSectionId: TwoSectionGradeSource.sectionB,
        description: 'Synthetic Course',
        component: _gradeComponent('Cached B', average: 5),
      );
      // Seed as a fresh completed pass so login's unawaited cache restore does
      // not start a concurrent stale-while-revalidate grade load.
      await sync.finishGradesRefresh(scope, succeededAll: true);
      SharedPreferences.setMockInitialValues({});
      final failing = <String>{TwoSectionGradeSource.sectionA};
      final source = TwoSectionGradeSource(
        failingSubjects: failing,
        maxFailuresBySubject: {
          TwoSectionGradeSource.sectionA: 20,
          TwoSectionGradeSource.sectionB: 20,
        },
        failure: const ClassicFormatException('injected format failure'),
      );
      final state = AppState(
        auth: _StubAuth(),
        client: _loginClient(),
        classicSourceOverride: source,
        classicCredentials: _MemoryCreds(
          const ClassicCredentials(username: 'alice', password: 'pw'),
        ),
        classicCache: cache,
        classicSync: sync,
      )..classicLinked = true;
      addTearDown(state.dispose);
      await state.login('student', 'password');

      // Live load: A fails (producing a live error), B succeeds.
      await state.refreshGrades();
      final liveA = state.gradeSubjects.firstWhere(
        (subject) => subject.courseSectionId == TwoSectionGradeSource.sectionA,
      );
      expect(liveA.hasError, isTrue);
      final liveB = state.gradeSubjects.firstWhere(
        (subject) => subject.courseSectionId == TwoSectionGradeSource.sectionB,
      );
      expect(liveB.hasError, isFalse);

      // Manual cache refresh: every subject fails, so nothing was validated.
      failing.add(TwoSectionGradeSource.sectionB);
      final result = await state.refreshClassicCache();
      expect(result, isNotNull);
      expect(result!.skipped, isFalse);
      expect(result.validatedGradeSubjectIds, isEmpty);

      final ids = state.gradeSubjects.map((subject) => subject.courseSectionId).toSet();
      expect(ids, {
        TwoSectionGradeSource.sectionA,
        TwoSectionGradeSource.sectionB,
      });
      final afterA = state.gradeSubjects.firstWhere(
        (subject) => subject.courseSectionId == TwoSectionGradeSource.sectionA,
      );
      expect(afterA.hasError, isTrue);
      final afterB = state.gradeSubjects.firstWhere(
        (subject) => subject.courseSectionId == TwoSectionGradeSource.sectionB,
      );
      expect(afterB.hasError, isFalse);
      expect(afterB.component?.officialAverage, liveB.component?.officialAverage);
      expect(afterB.component?.officialAverage, isNot(5));
    },
  );

  test(
    'foreground grades report partial then failed while keeping cached data',
    () async {
      final temp = await Directory.systemTemp.createTemp(
        'spigaa-state-outcome-',
      );
      addTearDown(() => temp.delete(recursive: true));
      final cache = ClassicAcademicCache(rootDirectory: temp);
      final sync = ClassicAcademicSyncService(cache: cache);
      final scope = classicCacheAccountScope('alice');
      await sync.recordCourseSections(scope, []);
      // Seed a fresh completed pass so login's unawaited cache restore does
      // not start a concurrent stale-while-revalidate grade load.
      await sync.finishGradesRefresh(scope, succeededAll: true);
      SharedPreferences.setMockInitialValues({});
      final failing = <String>{TwoSectionGradeSource.sectionA};
      final state = AppState(
        auth: _StubAuth(),
        client: _loginClient(),
        classicSourceOverride: TwoSectionGradeSource(
          failingSubjects: failing,
          maxFailuresBySubject: {
            TwoSectionGradeSource.sectionA: 20,
            TwoSectionGradeSource.sectionB: 20,
          },
          failure: const ClassicFormatException('injected format failure'),
        ),
        classicCredentials: _FixedOwnerCreds(
          const ClassicCredentials(username: 'alice', password: 'pw'),
        ),
        classicCache: cache,
        classicSync: sync,
      )..classicLinked = true;
      addTearDown(state.dispose);
      await state.login('student', 'password');

      await state.refreshGrades();
      expect(state.classicCacheStatus.phase, ClassicSyncPhase.partial);
      final partial = (await cache.read(scope)).entry('grades')!;
      expect(partial.lastOutcome, ClassicCacheOutcome.partial);
      expect(partial.hasData, isTrue);

      failing.add(TwoSectionGradeSource.sectionB);
      await state.refreshGrades();
      final failed = (await cache.read(scope)).entry('grades')!;
      expect(failed.lastOutcome, ClassicCacheOutcome.failed);
      expect(failed.data, partial.data);
      expect(state.classicCacheStatus.phase, ClassicSyncPhase.failed);
      expect(state.classicCacheStatus.lastOutcome, ClassicCacheOutcome.failed);
      expect(state.classicCacheStatus.hasCachedData, isTrue);
    },
  );

  test(
    'a superseded grades load releases only its own cached pass marker',
    () async {
      final temp = await Directory.systemTemp.createTemp('spigaa-state-pass-');
      addTearDown(() => temp.delete(recursive: true));
      final cache = ClassicAcademicCache(rootDirectory: temp);
      final sync = ClassicAcademicSyncService(cache: cache);
      final scope = classicCacheAccountScope('alice');
      // Seed a fresh completed pass so login's unawaited cache restore does
      // not start a concurrent stale-while-revalidate grade load.
      await sync.finishGradesRefresh(scope, succeededAll: true);
      SharedPreferences.setMockInitialValues({});
      final source = _GatedTwoSectionSource();
      final state = AppState(
        auth: _StubAuth(),
        client: _loginClient(),
        classicSourceOverride: source,
        classicCredentials: _FixedOwnerCreds(
          const ClassicCredentials(username: 'alice', password: 'pw'),
        ),
        classicCache: cache,
        classicSync: sync,
      )..classicLinked = true;
      addTearDown(state.dispose);
      await state.login('student', 'password');

      await sync.recordGradeEmpty(scope, courseSectionId: 'archived', description: 'Old');

      // Load 1: held mid-flight after its cached pass claimed the marker.
      source.holdNextPortal();
      final stale = state.refreshGrades();
      await source.waitUntilHeld();
      for (var i = 0; i < 200; i++) {
        final entry = (await cache.read(scope)).entry('grades');
        if (entry != null && entry.refreshRunning) break;
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      var entry = (await cache.read(scope)).entry('grades');
      expect(entry, isNotNull);
      expect(entry!.refreshRunning, isTrue);

      // Load 2 supersedes it and settles the resource while load 1 is held.
      await state.refreshGrades();
      entry = (await cache.read(scope)).entry('grades');
      expect(entry!.lastOutcome, ClassicCacheOutcome.success);
      expect(decodeGradeEntries(entry.data), isNot(contains('archived')));
      // Load 1 still owns a live pass, so the marker must stay running.
      expect(entry.refreshRunning, isTrue);
      expect(state.classicCacheStatus.refreshRunning, isTrue);
      expect(state.classicCacheStatus.lastOutcome, ClassicCacheOutcome.success);

      // Releasing the held load: it finishes stale and must release only its
      // own ownership without overwriting load 2's settled outcome.
      source.releaseHeld();
      await stale;
      entry = (await cache.read(scope)).entry('grades')!;
      expect(entry.refreshRunning, isFalse);
      expect(entry.refreshPasses, 0);
      expect(entry.refreshPassIds, isEmpty);
      expect(entry.lastOutcome, ClassicCacheOutcome.success);
      expect(entry.completeness, ClassicCacheCompleteness.complete);
      expect(state.classicCacheStatus.refreshRunning, isFalse);
      expect(state.classicCacheStatus.phase, ClassicSyncPhase.success);
      expect(state.classicCacheStatus.lastOutcome, ClassicCacheOutcome.success);
    },
  );

  test(
    'explicit link binds background authorization to its owner; credential replacement invalidates it',
    () async {
      SharedPreferences.setMockInitialValues({});
      final temp = await Directory.systemTemp.createTemp('spigaa-state-owner-');
      addTearDown(() => temp.delete(recursive: true));
      final cache = ClassicAcademicCache(rootDirectory: temp);
      final sync = ClassicAcademicSyncService(cache: cache);
      final creds = _MemoryCreds(
        const ClassicCredentials(username: 'alice', password: 'pw'),
      );
      final state = AppState(
        auth: _StubAuth(),
        client: _loginClient(),
        classicSourceOverride: TwoSectionGradeSource(),
        classicCredentials: creds,
        classicCache: cache,
        classicSync: sync,
      )..classicLinked = true;
      addTearDown(state.dispose);

      await state.markClassicLinked(rewarm: true, reloadGrades: false);
      var prefs = await SharedPreferences.getInstance();
      expect(classicLinkOwnerFor(prefs), 'alice');

      // Automatic recovery preserves the existing owner; it must not mint
      // authorization from whatever credentials happen to be stored now.
      creds.credentials = const ClassicCredentials(
        username: 'bob',
        password: 'pw2',
      );
      await state.markClassicLinked(rewarm: false, reloadGrades: false);
      prefs = await SharedPreferences.getInstance();
      expect(classicLinkOwnerFor(prefs), 'alice');

      // A new account signing in replaces credentials: the previous owner's
      // authorization is invalidated rather than inherited.
      creds.credentials = const ClassicCredentials(
        username: 'alice',
        password: 'pw',
      );
      await state.login('bob', 'pw2');
      expect(creds.credentials?.username, 'bob');
      prefs = await SharedPreferences.getInstance();
      expect(classicLinkOwnerFor(prefs), isNull);
      expect(prefs.getBool(classicLinkedPreferenceKey), isNot(isTrue));
      expect(state.classicLinked, isFalse);
    },
  );

  test(
    'account switch invalidates link authorization even when credential save fails',
    () async {
      SharedPreferences.setMockInitialValues({
        classicLinkedPreferenceKey: true,
        classicLinkOwnerPreferenceKey: 'alice',
      });
      final temp = await Directory.systemTemp.createTemp('spigaa-state-save-');
      addTearDown(() => temp.delete(recursive: true));
      final cache = ClassicAcademicCache(rootDirectory: temp);
      final sync = ClassicAcademicSyncService(cache: cache);
      final creds = _MemoryCreds(
        const ClassicCredentials(username: 'alice', password: 'pw'),
      )..failSave = true;
      final state = AppState(
        auth: _StubAuth(),
        client: _loginClient(),
        classicSourceOverride: TwoSectionGradeSource(),
        classicCredentials: creds,
        classicCache: cache,
        classicSync: sync,
      )..classicLinked = true;
      addTearDown(state.dispose);

      // The persisted session belongs to Bob even though Alice's credentials
      // could not be replaced; Alice's explicit link must not stay authorized.
      await state.login('bob', 'pw2');

      expect(creds.credentials?.username, 'alice');
      final prefs = await SharedPreferences.getInstance();
      expect(classicLinkOwnerFor(prefs), isNull);
      expect(prefs.getBool(classicLinkedPreferenceKey), isNot(isTrue));
      expect(state.classicLinked, isFalse);
    },
  );

  test('relink overlapping logout writes no link preferences after cleanup', () async {
    SharedPreferences.setMockInitialValues({
      classicLinkedPreferenceKey: true,
      classicLinkOwnerPreferenceKey: 'alice',
    });
    final temp = await Directory.systemTemp.createTemp('spigaa-state-relink-');
    addTearDown(() => temp.delete(recursive: true));
    final cache = ClassicAcademicCache(rootDirectory: temp);
    final sync = ClassicAcademicSyncService(cache: cache);
    final creds = _GatedReadCreds(
      const ClassicCredentials(username: 'alice', password: 'pw'),
    );
    final state = AppState(
      classicCredentials: creds,
      classicCache: cache,
      classicSync: sync,
    )..classicLinked = true;
    addTearDown(state.dispose);

    final linkFuture = state.markClassicLinked(
      photoUrl: 'https://example.invalid/photo.png',
      rewarm: true,
      reloadGrades: false,
    );
    await creds.firstReadEntered.future;
    final logoutFuture = state.logout();
    // Let logout run as far as it can without releasing the gated read. In
    // the broken ordering it reaches its own credential read and clears prefs
    // before the relink writes them.
    for (var i = 0; i < 100; i++) {
      await Future<void>.delayed(Duration.zero);
    }
    expect(
      creds.reads,
      1,
      reason: 'logout cleanup must wait for the relink critical section',
    );
    creds.firstReadRelease.complete();
    await linkFuture;
    await logoutFuture;

    final prefs = await SharedPreferences.getInstance();
    expect(classicLinkOwnerFor(prefs), isNull);
    expect(prefs.getBool(classicLinkedPreferenceKey), isNot(isTrue));
    expect(state.classicLinked, isFalse);
  });

  test(
    'failed credential read never redirects logout to an older pending account',
    () async {
      final temp = await Directory.systemTemp.createTemp('spigaa-state-read-');
      addTearDown(() => temp.delete(recursive: true));
      final aliceScope = classicCacheAccountScope('alice');
      final bobScope = classicCacheAccountScope('bob');
      final cache = ClassicAcademicCache(rootDirectory: temp);
      final sync = ClassicAcademicSyncService(cache: cache);
      await sync.recordCourseSections(aliceScope, const [
        CourseSection(courseSectionId: 'A1', name: 'Math'),
      ]);
      await sync.recordCourseSections(bobScope, const [
        CourseSection(courseSectionId: 'B1', name: 'Physics'),
      ]);
      SharedPreferences.setMockInitialValues({
        classicPendingCacheDeletionsKey: <String>[aliceScope],
      });
      final creds = _MemoryCreds(
        const ClassicCredentials(username: 'bob', password: 'pw'),
      );
      final state = AppState(
        classicSourceOverride: TwoSectionGradeSource(),
        classicCredentials: creds,
        classicCache: cache,
        classicSync: sync,
      )..classicLinked = true;
      addTearDown(state.dispose);

      // Bob is active but this session never resolved a verified cache scope.
      creds.failRead = true;
      await state.logout();

      expect(state.credentialCleanupStatus, CredentialCleanupStatus.failed);
      expect(creds.credentials?.username, 'bob');
      final ledger =
          (await SharedPreferences.getInstance()).getStringList(classicPendingCacheDeletionsKey) ??
          const <String>[];
      expect(ledger, [aliceScope]);
      expect((await cache.read(aliceScope)).entries, isNotEmpty);
      expect((await cache.read(bobScope)).entries, isNotEmpty);
    },
  );

  test(
    'verified current scope is deleted on failed read; older obligation is retried separately',
    () async {
      final temp = await Directory.systemTemp.createTemp('spigaa-state-ver-');
      addTearDown(() => temp.delete(recursive: true));
      final aliceScope = classicCacheAccountScope('alice');
      final bobScope = classicCacheAccountScope('bob');
      final cache = _StuckDeletionCache(
        rootDirectory: temp,
        stuckScope: aliceScope,
      );
      final sync = ClassicAcademicSyncService(cache: cache);
      await sync.recordCourseSections(aliceScope, const [
        CourseSection(courseSectionId: 'A1', name: 'Math'),
      ]);
      final creds = _MemoryCreds(
        const ClassicCredentials(username: 'bob', password: 'pw'),
      );
      SharedPreferences.setMockInitialValues({
        classicPendingCacheDeletionsKey: <String>[aliceScope],
      });
      final state = AppState(
        classicSourceOverride: TwoSectionGradeSource(),
        classicCredentials: creds,
        classicCache: cache,
        classicSync: sync,
      )..classicLinked = true;
      addTearDown(state.dispose);

      // Resolve Bob's verified scope while credentials are readable.
      final refreshed = await state.refreshClassicCache();
      expect(refreshed, isNotNull);
      expect((await cache.read(bobScope)).entries, isNotEmpty);

      creds.failRead = true;
      await state.logout();
      // Bob's verified cache was deleted; Alice's stuck deletion remains owed
      // and its cache is intact.
      expect((await cache.read(bobScope)).entries, isEmpty);
      expect((await cache.read(aliceScope)).entries, isNotEmpty);
      var ledger =
          (await SharedPreferences.getInstance()).getStringList(classicPendingCacheDeletionsKey) ??
          const <String>[];
      expect(ledger, [aliceScope]);

      // Unstick Alice and let a subsequent cleanup drain retry her obligation
      // without re-acknowledging Bob's already-completed cleanup.
      cache.stuckScope = null;
      creds.failRead = false;
      await state.logout();
      ledger =
          (await SharedPreferences.getInstance()).getStringList(classicPendingCacheDeletionsKey) ??
          const <String>[];
      expect(ledger, isEmpty);
      expect((await cache.read(aliceScope)).entries, isEmpty);
      expect((await cache.read(bobScope)).entries, isEmpty);
    },
  );

  test(
    'stale drain cannot delete a cache reactivated by a new login',
    () async {
      final temp = await Directory.systemTemp.createTemp('spigaa-state-race-');
      addTearDown(() => temp.delete(recursive: true));
      final aliceScope = classicCacheAccountScope('alice');
      final bobScope = classicCacheAccountScope('bob');
      final cache = ClassicAcademicCache(rootDirectory: temp);
      final sync = ClassicAcademicSyncService(cache: cache);
      await sync.recordCourseSections(aliceScope, const [
        CourseSection(courseSectionId: 'A1', name: 'Math'),
      ]);
      await sync.recordCourseSections(bobScope, const [
        CourseSection(courseSectionId: 'B1', name: 'Physics'),
      ]);
      // Seed a fresh completed pass so login's unawaited cache restore does
      // not start a concurrent stale-while-revalidate grade load.
      await sync.finishGradesRefresh(aliceScope, succeededAll: true);
      SharedPreferences.setMockInitialValues({
        classicPendingCacheDeletionsKey: <String>[aliceScope],
      });

      final entered = Completer<void>();
      final gate = Completer<void>();
      final credsB = _MemoryCreds(
        const ClassicCredentials(username: 'bob', password: 'pw'),
      );
      final stateB = AppState(
        classicSourceOverride: TwoSectionGradeSource(),
        classicCredentials: credsB,
        classicCache: cache,
        classicSync: sync,
      )..classicLinked = true;
      addTearDown(stateB.dispose);
      stateB.pendingDeletionBeforeLockForTesting = (scope) async {
        if (scope == aliceScope) {
          if (!entered.isCompleted) entered.complete();
          await gate.future;
        }
      };

      // An earlier session's drain snapshots Alice and pauses before locking.
      final drain = stateB.drainPendingCacheDeletionsForTest(
        exclude: bobScope,
      );
      await entered.future;

      // Alice signs in again and reactivates her cache.
      final credsA = _MemoryCreds(
        const ClassicCredentials(username: 'alice', password: 'pw'),
      );
      final stateA = AppState(
        auth: _StubAuth(),
        client: _loginClient(),
        classicSourceOverride: TwoSectionGradeSource(),
        classicCredentials: credsA,
        classicCache: cache,
        classicSync: sync,
      )..classicLinked = true;
      addTearDown(stateA.dispose);
      await stateA.login('alice', 'password');
      await _waitFor(() async {
        final prefs = await SharedPreferences.getInstance();
        final ledger = prefs.getStringList(classicPendingCacheDeletionsKey) ?? const <String>[];
        return !ledger.contains(aliceScope);
      });

      gate.complete();
      await drain;

      // Login starts an unawaited cache restore that triggers the stale grades
      // load and its tracked cache writes. Join it so the temp directory is not
      // deleted while those writes are still landing.
      await stateA.ensureGradesLoaded();

      // The reactivation canceled the obligation before the drain resumed.
      expect((await cache.read(aliceScope)).entries, isNotEmpty);
      final ledger =
          (await SharedPreferences.getInstance()).getStringList(classicPendingCacheDeletionsKey) ??
          const <String>[];
      expect(ledger, isEmpty);
    },
  );

  test(
    'deletion wins before reactivation and does not recur after the new session',
    () async {
      final temp = await Directory.systemTemp.createTemp('spigaa-state-win-');
      addTearDown(() => temp.delete(recursive: true));
      final aliceScope = classicCacheAccountScope('alice');
      final cache = ClassicAcademicCache(rootDirectory: temp);
      final sync = ClassicAcademicSyncService(cache: cache);
      await sync.recordCourseSections(aliceScope, const [
        CourseSection(courseSectionId: 'A1', name: 'Math'),
      ]);
      SharedPreferences.setMockInitialValues({
        classicPendingCacheDeletionsKey: <String>[aliceScope],
      });

      final stateB = AppState(
        classicSourceOverride: TwoSectionGradeSource(),
        classicCredentials: _MemoryCreds(
          const ClassicCredentials(username: 'bob', password: 'pw'),
        ),
        classicCache: cache,
        classicSync: sync,
      )..classicLinked = true;
      addTearDown(stateB.dispose);

      // Deletion wins the race before Alice reactivates.
      await stateB.drainPendingCacheDeletionsForTest();
      expect((await cache.read(aliceScope)).entries, isEmpty);

      // Alice's new session can safely recreate its cache.
      final stateA = AppState(
        classicSourceOverride: TwoSectionGradeSource(),
        classicCredentials: _MemoryCreds(
          const ClassicCredentials(username: 'alice', password: 'pw'),
        ),
        classicCache: cache,
        classicSync: sync,
      )..classicLinked = true;
      addTearDown(stateA.dispose);
      final refreshed = await stateA.refreshClassicCache();
      expect(refreshed, isNotNull);
      expect((await cache.read(aliceScope)).entries, isNotEmpty);

      // No stale obligation continues deleting the recreated cache.
      await stateB.drainPendingCacheDeletionsForTest();
      expect((await cache.read(aliceScope)).entries, isNotEmpty);
      final ledger =
          (await SharedPreferences.getInstance()).getStringList(classicPendingCacheDeletionsKey) ??
          const <String>[];
      expect(ledger, isEmpty);
    },
  );

  test(
    'pending deletion does not deadlock a cache precondition waiting on the session lock',
    () async {
      final temp = await Directory.systemTemp.createTemp('spigaa-state-lock-');
      addTearDown(() => temp.delete(recursive: true));
      final aliceScope = classicCacheAccountScope('alice');
      final cache = _PausingDeletionCache(rootDirectory: temp)..pauseScope = aliceScope;
      addTearDown(() {
        if (!cache.releaseDelete.isCompleted) cache.releaseDelete.complete();
      });
      final sync = ClassicAcademicSyncService(cache: cache);
      await sync.recordCourseSections(aliceScope, const [
        CourseSection(courseSectionId: 'A1', name: 'Math'),
      ]);
      SharedPreferences.setMockInitialValues({
        classicPendingCacheDeletionsKey: <String>[aliceScope],
      });
      final state = AppState(
        classicCredentials: _MemoryCreds(
          const ClassicCredentials(username: 'bob', password: 'pw'),
        ),
        classicCache: cache,
        classicSync: sync,
      )..classicLinked = true;
      addTearDown(state.dispose);

      final previousFileLock = SessionRecordStore.fileLockEnabled;
      SessionRecordStore.fileLockEnabled = true;
      addTearDown(() => SessionRecordStore.fileLockEnabled = previousFileLock);

      final drain = state.drainPendingCacheDeletionsForTest();
      await cache.deleteCalled.future;

      var preconditionTimedOut = false;
      final mutation = cache.mutate(
        aliceScope,
        (current) => ClassicCacheUpdate(
          entries: Map<String, ClassicCacheEntry>.of(current.entries),
        ),
        precondition: (_) async {
          try {
            await SessionRecordStore.exclusive(
              (prefs) async => true,
            ).timeout(const Duration(seconds: 2));
            return true;
          } on TimeoutException {
            preconditionTimedOut = true;
            return false;
          }
        },
      );
      await mutation;
      expect(
        preconditionTimedOut,
        isFalse,
        reason: 'deletion must acquire the account lock before the session lock',
      );

      cache.releaseDelete.complete();
      await drain;
      expect((await cache.read(aliceScope)).entries, isEmpty);
      final ledger =
          (await SharedPreferences.getInstance()).getStringList(classicPendingCacheDeletionsKey) ??
          const <String>[];
      expect(ledger, isEmpty);
    },
  );
}

Future<void> _waitFor(Future<bool> Function() condition) async {
  final deadline = DateTime.now().add(const Duration(seconds: 5));
  while (!await condition()) {
    if (DateTime.now().isAfter(deadline)) {
      throw TimeoutException('condition not met in time');
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

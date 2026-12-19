// AppState integration with the persistent classic cache: manual refresh,
// account-isolated logout deletion and visible cache status.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:spigaa/data/cache/academic_cache.dart';
import 'package:spigaa/data/classic/classic.dart';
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
}

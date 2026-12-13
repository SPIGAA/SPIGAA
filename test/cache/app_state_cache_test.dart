// Cache-first startup and grades hydration for AppState (plan §6.1, §7.2).

import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:student_portal/data/cache/account_store.dart';
import 'package:student_portal/data/cache/cache_repository.dart';
import 'package:student_portal/data/sync/resource_spec.dart';
import 'package:student_portal/models.dart';
import 'package:student_portal/state/app_state.dart';

import '../cache/fake_cache_store.dart';
import '../classic_fixtures.dart';

const _username = 'student';
const _studentId = 700001;

const _profile = UserProfile(
  username: _username,
  name: 'Cached',
  surname: 'Student',
  email: 'cached@example.invalid',
);

const _enrollment = Enrollment(
  enrollmentNumber: 1001,
  studentId: _studentId,
  course: 'Sample course',
  year: 2026,
  term: 1,
);

class _Seeded {
  _Seeded(this.accountStore, this.store, this.accountKey);
  final AccountStore accountStore;
  final FakeCacheStore store;
  final String accountKey;
}

Future<_Seeded> _seed() async {
  SharedPreferences.setMockInitialValues({});
  final accountStore = AccountStore(random: Random(7));
  final accountKey = await accountStore.accountKeyFor(_username);
  await accountStore.bind(
    username: _username,
    accessToken: 'access',
    refreshToken: 'refresh',
    expiresAt: DateTime.now().add(const Duration(hours: 1)),
    studentId: _studentId,
  );
  final store = FakeCacheStore();
  final repository = CacheRepository(
    store: store,
    accountKey: () => accountKey,
  );
  await repository.write(
    resource: ResourceCatalog.profile.id,
    codec: ResourceCatalog.profile.codec,
    value: _profile,
  );
  await repository.write(
    resource: ResourceCatalog.enrollments.id,
    codec: ResourceCatalog.enrollments.codec,
    value: <Enrollment>[_enrollment],
  );
  await repository.write(
    resource: ResourceCatalog.schedule.id,
    codec: ResourceCatalog.schedule.codec,
    value: <ScheduleDay>[],
  );
  return _Seeded(accountStore, store, accountKey);
}

MockClient _offlineClient() =>
    MockClient((_) async => http.Response('Unavailable', 503));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('restore publishes cached data while the network is offline', () async {
    final seeded = await _seed();
    final state = AppState(
      client: _offlineClient(),
      accountStore: seeded.accountStore,
      cacheStore: seeded.store,
    );
    addTearDown(state.dispose);

    await state.restore();

    expect(state.status, AppStatus.ready);
    expect(state.userProfile?.fullName, 'Cached Student');
    expect(state.enrollments.single.enrollmentNumber, 1001);
    expect(state.accountKey, seeded.accountKey);
    expect(
      state.syncStateFor('profile').freshness.name,
      anyOf('fresh', 'stale'),
    );
  });

  test('restore never publishes another account cache', () async {
    SharedPreferences.setMockInitialValues({});
    final otherStore = AccountStore(random: Random(7));
    final otherKey = await otherStore.accountKeyFor('someone-else');
    final store = FakeCacheStore();
    final repository = CacheRepository(
      store: store,
      accountKey: () => otherKey,
    );
    await repository.write(
      resource: ResourceCatalog.profile.id,
      codec: ResourceCatalog.profile.codec,
      value: _profile,
    );

    final accountStore = AccountStore(random: Random(7));
    await accountStore.bind(
      username: _username,
      accessToken: 'access',
      refreshToken: 'refresh',
      expiresAt: DateTime.now().add(const Duration(hours: 1)),
      studentId: _studentId,
    );

    final state = AppState(
      client: _offlineClient(),
      accountStore: accountStore,
      cacheStore: store,
    );
    addTearDown(state.dispose);

    await state.restore();

    expect(state.status, AppStatus.restoreError);
    expect(state.userProfile, isNull);
  });

  test(
    'ensureGradesLoaded hydrates fresh grade records without a fetch',
    () async {
      final seeded = await _seed();
      final repository = CacheRepository(
        store: seeded.store,
        accountKey: () => seeded.accountKey,
      );
      const subject = CourseSection(
        courseSectionId: 'section-1',
        name: 'Synthetic Course',
      );
      const grade = GradeComponent(
        description: 'Synthetic Course',
        officialAverage: 8,
        finalResult: null,
        year: 2026,
        term: 1,
        units: <GradeUnit>[],
      );
      final write = await repository.write(
        resource: ResourceCatalog.grades.id,
        codec: ResourceCatalog.grades.codec,
        value: grade,
        scope: subject.courseSectionId,
      );
      expect(write, isNotNull);

      final source = FakeClassicSource();
      final state = AppState(
        client: _offlineClient(),
        accountStore: seeded.accountStore,
        cacheStore: seeded.store,
        classicSourceOverride: source,
      );
      addTearDown(state.dispose);
      state.classicLinked = true;

      await state.restore();
      await state.ensureGradesLoaded();

      expect(state.grades, hasLength(1));
      expect(state.grades.single.description, 'Synthetic Course');
      expect(state.gradeSubjects.single.courseSectionId, 'section-1');
      expect(state.gradesError, isNull);
      expect(source.log, isEmpty);
    },
  );
}

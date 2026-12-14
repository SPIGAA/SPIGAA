// Tests for the offline hydration of the grades (the real-world iOS
// airplane-mode failure: the grades were cached but never restored).
//
// The grades are cached per course section and are hydrated from the disk on
// startup. They cannot wait for the portal: offline the WebView never
// becomes ready, so the grade loader never runs and the screen would show
// nothing even though the records are on the disk.

import 'dart:io';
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

import 'fake_cache_store.dart';

const _username = 'student';
const _studentId = 700001;
const _sectionId = 'section-1';

const _profile = UserProfile(
  username: _username,
  name: 'Cached',
  surname: 'Student',
  email: 'cached@example.invalid',
);

const _grade = GradeComponent(
  description: 'Synthetic Course',
  officialAverage: 7,
  finalResult: null,
  year: 2026,
  term: 1,
  units: <GradeUnit>[],
);

/// A client whose every request fails, as an unreachable network does.
http.Client _offlineClient() =>
    MockClient((request) async => throw const SocketException('offline'));

Future<void> _seed<T>(
  FakeCacheStore store,
  String accountKey,
  ResourceSpec<T> spec,
  T value, {
  String? scope,
}) async {
  final repository = CacheRepository(
    store: store,
    accountKey: () => accountKey,
    clock: () => DateTime.now(),
  );
  final written = await repository.write(
    resource: spec.id,
    codec: spec.codec,
    value: value,
    scope: scope,
  );
  expect(written, isNotNull, reason: 'the ${spec.id} seed must be stored');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('the cached grades are published at startup, without the portal',
      () async {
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
    await _seed(store, accountKey, ResourceCatalog.profile, _profile);
    await _seed(
      store,
      accountKey,
      ResourceCatalog.grades,
      _grade,
      scope: _sectionId,
    );

    // No classic source override: the portal can never become ready, which is
    // exactly the airplane-mode situation.
    final state = AppState(
      client: _offlineClient(),
      accountStore: accountStore,
      cacheStore: store,
    )..classicLinked = true;
    addTearDown(state.dispose);

    await state.restore();

    expect(state.classicData.ready, isFalse);
    expect(state.grades, hasLength(1));
    expect(state.grades.single.description, 'Synthetic Course');
    expect(state.gradeSubjects.single.courseSectionId, _sectionId);
    // The scoped state of the hydrated scope is published as well.
    expect(
      state.syncStateFor('grades', scope: _sectionId).hasUsableValue,
      isTrue,
    );
  });

  test('the startup hydration does not wait for the grade loader', () async {
    SharedPreferences.setMockInitialValues({});
    final accountStore = AccountStore(random: Random(11));
    final accountKey = await accountStore.accountKeyFor(_username);
    await accountStore.bind(
      username: _username,
      accessToken: 'access',
      refreshToken: 'refresh',
      expiresAt: DateTime.now().add(const Duration(hours: 1)),
      studentId: _studentId,
    );

    final store = FakeCacheStore();
    await _seed(store, accountKey, ResourceCatalog.profile, _profile);
    await _seed(
      store,
      accountKey,
      ResourceCatalog.grades,
      _grade,
      scope: _sectionId,
    );

    final state = AppState(
      client: _offlineClient(),
      accountStore: accountStore,
      cacheStore: store,
    );
    addTearDown(state.dispose);

    // The grade loader cannot run at all without the portal.
    await state.ensureGradesLoaded();
    expect(state.grades, isEmpty);

    // The startup path publishes the cached grades anyway.
    await state.restore();
    expect(state.grades, hasLength(1));
    expect(state.gradeSubjects.single.courseSectionId, _sectionId);
  });

  test('an invalidated hydration does not publish the grades', () async {
    SharedPreferences.setMockInitialValues({});
    final accountStore = AccountStore(random: Random(13));
    final accountKey = await accountStore.accountKeyFor(_username);
    await accountStore.bind(
      username: _username,
      accessToken: 'access',
      refreshToken: 'refresh',
      expiresAt: DateTime.now().add(const Duration(hours: 1)),
      studentId: _studentId,
    );

    final store = FakeCacheStore();
    await _seed(store, accountKey, ResourceCatalog.profile, _profile);
    await _seed(
      store,
      accountKey,
      ResourceCatalog.grades,
      _grade,
      scope: _sectionId,
    );

    final state = AppState(
      client: _offlineClient(),
      accountStore: accountStore,
      cacheStore: store,
    );
    addTearDown(state.dispose);

    await state.restore();
    expect(state.grades, hasLength(1));

    // A fresh link invalidates the grades: the cached rows belong to a
    // session that may not be the current one.
    await state.markClassicLinked();
    expect(state.grades, isEmpty);
    expect(state.gradeSubjects, isEmpty);
  });
}

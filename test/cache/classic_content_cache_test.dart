// Cache-first hydration for the classic content cards (plan §6.1, §6.3).

import 'package:flutter_test/flutter_test.dart';

import 'package:student_portal/core/models/classic.dart';
import 'package:student_portal/data/cache/cache_repository.dart';
import 'package:student_portal/data/classic/classic_api.dart';
import 'package:student_portal/data/sync/resource_spec.dart';
import 'package:student_portal/data/sync/sync_coordinator.dart';
import 'package:student_portal/data/sync/sync_engine.dart';
import 'package:student_portal/features/classic/classic_content_controller.dart';

import '../classic_fixtures.dart';
import '../cache/fake_cache_store.dart';

const _section = CourseSection(
  courseSectionId: 'section-1',
  name: 'Synthetic Course',
  location: 'Sala 1',
  scheduleText: '2M12',
);

void _expectCachedCourse(List<CourseSection>? courses) {
  expect(courses, isNotNull);
  expect(courses, hasLength(1));
  expect(courses!.single.courseSectionId, _section.courseSectionId);
  expect(courses.single.name, _section.name);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakeCacheStore store;
  late String? account;
  late DateTime now;
  late CacheRepository repository;
  late SyncCoordinator coordinator;
  late FakeClassicSource source;
  late ClassicContentController controller;

  setUp(() {
    store = FakeCacheStore();
    account = 'account-a';
    now = DateTime.utc(2026, 1, 1, 12);
    repository = CacheRepository(
      store: store,
      accountKey: () => account,
      clock: () => now,
    );
    coordinator = SyncCoordinator(
      engine: SyncEngine(repository: repository),
      repository: repository,
      clock: () => now,
    );
    source = FakeClassicSource();
    controller = ClassicContentController(
      source: source,
      coordinator: coordinator,
    );
  });

  tearDown(() => controller.dispose());

  Future<void> seedCourses(DateTime validatedAt) async {
    final saved = now;
    now = validatedAt;
    final write = await repository.write(
      resource: ResourceCatalog.courses.id,
      codec: ResourceCatalog.courses.codec,
      value: <CourseSection>[_section],
    );
    now = saved;
    expect(write, isNotNull);
  }

  test('a fresh cache is published without a network request', () async {
    await seedCourses(now);

    await controller.ensureCourses();

    _expectCachedCourse(controller.courses);
    expect(controller.coursesError, isNull);
    expect(controller.coursesLoading, isFalse);
    expect(source.log, isEmpty);
    expect(coordinator.stateFor('courses').freshness.name, 'fresh');
  });

  test('a stale cache is published first, then refreshed', () async {
    await seedCourses(now.subtract(const Duration(hours: 7)));
    source.onGet(ClassicApi.portalPath, fixture('portal.html'));

    await controller.ensureCourses();

    expect(controller.courses, isNotNull);
    expect(
      controller.courses!.single.courseSectionId,
      isNot(_section.courseSectionId),
    );
    expect(source.log, contains('GET ${ClassicApi.portalPath}'));
    expect(store.writeCount, greaterThanOrEqualTo(2));
  });

  test(
    'a failed refresh keeps the cached courses and shows no error',
    () async {
      await seedCourses(now.subtract(const Duration(hours: 7)));

      await controller.ensureCourses();

      _expectCachedCourse(controller.courses);
      expect(controller.coursesError, isNull);
      expect(controller.coursesLoading, isFalse);
      // The failure is visible on the sync axis, not by wiping the data.
      expect(coordinator.stateFor('courses').lastOutcome.name, 'offline');
    },
  );

  test('a cache miss keeps the existing error behavior', () async {
    await controller.ensureCourses();

    expect(controller.courses, isNull);
    expect(controller.coursesError, isNotNull);
    expect(controller.coursesLoading, isFalse);
  });

  test('another account never sees the previous account cache', () async {
    await seedCourses(now);
    account = 'account-b';

    await controller.ensureCourses();

    expect(controller.courses, isNull);
    expect(controller.coursesError, isNotNull);
  });

  test('concurrent ensures share one cache read', () async {
    await seedCourses(now);
    store.readDelay = const Duration(milliseconds: 1);
    store.log.clear();

    await Future.wait(<Future<void>>[
      controller.ensureCourses(),
      controller.ensureCourses(),
      controller.ensureCourses(),
    ]);

    _expectCachedCourse(controller.courses);
    expect(
      store.log.where((entry) => entry == 'read CacheKey(courses)').length,
      1,
    );
  });
}

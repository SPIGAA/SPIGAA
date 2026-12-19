// Persistent classic academic cache: storage, codecs, provenance, locking and
// synchronization lifecycle. Offline only (fake classic HTML source).

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';

import 'package:spigaa/core/models/classic.dart';
import 'package:spigaa/core/models/grade_subjects.dart';
import 'package:spigaa/core/models/grades.dart';
import 'package:spigaa/data/cache/academic_cache.dart';
import 'package:spigaa/data/classic/classic.dart';

import 'classic_fixtures.dart';

class _ExpiredClassicSource extends FakeClassicSource {
  @override
  Future<String> get(String path) async => throw const ClassicNeedsRelinkException();
}

String _gradeCourseBase() => fixture('course_base.html').replaceFirst(
  '/sigaa/ensino/turma/consultar_turma.jsf',
  '/sigaa/ava/index.jsf',
);

GradeComponent _grade(String description, {num? average}) =>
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
            Assessment(abbreviation: 'P1', name: 'Prova 1', grade: 8.5, weight: 1),
          ],
        ),
      ],
    );

CourseSection _section(String id, [String name = 'Synthetic']) =>
    CourseSection(courseSectionId: id, name: name, location: 'C104', scheduleText: '6T12');

void main() {
  late Directory temp;
  late ClassicAcademicCache cache;
  late ClassicAcademicSyncService sync;
  final now = DateTime.utc(2026, 5, 1, 12);

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('spigaa_cache_test_');
    cache = ClassicAcademicCache(rootDirectory: temp, clock: () => now);
    sync = ClassicAcademicSyncService(cache: cache, clock: () => now);
  });

  tearDown(() async {
    if (await temp.exists()) await temp.delete(recursive: true);
  });

  group('storage', () {
    test('scope hashes account identifiers without exposing them', () {
      final scope = classicCacheAccountScope('Student.One');
      expect(scope, classicCacheAccountScope(' student.one '));
      expect(scope, isNot(contains('student')));
      expect(scope, matches(RegExp(r'^[0-9a-f]{64}$')));
      expect(scope, isNot(classicCacheAccountScope('student.two')));
    });

    test('JSON round trip preserves resources and metadata', () async {
      final scope = classicCacheAccountScope('alice');
      await sync.recordCourseSections(scope, [_section('A', 'Math')]);
      await sync.recordGradeSuccess(
        scope,
        courseSectionId: 'A',
        description: 'Math',
        component: _grade('Math'),
      );
      final snapshot = await cache.read(scope);
      expect(snapshot.schemaVersion, classicCacheSchemaVersion);
      expect(snapshot.accountScope, scope);
      expect(snapshot.entry('courseSections')!.lastSuccessAt, now);
      final decoded = decodeGradeEntries(snapshot.dataFor('grades'));
      expect(decoded.keys, ['A']);
      expect(decoded['A']!.description, 'Math');
      final resurrected = decodeGradeComponent(decoded['A']!.componentJson);
      expect(resurrected!.officialAverage, 8.5);
      expect(resurrected.units.single.assessments.single.name, 'Prova 1');
    });

    test('accounts are isolated and deletion removes only one account', () async {
      final a = classicCacheAccountScope('alice');
      final b = classicCacheAccountScope('bob');
      await sync.recordCourseSections(a, [_section('A')]);
      await sync.recordCourseSections(b, [_section('B')]);

      await cache.deleteAccount(a);

      expect((await cache.read(a)).entries, isEmpty);
      final bobSnapshot = await cache.read(b);
      expect(
        decodeList<CourseSection>(
          bobSnapshot.dataFor('courseSections')!['sections'],
          decodeCourseSection,
        )!.single.courseSectionId,
        'B',
      );
    });

    test('interrupted atomic write leaves the previous snapshot readable', () async {
      final scope = classicCacheAccountScope('alice');
      await sync.recordCourseSections(scope, [_section('A')]);
      final before = await cache.read(scope);

      cache.beforeAtomicRenameForTesting = () async {
        throw const FileSystemException('simulated crash');
      };
      await expectLater(
        sync.recordCourseSections(scope, [_section('B')]),
        throwsA(isA<FileSystemException>()),
      );
      cache.beforeAtomicRenameForTesting = null;

      final after = await cache.read(scope);
      expect(after.revision, before.revision);
      final sections = decodeList<CourseSection>(
        after.dataFor('courseSections')!['sections'],
        decodeCourseSection,
      )!;
      expect(sections.single.courseSectionId, 'A');
      // Leftover temp file is ignored by reads.
      final leftovers = await temp
          .list(recursive: true)
          .where((e) => e.path.contains('.tmp.'))
          .toList();
      expect(leftovers, isNotEmpty);
    });

    test('corrupt primary snapshot recovers from the backup', () async {
      final scope = classicCacheAccountScope('alice');
      await sync.recordCourseSections(scope, [_section('A')]);
      // Second write keeps the first primary as the backup.
      await sync.recordCourseSections(scope, [_section('A'), _section('B')]);
      await cache.snapshotFile(scope).writeAsString('{not json');

      final recovered = await cache.read(scope);
      final sections = decodeList<CourseSection>(
        recovered.dataFor('courseSections')!['sections'],
        decodeCourseSection,
      )!;
      expect(sections.map((s) => s.courseSectionId), ['A']);
      expect(await cache.corruptFile(scope).exists(), isTrue);
      // Primary was rewritten from the backup.
      final again = await cache.read(scope);
      expect(again.revision, recovered.revision);
    });

    test('corrupt primary without backup invalidates explicitly', () async {
      final scope = classicCacheAccountScope('alice');
      final dir = cache.accountDirectory(scope);
      await dir.create(recursive: true);
      await cache.snapshotFile(scope).writeAsString('corrupt');
      final snapshot = await cache.read(scope);
      expect(snapshot.entries, isEmpty);
      expect(await cache.corruptFile(scope).exists(), isTrue);
    });

    test('unknown schema version invalidates the snapshot', () async {
      final scope = classicCacheAccountScope('alice');
      await sync.recordCourseSections(scope, [_section('A')]);
      final raw = jsonDecode(await cache.snapshotFile(scope).readAsString()) as Map<String, dynamic>;
      raw['schemaVersion'] = classicCacheSchemaVersion + 99;
      await cache.snapshotFile(scope).writeAsString(jsonEncode(raw));

      final snapshot = await cache.read(scope);
      expect(snapshot.entries, isEmpty);
      expect(await cache.snapshotFile(scope).exists(), isFalse);
    });

    test('resource-level updates preserve unrelated resources', () async {
      final scope = classicCacheAccountScope('alice');
      await sync.recordCourseSections(scope, [_section('A')]);
      await sync.recordGradeSuccess(
        scope,
        courseSectionId: 'A',
        description: 'Math',
        component: _grade('Math'),
      );
      await sync.recordResource<List<PortalNews>>(
        scope,
        resource: ClassicCacheResource.portalNews,
        fetch: () async => [
          PortalNews(id: '1', title: 'News', description: 'Body'),
        ],
        encode: (items) => {
          'items': [for (final item in items) encodePortalNews(item)],
        },
        itemCount: (items) => items.length,
      );

      final snapshot = await cache.read(scope);
      expect(snapshot.entry('courseSections')?.hasData, isTrue);
      expect(decodeGradeEntries(snapshot.dataFor('grades')).keys, ['A']);
      expect(
        decodeList<PortalNews>(
          snapshot.dataFor('portalNews')!['items'],
          decodePortalNews,
        )!.single.title,
        'News',
      );
    });

    test('snapshots never contain view state, JSF forms, or REST fields', () async {
      final scope = classicCacheAccountScope('alice');
      await sync.recordGradeSuccess(
        scope,
        courseSectionId: 'A',
        description: 'Math',
        component: _grade('Math'),
      );
      final raw = await cache.snapshotFile(scope).readAsString();
      expect(raw, isNot(contains('ViewState')));
      expect(raw, isNot(contains('javax.faces')));
      expect(raw, isNot(contains('apiProvisional')));
      expect(raw, isNot(contains('idMatriculaComponente')));
      expect(raw, isNot(contains('accessToken')));
      expect(raw, isNot(contains('cookie')));
      expect(raw, isNot(contains('alice')));
    });
  });

  group('locking', () {
    test('cross-isolate exclusive lock serializes critical sections', () async {
      final lockFile = File('${temp.path}/isolate.lock');
      final log = <String>[];
      Future<void> worker(String name) => Isolate.run(() async {
        await CacheFileLock.exclusive(lockFile, () async {
          log.add('$name:start');
          await Future<void>.delayed(const Duration(milliseconds: 80));
          log.add('$name:end');
        });
      });
      await Future.wait([worker('a'), worker('b')]);
      // Each critical section is contiguous: no interleaving possible.
      for (var i = 0; i < log.length; i += 2) {
        final name = log[i].split(':').first;
        expect(log[i + 1], '$name:end');
      }
    });

    test('tryExclusive fails while the lock is held', () async {
      final lockFile = File('${temp.path}/op.lock');
      final held = await CacheFileLock.tryExclusive(lockFile);
      expect(held, isNotNull);
      expect(await CacheFileLock.tryExclusive(lockFile), isNull);
      await held!.release();
      final again = await CacheFileLock.tryExclusive(lockFile);
      expect(again, isNotNull);
      await again!.release();
    });
  });

  group('scraper-only provenance and partial updates', () {
    test('partial subject update does not mark grades complete or fresh', () async {
      final scope = classicCacheAccountScope('alice');
      await sync.markGradesRefreshStarted(scope);
      await sync.recordGradeSuccess(
        scope,
        courseSectionId: 'A',
        description: 'Math',
        component: _grade('Math'),
      );
      final mid = await cache.read(scope);
      expect(mid.entry('grades')!.completeness, ClassicCacheCompleteness.partial);
      expect(mid.entry('grades')!.lastSuccessAt, isNull);
      expect(mid.entry('grades')!.refreshRunning, isTrue);

      await sync.finishGradesRefresh(scope, succeededAll: false, errorKind: 'timeout');
      final done = await cache.read(scope);
      expect(done.entry('grades')!.completeness, ClassicCacheCompleteness.partial);
      expect(done.entry('grades')!.lastOutcome, ClassicCacheOutcome.partial);
      expect(done.entry('grades')!.refreshRunning, isFalse);
      expect(done.entry('grades')!.lastSuccessAt, isNull);
      expect(decodeGradeEntries(done.dataFor('grades')).keys, ['A']);
    });

    test('two subjects persist independently by exact courseSectionId', () async {
      final scope = classicCacheAccountScope('alice');
      await sync.markGradesRefreshStarted(scope);
      await sync.recordGradeSuccess(
        scope,
        courseSectionId: 'SECTION-1',
        description: 'Same Name',
        component: _grade('Same Name', average: 7),
      );
      await sync.recordGradeSuccess(
        scope,
        courseSectionId: 'SECTION-2',
        description: 'Same Name',
        component: _grade('Same Name', average: 9),
      );
      await sync.finishGradesRefresh(scope, succeededAll: true);
      final snapshot = await cache.read(scope);
      final entries = decodeGradeEntries(snapshot.dataFor('grades'));
      expect(entries.keys.toSet(), {'SECTION-1', 'SECTION-2'});
      expect(decodeGradeComponent(entries['SECTION-1']!.componentJson)!.officialAverage, 7);
      expect(decodeGradeComponent(entries['SECTION-2']!.componentJson)!.officialAverage, 9);
      expect(snapshot.entry('grades')!.completeness, ClassicCacheCompleteness.complete);
      expect(snapshot.entry('grades')!.lastSuccessAt, now);
    });

    test('authoritatively empty result is cached with empty status', () async {
      final scope = classicCacheAccountScope('alice');
      await sync.recordGradeEmpty(
        scope,
        courseSectionId: 'A',
        description: 'Empty',
      );
      await sync.finishGradesRefresh(scope, succeededAll: true);
      final snapshot = await cache.read(scope);
      final entry = decodeGradeEntries(snapshot.dataFor('grades'))['A']!;
      expect(entry.status, GradeEntryStatus.empty);
      expect(entry.componentJson, isNull);
      expect(snapshot.entry('grades')!.completeness, ClassicCacheCompleteness.complete);
    });

    test('failed refresh preserves known-good data and records failure', () async {
      final scope = classicCacheAccountScope('alice');
      await sync.recordCourseSections(scope, [_section('A')]);
      await sync.recordResource<List<PortalNews>>(
        scope,
        resource: ClassicCacheResource.portalNews,
        fetch: () async => [PortalNews(id: '1', title: 'News', description: 'Body')],
        encode: (items) => {
          'items': [for (final item in items) encodePortalNews(item)],
        },
        itemCount: (items) => items.length,
      );

      await expectLater(
        sync.recordResource<List<PortalNews>>(
          scope,
          resource: ClassicCacheResource.portalNews,
          fetch: () async => throw const ClassicTimeoutException(),
          encode: (items) => {'items': <dynamic>[]},
          itemCount: (items) => items.length,
        ),
        throwsA(isA<ClassicTimeoutException>()),
      );

      final snapshot = await cache.read(scope);
      final news = decodeList<PortalNews>(
        snapshot.dataFor('portalNews')!['items'],
        decodePortalNews,
      )!;
      expect(news.single.title, 'News');
      expect(snapshot.entry('portalNews')!.lastOutcome, ClassicCacheOutcome.failed);
      expect(snapshot.entry('portalNews')!.lastErrorKind, 'timeout');
    });

    test('superseded operation cannot write to cache', () async {
      final scope = classicCacheAccountScope('alice');
      var current = true;
      await sync.recordCourseSections(scope, [_section('A')], isCurrent: () => current);
      current = false; // logout/account switch happened
      final result = await sync.recordCourseSections(
        scope,
        [_section('B')],
        isCurrent: () => current,
      );
      expect(result.changed, isFalse);
      final snapshot = await cache.read(scope);
      final sections = decodeList<CourseSection>(
        snapshot.dataFor('courseSections')!['sections'],
        decodeCourseSection,
      )!;
      expect(sections.single.courseSectionId, 'A');
    });

    test('change detection records meaningful classic data changes only', () async {
      final scope = classicCacheAccountScope('alice');
      final first = await sync.recordCourseSections(scope, [_section('A')]);
      expect(first.changes.map((c) => c.resourceKey), ['courseSections']);

      final unchanged = await sync.recordCourseSections(scope, [_section('A')]);
      expect(unchanged.changes, isEmpty);

      final added = await sync.recordCourseSections(scope, [_section('A'), _section('B')]);
      expect(added.changes.single.description, contains('+1'));
    });
  });

  group('classic core sync through existing parsers', () {
    test('full classic scrape populates cache; failed refresh keeps it', () async {
      final scope = classicCacheAccountScope('alice');
      final fake = FakeClassicSource();
      fake.onGet(ClassicApi.portalPath, fixture('grades_portal.html'));
      fake.onGet(ClassicApi.coursesPath, fixture('turmas.html'));
      fake.onPost('/sigaa/portais/discente/turmas.jsf', _gradeCourseBase());
      fake.onPost('/sigaa/ava/index.jsf', fixture('grades.html'));
      final api = ClassicApi(fake);

      final result = await sync.refreshClassicCore(
        scope: scope,
        api: api,
        includeSummary: false,
        includeNews: false,
        includeActivities: false,
      );
      expect(result.skipped, isFalse);
      expect(result.status.phase, ClassicSyncPhase.success);
      expect(result.changedResources, contains('courseSections'));
      expect(result.changedResources, contains('grades'));

      final snapshot = await cache.read(scope);
      final sections = decodeList<CourseSection>(
        snapshot.dataFor('courseSections')!['sections'],
        decodeCourseSection,
      )!;
      final grades = decodeGradeEntries(snapshot.dataFor('grades'));
      expect(sections, isNotEmpty);
      expect(grades.keys.toSet(), sections.map((s) => s.courseSectionId).toSet());
      for (final section in sections) {
        expect(grades[section.courseSectionId]!.status, GradeEntryStatus.complete);
      }
      expect(snapshot.entry('grades')!.completeness, ClassicCacheCompleteness.complete);

      // Second sync fails at the transport: cached data survives.
      final failingFake = FakeClassicSource();
      final failingApi = ClassicApi(failingFake);
      final failed = await sync.refreshClassicCore(
        scope: scope,
        api: failingApi,
        includeSections: false,
        includeSummary: false,
        includeNews: false,
        includeActivities: false,
      );
      expect(failed.status.phase, isNot(ClassicSyncPhase.success));
      final afterFailure = await cache.read(scope);
      expect(
        decodeGradeEntries(afterFailure.dataFor('grades')).keys.toSet(),
        grades.keys.toSet(),
      );
    });

    test('operation lock skips background sync when a classic op is running', () async {
      final scope = classicCacheAccountScope('alice');
      final lock = await cache.tryAcquireOperationLock();
      expect(lock, isNotNull);
      try {
        final fake = FakeClassicSource();
        final api = ClassicApi(fake);
        final result = await sync.refreshClassicCore(
          scope: scope,
          api: api,
          waitForOperationLock: false,
        );
        expect(result.skipped, isTrue);
        expect(fake.log, isEmpty);
      } finally {
        await lock!.release();
      }
    });

    test('sync records auth-required without discarding cached data', () async {
      final scope = classicCacheAccountScope('alice');
      await sync.recordCourseSections(scope, [_section('A')]);
      final api = ClassicApi(_ExpiredClassicSource());
      final result = await sync.refreshClassicCore(
        scope: scope,
        api: api,
        includeGrades: false,
        includeSummary: false,
        includeNews: false,
        includeActivities: false,
      );
      expect(result.status.phase, ClassicSyncPhase.authRequired);
      final snapshot = await cache.read(scope);
      expect(snapshot.entry('courseSections')!.hasData, isTrue);
      expect(snapshot.entry('courseSections')!.lastOutcome, ClassicCacheOutcome.authRequired);
    });
  });

  group('grade provenance helpers', () {
    test('apiProvisional is never accepted as classic source', () {
      expect(GradeSource.sigaaClassic.name, isNot(GradeSource.apiProvisional.name));
      // The cache schema only accepts classicCacheSource; anything else is
      // dropped on decode.
      final entry = ClassicCacheEntry.fromJson({
        'resourceKey': 'grades',
        'source': 'restApi',
        'completeness': 'complete',
        'refreshRunning': false,
      });
      expect(entry, isNull);
    });
  });
}

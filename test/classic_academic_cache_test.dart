// Persistent classic academic cache: storage, codecs, provenance, locking and
// synchronization lifecycle. Offline only (fake classic HTML source).

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import 'package:spigaa/core/contracts/classic_source.dart';
import 'package:spigaa/core/models/classic.dart';
import 'package:spigaa/core/models/grade_subjects.dart';
import 'package:spigaa/core/models/grades.dart';
import 'package:spigaa/data/cache/academic_cache.dart';
import 'package:spigaa/data/classic/classic.dart';
import 'package:spigaa/domain/classic_sync_progress.dart';

import 'classic_fixtures.dart';

class _ExpiredClassicSource extends FakeClassicSource {
  @override
  Future<String> get(String path) async => throw const ClassicNeedsRelinkException();
}

String _gradeCourseBase() => fixture('course_base.html').replaceFirst(
  '/sigaa/ensino/turma/consultar_turma.jsf',
  '/sigaa/ava/index.jsf',
);

GradeComponent _grade(String description, {num? average}) => GradeComponent(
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
      // The failed write cleaned up its temp artifact; a real process crash
      // could still leave one behind, so reads must also ignore leftovers.
      final leftovers = await temp
          .list(recursive: true)
          .where((e) => e.path.contains('.tmp.'))
          .toList();
      expect(leftovers, isEmpty);
      final strayTmp = File(
        '${cache.snapshotFile(scope).path}.tmp.999.legacy',
      );
      await strayTmp.writeAsString('{"junk": true}');
      final withStray = await cache.read(scope);
      expect(withStray.revision, before.revision);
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
      final raw =
          jsonDecode(await cache.snapshotFile(scope).readAsString()) as Map<String, dynamic>;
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
      // Each worker returns its own events to the parent isolate; a list
      // captured by the closure would be copied per isolate and the parent
      // would observe nothing.
      Future<List<String>> worker(String name) => Isolate.run(() async {
        final events = <String>[];
        await CacheFileLock.exclusive(lockFile, () async {
          events.add('$name:start');
          await Future<void>.delayed(const Duration(milliseconds: 80));
          events.add('$name:end');
        });
        return events;
      });
      final events = [
        ...await worker('a'),
        ...await worker('b'),
      ];
      // Exactly four events must have crossed the isolate boundary before
      // their order is meaningful.
      expect(events, hasLength(4));
      // Each critical section is contiguous: no interleaving possible.
      final starts = events.where((event) => event.endsWith(':start')).toSet();
      expect(starts.length, 2);
      expect(events.take(2).first.split(':').first, events[1].split(':').first);
      expect(events.skip(2).first.split(':').first, events[3].split(':').first);
    });

    test('a competing isolate cannot reclaim a paused holder or release its successor', () async {
      final lockFile = File('${temp.path}/isolate.lock');
      final holder = (await CacheFileLock.tryExclusive(lockFile))!;
      // Simulate a paused heartbeat on a legacy marker.
      final marker = File('${lockFile.path}.marker');
      await marker.create();
      await marker.setLastModified(DateTime(2000));
      try {
        final entered = await Isolate.run(() async {
          final contender = await CacheFileLock.tryExclusive(lockFile);
          await contender?.release();
          return contender != null;
        });
        expect(entered, isFalse);
      } finally {
        await holder.release();
      }
      final successor = (await CacheFileLock.tryExclusive(lockFile))!;
      try {
        await holder.release();
        expect(await CacheFileLock.tryExclusive(lockFile), isNull);
      } finally {
        await successor.release();
      }
    });

    test('a live holder blocks acquisition only up to the deadline', () async {
      final lockFile = File('${temp.path}/deadline.lock');
      final holder = await CacheFileLock.tryExclusive(lockFile);
      expect(holder, isNotNull);
      final sw = Stopwatch()..start();
      await expectLater(
        CacheFileLock.exclusive(
          lockFile,
          () async {},
          timeout: const Duration(milliseconds: 200),
        ),
        throwsA(isA<CacheLockTimeoutException>()),
      );
      // Waiting for the live holder never exceeds the configured timeout.
      expect(sw.elapsedMilliseconds, lessThan(5000));
      await holder!.release();
      // After release the lock is acquirable again.
      final acquired = await CacheFileLock.exclusive(
        lockFile,
        () async => 'held',
        timeout: const Duration(milliseconds: 500),
      );
      expect(acquired, 'held');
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

    test('emits real typed progress stages with determinate grade counts', () async {
      final scope = classicCacheAccountScope('alice');
      final fake = FakeClassicSource();
      fake.onGet(ClassicApi.portalPath, fixture('portal.html'));
      fake.onGet(ClassicApi.coursesPath, fixture('turmas.html'));
      fake.onPost('/sigaa/portais/discente/turmas.jsf', _gradeCourseBase());
      fake.onPost('/sigaa/ava/index.jsf', fixture('grades.html'));
      final api = ClassicApi(fake);
      final progress = <ClassicSyncProgress>[];

      final result = await sync.refreshClassicCore(
        scope: scope,
        api: api,
        onProgress: progress.add,
      );
      expect(result.status.phase, ClassicSyncPhase.success);

      final stages = progress.map((p) => p.stage).toList();
      expect(stages.first, ClassicSyncProgressStage.preparing);
      expect(
        stages,
        containsAllInOrder([
          ClassicSyncProgressStage.loadingCourses,
          ClassicSyncProgressStage.loadingGrades,
          ClassicSyncProgressStage.loadingSummary,
          ClassicSyncProgressStage.loadingNews,
          ClassicSyncProgressStage.loadingActivities,
          ClassicSyncProgressStage.finalizing,
        ]),
      );
      final gradeProgress = progress
          .where((p) => p.stage == ClassicSyncProgressStage.loadingGrades)
          .toList();
      expect(gradeProgress.first.isDeterminate, isFalse);
      expect(gradeProgress.any((p) => p.isDeterminate), isTrue);
      final lastGrade = gradeProgress.lastWhere((p) => p.isDeterminate);
      expect(lastGrade.total, greaterThan(0));
      expect(lastGrade.completed, lastGrade.total);
      expect(lastGrade.fraction, 1.0);
      // Only grade progress can be determinate; all other stages are
      // indeterminate.
      expect(
        progress
            .where((p) => p.stage != ClassicSyncProgressStage.loadingGrades)
            .where((p) => p.isDeterminate),
        isEmpty,
      );
    });

    test('omits progress stages for skipped resources', () async {
      final scope = classicCacheAccountScope('alice');
      final fake = FakeClassicSource();
      fake.onGet(ClassicApi.portalPath, fixture('grades_portal.html'));
      fake.onGet(ClassicApi.coursesPath, fixture('turmas.html'));
      fake.onPost('/sigaa/portais/discente/turmas.jsf', _gradeCourseBase());
      fake.onPost('/sigaa/ava/index.jsf', fixture('grades.html'));
      final progress = <ClassicSyncProgress>[];

      await sync.refreshClassicCore(
        scope: scope,
        api: ClassicApi(fake),
        includeGrades: false,
        includeSummary: false,
        includeNews: false,
        includeActivities: false,
        onProgress: progress.add,
      );
      final stages = progress.map((p) => p.stage).toSet();
      expect(stages, {
        ClassicSyncProgressStage.preparing,
        ClassicSyncProgressStage.loadingCourses,
        ClassicSyncProgressStage.finalizing,
      });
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

  group('recovery and hardening', () {
    test('missing primary with a valid backup recovers from the backup', () async {
      final scope = classicCacheAccountScope('alice');
      await sync.recordCourseSections(scope, [_section('A')]);
      await sync.recordCourseSections(scope, [_section('A'), _section('B')]);
      // Second write kept the first primary as the backup; delete the primary
      // so only the backup remains.
      await cache.snapshotFile(scope).delete();
      expect(await cache.snapshotFile(scope).exists(), isFalse);

      final recovered = await cache.read(scope);
      final sections = decodeList<CourseSection>(
        recovered.dataFor('courseSections')!['sections'],
        decodeCourseSection,
      )!;
      expect(sections.map((s) => s.courseSectionId), ['A']);
      // The backup was rewritten into the primary.
      expect(await cache.snapshotFile(scope).exists(), isTrue);
    });

    test('valid JSON with wrong-typed metadata recovers from the backup', () async {
      final scope = classicCacheAccountScope('alice');
      await sync.recordCourseSections(scope, [_section('A')]);
      await sync.recordCourseSections(scope, [_section('A'), _section('B')]);
      // Syntactically valid JSON whose metadata has the wrong type.
      final raw = jsonDecode(
        await cache.snapshotFile(scope).readAsString(),
      ) as Map<String, dynamic>;
      raw['revision'] = 'not-an-int';
      await cache.snapshotFile(scope).writeAsString(jsonEncode(raw));

      final recovered = await cache.read(scope);
      final sections = decodeList<CourseSection>(
        recovered.dataFor('courseSections')!['sections'],
        decodeCourseSection,
      )!;
      expect(sections.map((s) => s.courseSectionId), ['A']);
    });

    test('valid JSON with a wrong-typed savedAt recovers from the backup', () async {
      final scope = classicCacheAccountScope('alice');
      await sync.recordCourseSections(scope, [_section('A')]);
      await sync.recordCourseSections(scope, [_section('A'), _section('B')]);
      final raw = jsonDecode(
        await cache.snapshotFile(scope).readAsString(),
      ) as Map<String, dynamic>;
      raw['savedAt'] = 12345;
      await cache.snapshotFile(scope).writeAsString(jsonEncode(raw));

      final recovered = await cache.read(scope);
      final sections = decodeList<CourseSection>(
        recovered.dataFor('courseSections')!['sections'],
        decodeCourseSection,
      )!;
      expect(sections.map((s) => s.courseSectionId), ['A']);
    });

    test('wrong-typed optional fields reject the entry without crashing', () {
      expect(
        decodeCourseSection({
          'courseSectionId': 'A',
          'name': 'Math',
          'location': 42,
        }),
        isNull,
      );
      expect(
        decodeCourseSection({
          'courseSectionId': 'A',
          'name': 'Math',
          'scheduleText': <String>[],
        }),
        isNull,
      );
      expect(
        decodeCourseSection({'courseSectionId': 'A', 'name': 'Math', 'location': 'C104'}),
        isNotNull,
      );
      expect(
        decodeAcademicSummary({
          'indices': [
            {'acronym': 'IRA', 'title': 'Coeficiente', 'value': '8.0'},
          ],
          'integralization': {'percentComplete': 'high'},
        }),
        isNull,
      );
      expect(
        decodeAcademicSummary({
          'indices': [
            {'acronym': 'IRA', 'title': 'Coeficiente', 'value': '8.0'},
          ],
          'integralization': {'percentComplete': 42.5, 'percentText': '40%'},
        })!.integralization!.percentComplete,
        42.5,
      );
      expect(
        decodeActivity({
          'courseName': 'Math',
          'type': 'Prova',
          'title': 'P1',
          'dateText': '01/06',
          'date': 12345,
        }),
        isNull,
      );
      expect(
        decodeTask({
          'title': 'T1',
          'description': 'd',
          'dateText': '01/06',
          'status': 'open',
          'start': <String, dynamic>{},
        }),
        isNull,
      );
      expect(
        decodeLesson({'title': 'L', 'content': 'c', 'start': 1.5}),
        isNull,
      );
      expect(
        decodeParticipant({'name': 'T', 'role': 'teacher', 'education': 7}),
        isNull,
      );
    });

    test('decodeList rejects invalid items individually and keeps valid ones', () {
      final decoded = decodeList<CourseSection>([
        {'courseSectionId': 'A', 'name': 'Math'},
        'not-a-map',
        {'courseSectionId': 'B', 'name': 'Physics'},
      ], decodeCourseSection);
      expect(decoded, isNotNull);
      expect(decoded!.map((s) => s.courseSectionId), ['A', 'B']);
    });

    test('decodeGradeEntries skips entries whose key disagrees with id', () {
      final entry = CachedGradeEntry(
        courseSectionId: 'B',
        description: 'Physics',
        status: GradeEntryStatus.complete,
        scrapedAt: now,
        componentJson: encodeGradeComponent(_grade('Physics')),
      ).toJson();
      expect(decodeGradeEntries({'A': entry}), isEmpty);
      final matching = decodeGradeEntries({'B': entry});
      expect(matching.keys, ['B']);
      expect(matching['B']!.description, 'Physics');
    });

    test('deletion fails explicitly when verification cannot enumerate', () async {
      final scope = classicCacheAccountScope('alice');
      await sync.recordCourseSections(scope, [_section('A')]);
      final dir = cache.accountDirectory(scope);
      // Without search-and-read the required files are deletable but the
      // directory cannot be enumerated for verification.
      Process.runSync('chmod', ['0300', dir.path]);
      try {
        // Required data remains (or verification could not finish): the
        // structured deletion exception reports the remaining paths and keeps
        // the original enumeration failure as its cause.
        await expectLater(
          cache.deleteAccount(scope),
          throwsA(
            isA<CacheDeletionException>()
                .having((e) => e.scope, 'scope', scope)
                .having((e) => e.remainingPaths, 'remaining', isNotEmpty)
                .having(
                  (e) => e.cause,
                  'cause',
                  isA<PathAccessException>(),
                ),
          ),
        );
      } finally {
        Process.runSync('chmod', ['0700', dir.path]);
      }
      // The deletion attempted the required files even though it failed.
      expect(await cache.snapshotFile(scope).exists(), isFalse);
      expect(await cache.backupFile(scope).exists(), isFalse);
    });
  });

  group('sync freshness and grade bookkeeping', () {
    test('re-scraping identical grades updates scrapedAt without reporting a change', () async {
      var current = DateTime.utc(2026, 5, 1, 12);
      final movingSync = ClassicAcademicSyncService(
        cache: cache,
        clock: () => current,
      );
      final scope = classicCacheAccountScope('alice');
      await movingSync.recordCourseSections(scope, [_section('A')]);
      final first = await movingSync.recordGradeSuccess(
        scope,
        courseSectionId: 'A',
        description: 'Math',
        component: _grade('Math'),
      );
      expect(first.changes.map((c) => c.resourceKey), ['grades']);

      current = current.add(const Duration(hours: 1));
      final second = await movingSync.recordGradeSuccess(
        scope,
        courseSectionId: 'A',
        description: 'Math',
        component: _grade('Math'),
      );
      // Timestamp-only differences must not report a grade change…
      expect(second.changes, isEmpty);
      // …but scrapedAt must still advance.
      final snapshot = await cache.read(scope);
      final entry = decodeGradeEntries(snapshot.dataFor('grades'))['A']!;
      expect(entry.scrapedAt, current);

      // A real content change is still reported.
      current = current.add(const Duration(hours: 1));
      final changed = await movingSync.recordGradeSuccess(
        scope,
        courseSectionId: 'A',
        description: 'Math',
        component: _grade('Math', average: 9),
      );
      expect(changed.changes.map((c) => c.resourceKey), ['grades']);
    });

    test('freshness TTL is 30 minutes', () {
      expect(
        ClassicAcademicSyncService(cache: cache).freshnessTtl,
        const Duration(minutes: 30),
      );
    });

    test('grade-specific freshness is separate from account-level freshness', () async {
      var current = DateTime.utc(2026, 5, 1, 12);
      final movingSync = ClassicAcademicSyncService(
        cache: cache,
        clock: () => current,
      );
      final scope = classicCacheAccountScope('alice');
      // A complete grade pass at T.
      await movingSync.recordCourseSections(scope, [_section('A')]);
      await movingSync.recordGradeSuccess(
        scope,
        courseSectionId: 'A',
        description: 'Math',
        component: _grade('Math'),
      );
      await movingSync.finishGradesRefresh(scope, succeededAll: true);

      // A news refresh 35 minutes later, then read the status five minutes
      // after that: the account last-sync (news, 5m ago) is fresh while the
      // grade pass (40m ago) is stale on its own clock under the 30m TTL.
      current = current.add(const Duration(minutes: 35));
      await movingSync.recordResource<List<PortalNews>>(
        scope,
        resource: ClassicCacheResource.portalNews,
        fetch: () async => [PortalNews(id: '1', title: 'News', description: 'Body')],
        encode: (items) => {
          'items': [for (final item in items) encodePortalNews(item)],
        },
        itemCount: (items) => items.length,
      );
      current = current.add(const Duration(minutes: 5));

      final status = movingSync.statusFromSnapshot(await cache.read(scope));
      // Account-level last-sync is fresh…
      expect(status.stale, isFalse);
      // …but the grade pass is 40m old and must trigger SWR on its own clock.
      expect(status.gradesStale, isTrue);
    });

    test('abandoned refresh markers recover only after the lease expires', () async {
      var current = DateTime.utc(2026, 5, 1, 12);
      final movingSync = ClassicAcademicSyncService(
        cache: cache,
        clock: () => current,
      );
      final scope = classicCacheAccountScope('alice');
      await movingSync.markGradesRefreshStarted(scope);

      // Within the lease the marker is live and recovery is a no-op.
      current = current.add(const Duration(minutes: 10));
      final liveStatus = movingSync.statusFromSnapshot(await cache.read(scope));
      expect(liveStatus.refreshRunning, isTrue);
      await movingSync.recoverAbandonedGradesRefresh(scope);
      expect(
        (await cache.read(scope)).entry('grades')!.refreshRunning,
        isTrue,
      );

      // Past the lease the marker reads as not running…
      current = current.add(ClassicAcademicSyncService.refreshLease);
      final expiredStatus = movingSync.statusFromSnapshot(await cache.read(scope));
      expect(expiredStatus.refreshRunning, isFalse);
      // …and recovery clears the persisted flag without touching active ones.
      await movingSync.recoverAbandonedGradesRefresh(scope);
      expect(
        (await cache.read(scope)).entry('grades')!.refreshRunning,
        isFalse,
      );
    });

    test('expired grade pass marker does not count as a live pass', () async {
      var current = DateTime.utc(2026, 5, 1, 12);
      final movingSync = ClassicAcademicSyncService(
        cache: cache,
        clock: () => current,
      );
      final scope = classicCacheAccountScope('alice');
      await movingSync.markGradesRefreshStarted(scope);

      current = current.add(
        ClassicAcademicSyncService.refreshLease + const Duration(minutes: 1),
      );
      await movingSync.markGradesRefreshStarted(scope);
      await movingSync.finishGradesRefresh(scope, succeededAll: true);

      final entry = (await cache.read(scope)).entry('grades')!;
      expect(entry.refreshRunning, isFalse);
      expect(entry.refreshPasses, 0);
      expect(entry.refreshStartedAt, isNull);
      expect(entry.completeness, ClassicCacheCompleteness.complete);
    });

    test('summary-only failed snapshot reports failed status', () {
      final failedAt = DateTime.utc(2026, 5, 1, 13);
      final snapshot = ClassicCacheSnapshot(
        schemaVersion: classicCacheSchemaVersion,
        accountScope: classicCacheAccountScope('alice'),
        revision: 1,
        savedAt: failedAt,
        entries: {
          classicCacheSummaryKey: ClassicCacheEntry(
            resourceKey: classicCacheSummaryKey,
            courseSectionId: null,
            source: classicCacheSource,
            lastAttemptAt: failedAt,
            lastSuccessAt: now,
            lastOutcome: ClassicCacheOutcome.failed,
            completeness: ClassicCacheCompleteness.partial,
            refreshRunning: false,
            lastErrorKind: 'timeout',
            data: const {
              'failedResources': ['portalNews'],
            },
          ),
        },
        recentChanges: const [],
      );
      final status = sync.statusFromSnapshot(snapshot);
      expect(status.phase, ClassicSyncPhase.failed);
      expect(status.lastOutcome, ClassicCacheOutcome.failed);
    });

    test(
      'failed failure-metadata write stays failed until a later resource refresh resolves it',
      () async {
        var current = DateTime.utc(2026, 5, 1, 12);
        final failingCache = _FailNextMutateCache(
          rootDirectory: temp,
          clock: () => current,
        );
        final movingSync = ClassicAcademicSyncService(
          cache: failingCache,
          clock: () => current,
        );
        final scope = classicCacheAccountScope('alice');
        await movingSync.recordResource<List<PortalNews>>(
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

        current = current.add(const Duration(hours: 1));
        failingCache.failNextMutate = true;
        final failed = await movingSync.refreshClassicCore(
          scope: scope,
          api: ClassicApi(FakeClassicSource()),
          includeSections: false,
          includeGrades: false,
          includeSummary: false,
          includeNews: true,
          includeActivities: false,
        );
        expect(failed.skipped, isFalse);
        expect(failed.status.phase, ClassicSyncPhase.failed);
        expect(failed.status.lastOutcome, ClassicCacheOutcome.failed);
        final failedSnapshot = await failingCache.read(scope);
        expect(
          failedSnapshot.entry(classicCacheSummaryKey)!.data!['failedResources'],
          contains('portalNews'),
        );

        // A later direct refresh of the failed resource resolves the summary.
        current = current.add(const Duration(hours: 1));
        await movingSync.recordResource<List<PortalNews>>(
          scope,
          resource: ClassicCacheResource.portalNews,
          fetch: () async => [
            PortalNews(id: '2', title: 'Recovered', description: 'Body'),
          ],
          encode: (items) => {
            'items': [for (final item in items) encodePortalNews(item)],
          },
          itemCount: (items) => items.length,
        );
        final recovered = movingSync.statusFromSnapshot(
          await failingCache.read(scope),
        );
        expect(recovered.phase, ClassicSyncPhase.success);
        expect(recovered.lastOutcome, ClassicCacheOutcome.success);
        expect(recovered.errorKind, isNull);
      },
    );

    test('a failed subject write settles the pass without losing successful writes', () async {
      final scope = classicCacheAccountScope('alice');
      // Injected storage seam: the cache behaves normally except that the
      // second subject write (mutate call 3: start, A, B) fails.
      final poisonCache = _PartiallyFailingCache(rootDirectory: temp, clock: () => now);
      final poisonSync = ClassicAcademicSyncService(cache: poisonCache, clock: () => now);
      final source = TwoSectionGradeSource();
      final api = ClassicApi(source);

      final result = await poisonSync.refreshClassicCore(
        scope: scope,
        api: api,
        includeSections: false,
        includeSummary: false,
        includeNews: false,
        includeActivities: false,
      );

      // The run settled instead of escaping the write failure.
      expect(result.skipped, isFalse);
      final snapshot = await cache.read(scope);
      final gradesEntry = snapshot.entry('grades')!;
      // The running marker was cleared and the complete-pass timestamp did
      // not advance.
      expect(gradesEntry.refreshRunning, isFalse);
      expect(gradesEntry.refreshStartedAt, isNull);
      expect(gradesEntry.lastSuccessAt, isNull);
      expect(gradesEntry.lastOutcome, ClassicCacheOutcome.partial);
      // The write that succeeded before the failure is preserved.
      final subjects = decodeGradeEntries(gradesEntry.data);
      expect(subjects.containsKey(TwoSectionGradeSource.sectionA), isTrue);
      expect(subjects.containsKey(TwoSectionGradeSource.sectionB), isFalse);
      // Only the subject whose write succeeded is authorized for publication.
      expect(
        result.validatedGradeSubjectIds,
        contains(TwoSectionGradeSource.sectionA),
      );
      expect(
        result.validatedGradeSubjectIds,
        isNot(contains(TwoSectionGradeSource.sectionB)),
      );
      expect(poisonCache.calls, greaterThanOrEqualTo(4));
    });

    test('sessionExpired subject failure is reported as authRequired', () async {
      final scope = classicCacheAccountScope('alice');
      final source = TwoSectionGradeSource(
        failingSubjects: {TwoSectionGradeSource.sectionB},
        maxFailuresBySubject: {TwoSectionGradeSource.sectionB: 1},
      );
      final api = ClassicApi(source);

      final result = await sync.refreshClassicCore(
        scope: scope,
        api: api,
        includeSections: false,
        includeSummary: false,
        includeNews: false,
        includeActivities: false,
      );

      // The session-expired subject propagates as authRequired (not as an
      // ordinary partial timeout result).
      expect(result.status.phase, ClassicSyncPhase.authRequired);
      final snapshot = await cache.read(scope);
      expect(snapshot.entry('grades')!.lastOutcome, ClassicCacheOutcome.authRequired);
      // The subject that succeeded before the expiry is preserved.
      expect(
        decodeGradeEntries(snapshot.dataFor('grades')).keys,
        contains(TwoSectionGradeSource.sectionA),
      );
    });

    test('busy non-waiting sync skips without touching the account cache', () async {
      final scope = classicCacheAccountScope('alice');
      final operationLock = await cache.tryAcquireOperationLock();
      final accountLock = await CacheFileLock.tryExclusive(cache.accountLockFile(scope));
      try {
        final sw = Stopwatch()..start();
        final result = await sync.refreshClassicCore(
          scope: scope,
          api: ClassicApi(FakeClassicSource()),
          waitForOperationLock: false,
        );
        // While both the operation and account locks are held, the busy path
        // must return skipped without reading the account cache (which would
        // block on the account lock until its timeout).
        expect(result.skipped, isTrue);
        expect(sw.elapsed, lessThan(const Duration(seconds: 5)));
        expect(result.status.hasCachedData, isFalse);
      } finally {
        await accountLock?.release();
        await operationLock!.release();
      }
    });

    test('a session that goes stale after the last fetch returns the skipped result', () async {
      final scope = classicCacheAccountScope('alice');
      var current = true;
      var portalReads = 0;
      final flipSource = FakeClassicSource();
      flipSource.onGet(ClassicApi.portalPath, fixture('grades_portal.html'));
      final flipping = _FlipsCurrentOnSecondPortalRead(
        flipSource,
        () => current = false,
        () => portalReads++,
      );
      final api = ClassicApi(flipping);

      final result = await sync.refreshClassicCore(
        scope: scope,
        api: api,
        includeSections: false,
        includeGrades: false,
        includeSummary: false,
        includeNews: true,
        includeActivities: true,
        isCurrent: () => current,
      );

      // The session went stale during the last resource fetch: the run must
      // return the established skipped result instead of a normal one.
      expect(portalReads, 2);
      expect(result.skipped, isTrue);
    });

    test('overlapping grade passes keep the marker until all finish', () async {
      final scope = classicCacheAccountScope('alice');
      await sync.markGradesRefreshStarted(scope);
      await sync.markGradesRefreshStarted(scope);
      await sync.finishGradesRefresh(
        scope,
        succeededAll: false,
        errorKind: 'timeout',
      );
      var entry = (await cache.read(scope)).entry('grades')!;
      expect(entry.refreshRunning, isTrue);
      expect(entry.refreshPasses, 1);

      await sync.finishGradesRefresh(scope, succeededAll: true);
      entry = (await cache.read(scope)).entry('grades')!;
      expect(entry.refreshRunning, isFalse);
      expect(entry.refreshPasses, 0);
      expect(entry.completeness, ClassicCacheCompleteness.complete);
    });

    test('a run where no requested work succeeds reports failed', () async {
      final scope = classicCacheAccountScope('alice');
      final source = TwoSectionGradeSource(
        failingSubjects: {
          TwoSectionGradeSource.sectionA,
          TwoSectionGradeSource.sectionB,
        },
        maxFailuresBySubject: {
          TwoSectionGradeSource.sectionA: 5,
          TwoSectionGradeSource.sectionB: 5,
        },
        failure: const ClassicTimeoutException(),
      );
      final result = await sync.refreshClassicCore(
        scope: scope,
        api: ClassicApi(source),
        includeSections: false,
        includeSummary: false,
        includeNews: false,
        includeActivities: false,
      );
      expect(result.status.phase, ClassicSyncPhase.failed);
      expect(result.status.lastOutcome, ClassicCacheOutcome.failed);
      final snapshot = await cache.read(scope);
      expect(
        snapshot.entry('syncSummary')!.lastOutcome,
        ClassicCacheOutcome.failed,
      );
      expect(snapshot.entry('grades')!.lastOutcome, ClassicCacheOutcome.failed);
    });

    test('a recovered resource is not masked by the historical summary', () async {
      final scope = classicCacheAccountScope('alice');
      final failed = await sync.refreshClassicCore(
        scope: scope,
        api: ClassicApi(FakeClassicSource()),
        includeSections: false,
        includeGrades: false,
        includeSummary: false,
        includeNews: true,
        includeActivities: false,
      );
      expect(failed.status.phase, ClassicSyncPhase.failed);
      expect(
        (await cache.read(scope)).entry('syncSummary')!.lastOutcome,
        ClassicCacheOutcome.failed,
      );

      await sync.recordResource<List<PortalNews>>(
        scope,
        resource: ClassicCacheResource.portalNews,
        fetch: () async => [
          PortalNews(id: '1', title: 'Recovered', description: 'Body'),
        ],
        encode: (items) => {
          'items': [for (final item in items) encodePortalNews(item)],
        },
        itemCount: (items) => items.length,
      );

      final status = sync.statusFromSnapshot(await cache.read(scope));
      expect(status.phase, ClassicSyncPhase.success);
      expect(status.lastOutcome, ClassicCacheOutcome.success);
      expect(status.errorKind, isNull);
    });

    test('grades-only refresh prunes archived subjects without a cached roster', () async {
      final scope = classicCacheAccountScope('alice');
      await sync.recordGradeEmpty(scope, courseSectionId: 'archived', description: 'Old');
      final result = await sync.refreshClassicCore(
        scope: scope,
        api: ClassicApi(TwoSectionGradeSource()),
        includeSections: false,
        includeSummary: false,
        includeNews: false,
        includeActivities: false,
      );
      expect(result.status.phase, ClassicSyncPhase.success);
      final snapshot = await cache.read(scope);
      expect(snapshot.dataFor('courseSections'), isNull);
      expect(decodeGradeEntries(snapshot.dataFor('grades')).keys, unorderedEquals([
        TwoSectionGradeSource.sectionA,
        TwoSectionGradeSource.sectionB,
      ]));
    });

    test('empty roster pass releases ownership with a malformed cached grade', () async {
      final scope = classicCacheAccountScope('alice');
      const sectionId = 'synthetic-section';
      await sync.recordGradeEmpty(scope, courseSectionId: sectionId, description: 'Synthetic');
      await cache.mutate(scope, (current) {
        final grades = current.entry('grades')!;
        return ClassicCacheUpdate(
          entries: {
            ...current.entries,
            'grades': grades.copyWith(
              data: {
                sectionId: {
                  ...(grades.data![sectionId] as Map<String, dynamic>),
                  'scrapedAt': 123,
                },
              },
            ),
          },
        );
      });
      expect((await cache.read(scope)).dataFor('grades'), contains(sectionId));

      const passId = 'empty-roster';
      await sync.markGradesRefreshStarted(scope, passId: passId);
      await sync.finishGradesRefresh(
        scope,
        passId: passId,
        succeededAll: true,
        currentSectionIds: const {},
        anySucceeded: false,
      );

      final grades = (await cache.read(scope)).entry('grades')!;
      expect(grades.refreshRunning, isFalse);
      expect(grades.refreshPassIds, isEmpty);
      expect(grades.lastOutcome, ClassicCacheOutcome.success);
      expect(grades.lastSuccessAt, now);
      expect(grades.data, isEmpty);
    });

    test('complete pass reconciles cached grades against the current roster', () async {
      final scope = classicCacheAccountScope('alice');
      // A subject that is NOT part of the authoritative roster.
      await sync.recordCourseSections(scope, [
        _section(TwoSectionGradeSource.sectionA),
        _section(TwoSectionGradeSource.sectionB),
      ]);
      await sync.recordGradeSuccess(
        scope,
        courseSectionId: 'ghost-section-not-in-roster',
        description: 'Stale Course',
        component: _grade('Stale Course'),
      );
      await sync.finishGradesRefresh(scope, succeededAll: true);
      expect(
        decodeGradeEntries((await cache.read(scope)).dataFor('grades')).keys,
        contains('ghost-section-not-in-roster'),
      );

      final source = TwoSectionGradeSource();
      final result = await sync.refreshClassicCore(
        scope: scope,
        api: ClassicApi(source),
        includeSummary: false,
        includeNews: false,
        includeActivities: false,
      );
      expect(result.status.phase, ClassicSyncPhase.success);

      final snapshot = await cache.read(scope);
      final roster = decodeList<CourseSection>(
        snapshot.dataFor('courseSections')!['sections'],
        decodeCourseSection,
      )!.map((section) => section.courseSectionId).toSet();
      final subjects = decodeGradeEntries(snapshot.dataFor('grades'));
      // Roster membership, not grade reports, decides what stays cached.
      expect(subjects.keys.toSet().difference(roster), isEmpty);
      expect(subjects, isNotEmpty);
    });

    test(
      'a run where no requested work succeeds stays failed despite older cached success',
      () async {
        final scope = classicCacheAccountScope('alice');
        // A resource that succeeded earlier in the same snapshot set.
        await sync.recordResource<List<PortalNews>>(
          scope,
          resource: ClassicCacheResource.portalNews,
          fetch: () async => [
            PortalNews(id: '1', title: 'Fresh', description: 'Body'),
          ],
          encode: (items) => {
            'items': [for (final item in items) encodePortalNews(item)],
          },
          itemCount: (items) => items.length,
        );
        // Then a grades-only run where every requested subject fails.
        final source = TwoSectionGradeSource(
          failingSubjects: {
            TwoSectionGradeSource.sectionA,
            TwoSectionGradeSource.sectionB,
          },
          maxFailuresBySubject: {
            TwoSectionGradeSource.sectionA: 5,
            TwoSectionGradeSource.sectionB: 5,
          },
          failure: const ClassicTimeoutException(),
        );
        final result = await sync.refreshClassicCore(
          scope: scope,
          api: ClassicApi(source),
          includeSections: false,
          includeSummary: false,
          includeNews: false,
          includeActivities: false,
        );

        // The failing run itself requested only grades, so its summary is
        // failed; the snapshot overall still holds healthy news data, but the
        // current run's failure is not masked into success.
        expect(
          (await cache.read(scope)).entry('syncSummary')!.lastOutcome,
          ClassicCacheOutcome.failed,
        );
        expect(result.status.hasCachedData, isTrue);
        expect(result.status.phase, ClassicSyncPhase.failed);
        final entryOutcomes = (await cache.read(scope)).entries.values
            .where((entry) => entry.resourceKey != 'syncSummary')
            .map((entry) => entry.lastOutcome)
            .toSet();
        expect(entryOutcomes, contains(ClassicCacheOutcome.failed));
        expect(entryOutcomes, contains(ClassicCacheOutcome.success));
      },
    );

    test('status derivation: mixed entries with a partial run summary are partial', () {
      final t1 = DateTime.utc(2026, 5, 1, 12);
      final t2 = DateTime.utc(2026, 5, 1, 13);
      final t3 = DateTime.utc(2026, 5, 1, 14);
      ClassicCacheEntry entry(
        String key,
        ClassicCacheOutcome outcome,
        DateTime attempt,
      ) => ClassicCacheEntry(
        resourceKey: key,
        courseSectionId: null,
        source: classicCacheSource,
        lastAttemptAt: attempt,
        lastSuccessAt: outcome == ClassicCacheOutcome.success ? attempt : null,
        lastOutcome: outcome,
        completeness: outcome == ClassicCacheOutcome.success
            ? ClassicCacheCompleteness.complete
            : ClassicCacheCompleteness.partial,
        refreshRunning: false,
      );

      // One run failed news while sections succeeded: mixed → partial.
      final mixed = ClassicCacheSnapshot(
        schemaVersion: classicCacheSchemaVersion,
        accountScope: classicCacheAccountScope('alice'),
        revision: 1,
        savedAt: t3,
        entries: {
          'courseSections': entry('courseSections', ClassicCacheOutcome.success, t1),
          'portalNews': entry('portalNews', ClassicCacheOutcome.failed, t2),
          classicCacheSummaryKey: ClassicCacheEntry(
            resourceKey: classicCacheSummaryKey,
            courseSectionId: null,
            source: classicCacheSource,
            lastAttemptAt: t3,
            lastSuccessAt: null,
            lastOutcome: ClassicCacheOutcome.partial,
            completeness: ClassicCacheCompleteness.partial,
            refreshRunning: false,
            data: const {
              'failedResources': ['portalNews'],
            },
          ),
        },
        recentChanges: const [],
      );
      final mixedStatus = sync.statusFromSnapshot(mixed);
      expect(mixedStatus.phase, ClassicSyncPhase.partial);
      expect(mixedStatus.lastOutcome, ClassicCacheOutcome.partial);

      final t4 = t3.add(const Duration(minutes: 1));
      final laterGradeFailure = ClassicCacheSnapshot(
        schemaVersion: classicCacheSchemaVersion,
        accountScope: mixed.accountScope,
        revision: mixed.revision + 1,
        savedAt: t4,
        entries: {
          ...mixed.entries,
          'grades': entry('grades', ClassicCacheOutcome.failed, t4),
        },
        recentChanges: const [],
      );
      final laterStatus = sync.statusFromSnapshot(laterGradeFailure);
      expect(laterStatus.phase, ClassicSyncPhase.failed);
      expect(laterStatus.lastOutcome, ClassicCacheOutcome.failed);

      // A run where nothing requested succeeded stays failed even with older
      // successful cached entries.
      final allFailed = ClassicCacheSnapshot(
        schemaVersion: classicCacheSchemaVersion,
        accountScope: classicCacheAccountScope('alice'),
        revision: 2,
        savedAt: t3,
        entries: {
          'courseSections': entry('courseSections', ClassicCacheOutcome.success, t1),
          'grades': entry('grades', ClassicCacheOutcome.failed, t2),
          classicCacheSummaryKey: ClassicCacheEntry(
            resourceKey: classicCacheSummaryKey,
            courseSectionId: null,
            source: classicCacheSource,
            lastAttemptAt: t3,
            lastSuccessAt: null,
            lastOutcome: ClassicCacheOutcome.failed,
            completeness: ClassicCacheCompleteness.partial,
            refreshRunning: false,
            data: const {
              'failedResources': ['grades'],
            },
          ),
        },
        recentChanges: const [],
      );
      final failedStatus = sync.statusFromSnapshot(allFailed);
      expect(failedStatus.phase, ClassicSyncPhase.failed);
      expect(failedStatus.lastOutcome, ClassicCacheOutcome.failed);

      // Part of the failed run's resources recovered afterwards: mixed →
      // partial, not failed.
      final partlyRecovered = ClassicCacheSnapshot(
        schemaVersion: classicCacheSchemaVersion,
        accountScope: classicCacheAccountScope('alice'),
        revision: 3,
        savedAt: t3,
        entries: {
          'portalNews': entry('portalNews', ClassicCacheOutcome.success, t3),
          'activities': entry('activities', ClassicCacheOutcome.failed, t3),
          classicCacheSummaryKey: ClassicCacheEntry(
            resourceKey: classicCacheSummaryKey,
            courseSectionId: null,
            source: classicCacheSource,
            lastAttemptAt: t2,
            lastSuccessAt: null,
            lastOutcome: ClassicCacheOutcome.failed,
            completeness: ClassicCacheCompleteness.partial,
            refreshRunning: false,
            data: const {
              'failedResources': ['portalNews', 'activities'],
            },
          ),
        },
        recentChanges: const [],
      );
      final recoveredStatus = sync.statusFromSnapshot(partlyRecovered);
      expect(recoveredStatus.phase, ClassicSyncPhase.partial);
      expect(recoveredStatus.lastOutcome, ClassicCacheOutcome.partial);
    });

    test('a superseded pass finishing late releases only its own marker', () async {
      final scope = classicCacheAccountScope('alice');
      final passA = sync.createGradesRefreshPassId();
      await sync.markGradesRefreshStarted(scope, passId: passA);
      final passB = sync.createGradesRefreshPassId();
      await sync.markGradesRefreshStarted(scope, passId: passB);

      final runningStatus = sync.statusFromSnapshot(await cache.read(scope));
      expect(runningStatus.refreshRunning, isTrue);

      // A finishes first while B is the newest pass: A must release only its
      // own ownership and must not settle the outcome over B's in-flight pass.
      await sync.finishGradesRefresh(scope, passId: passA, succeededAll: true);
      var entry = (await cache.read(scope)).entry('grades')!;
      expect(entry.refreshRunning, isTrue);
      expect(entry.refreshPasses, 1);
      expect(entry.lastOutcome, isNull);
      expect(entry.lastSuccessAt, isNull);

      // B settles the resource and clears the marker.
      await sync.finishGradesRefresh(
        scope,
        passId: passB,
        succeededAll: false,
        errorKind: 'timeout',
      );
      entry = (await cache.read(scope)).entry('grades')!;
      expect(entry.refreshRunning, isFalse);
      expect(entry.refreshPasses, 0);
      expect(entry.refreshPassIds, isEmpty);
      expect(entry.lastOutcome, ClassicCacheOutcome.failed);
    });

    test('a non-current pass releases its marker and settles nothing', () async {
      final scope = classicCacheAccountScope('alice');
      var current = true;
      bool isCurrent() => current;
      final passA = sync.createGradesRefreshPassId();
      await sync.markGradesRefreshStarted(scope, passId: passA, isCurrent: isCurrent);

      // The session supersedes the pass mid-flight; its completion must not
      // write a stale outcome, only release its own ownership.
      current = false;
      await sync.finishGradesRefresh(
        scope,
        passId: passA,
        succeededAll: true,
        isCurrent: isCurrent,
      );

      final entry = (await cache.read(scope)).entry('grades')!;
      expect(entry.refreshRunning, isFalse);
      expect(entry.refreshPasses, 0);
      expect(entry.lastOutcome, isNull);
      expect(entry.lastSuccessAt, isNull);
      expect(entry.data, isNull);
    });

    test('a late duplicate completion cannot settle or resurrect anything', () async {
      final scope = classicCacheAccountScope('alice');
      final passA = sync.createGradesRefreshPassId();
      await sync.markGradesRefreshStarted(scope, passId: passA);
      final passB = sync.createGradesRefreshPassId();
      await sync.markGradesRefreshStarted(scope, passId: passB);

      // A (superseded) releases; B settles the resource.
      await sync.finishGradesRefresh(scope, passId: passA, succeededAll: false);
      await sync.finishGradesRefresh(scope, passId: passB, succeededAll: true);
      final settled = (await cache.read(scope)).entry('grades')!;
      expect(settled.refreshRunning, isFalse);
      expect(settled.lastOutcome, ClassicCacheOutcome.success);

      // A duplicate late completion of the already-released pass is a no-op:
      // it must not clear another pass's state or rewrite the outcome.
      await sync.finishGradesRefresh(scope, passId: passA, succeededAll: true);
      final entry = (await cache.read(scope)).entry('grades')!;
      expect(entry.refreshRunning, isFalse);
      expect(entry.refreshPasses, 0);
      expect(entry.lastOutcome, ClassicCacheOutcome.success);
      expect(entry.lastSuccessAt, settled.lastSuccessAt);
    });
  });
}

/// Delegates to [inner] but flips [onSecondPortalRead] after the second read
/// of the portal path, simulating a session that expires mid-run.
class _FlipsCurrentOnSecondPortalRead implements ClassicHtmlSource {
  _FlipsCurrentOnSecondPortalRead(this._inner, this._flip, this._countReads);

  final FakeClassicSource _inner;
  final void Function() _flip;
  final void Function() _countReads;
  int _portalReads = 0;

  @override
  Future<String> get(String path) async {
    if (path == ClassicApi.portalPath) {
      _portalReads++;
      _countReads();
      if (_portalReads == 2) _flip();
    }
    return _inner.get(path);
  }

  @override
  Future<Uint8List> getBytes(Uri url) => _inner.getBytes(url);

  @override
  Future<String> post(Uri action, Map<String, String> fields) => _inner.post(action, fields);

  @override
  Future<String> postFields(Uri action, List<MapEntry<String, String>> fields) =>
      _inner.postFields(action, fields);

  @override
  Future<Uint8List> postBytes(Uri action, Map<String, String> fields) =>
      _inner.postBytes(action, fields);

  @override
  Future<String> postMultipart(
    Uri action,
    Map<String, String> fields, {
    required String fileField,
    required String fileName,
    required Uint8List fileBytes,
  }) => _inner.postMultipart(
    action,
    fields,
    fileField: fileField,
    fileName: fileName,
    fileBytes: fileBytes,
  );

  @override
  void invalidateCache(String path) => _inner.invalidateCache(path);
}

/// Storage seam that fails exactly one `mutate` call (the second subject
/// write: start=1, A=2, B=3), to reproduce a grade write failing while the
/// other subject's write succeeds.
class _PartiallyFailingCache extends ClassicAcademicCache {
  _PartiallyFailingCache({required super.rootDirectory, super.clock});

  int calls = 0;

  @override
  Future<ClassicCacheWriteResult> mutate(
    String scope,
    FutureOr<ClassicCacheUpdate> Function(ClassicCacheSnapshot current) mutation, {
    FutureOr<bool> Function(ClassicCacheSnapshot latest)? precondition,
  }) {
    calls++;
    if (calls == 3) {
      throw const FileSystemException('simulated subject write failure');
    }
    return super.mutate(scope, mutation, precondition: precondition);
  }
}

class _FailNextMutateCache extends ClassicAcademicCache {
  _FailNextMutateCache({required super.rootDirectory, super.clock});

  bool failNextMutate = false;

  @override
  Future<ClassicCacheWriteResult> mutate(
    String scope,
    FutureOr<ClassicCacheUpdate> Function(ClassicCacheSnapshot current) mutation, {
    FutureOr<bool> Function(ClassicCacheSnapshot latest)? precondition,
  }) {
    if (failNextMutate) {
      failNextMutate = false;
      throw const FileSystemException('injected metadata write failure');
    }
    return super.mutate(scope, mutation, precondition: precondition);
  }
}

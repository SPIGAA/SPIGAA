// Step 8 — grades and attendance cache completeness / partial-failure tests.
//
// See docs/offline-cache-plan.md §6.3 (authoritative-empty vs incomplete),
// §6.4 (SyncState) and §11 items 9–10.

import 'package:flutter_test/flutter_test.dart';
import 'package:html/parser.dart' as html;

import 'package:student_portal/core/models/classic.dart';
import 'package:student_portal/core/models/grades.dart';
import 'package:student_portal/data/cache/cache_repository.dart';
import 'package:student_portal/data/classic/classic.dart';
import 'package:student_portal/data/sync/resource_spec.dart';
import 'package:student_portal/data/sync/sync_coordinator.dart';
import 'package:student_portal/data/sync/sync_engine.dart';
import 'package:student_portal/data/sync/sync_notice.dart';
import 'package:student_portal/data/sync/sync_state.dart';

import '../cache/fake_cache_store.dart';

CourseSection _section(String id) =>
    CourseSection(courseSectionId: id, name: 'Subject $id');

GradeComponent _grade(String description, {num? average}) => GradeComponent(
  description: description,
  officialAverage: average,
  finalResult: null,
  year: 2026,
  term: 1,
  units: const <GradeUnit>[],
);

SubjectAttendance _attendance(
  String id, {
  AbsenceList? absences,
  Object? error,
}) => SubjectAttendance(
  courseSection: _section(id),
  absences: absences,
  error: error,
);

AbsenceList _absences(int total) => AbsenceList(
  list: const <AbsenceDay>[],
  totalAbsences: total,
  maxAbsences: 10,
);

void main() {
  group('scaffold completeness (plan §6.3)', () {
    test('grades report without its table is incomplete, not a format error',
        () {
      expect(
        () => parseCourseGrades(
          html.parse('<html><body><p>empty</p></body></html>'),
          description: 'Subject',
          courseHeader: '',
          periodText: '',
        ),
        throwsA(isA<ClassicIncompleteException>()),
      );
    });

    test('attendance page without .listing is incomplete', () {
      expect(
        () => parseAbsences(html.parse('<html><body></body></html>')),
        throwsA(isA<ClassicIncompleteException>()),
      );
    });

    test('grades scaffold present with no values parses as authoritative empty',
        () {
      final component = parseCourseGrades(
        html.parse('''
          <html><body>
            <table class="tabelaRelatorio">
              <thead><tr><th>Nota</th></tr></thead>
              <tbody><tr><td>-</td></tr></tbody>
            </table>
          </body></html>
        '''),
        description: 'Subject',
        courseHeader: '2026.1',
        periodText: '2026.1',
      );
      expect(component.description, 'Subject');
      expect(component.officialAverage, isNull);
    });

    test('attendance scaffold present with zero rows parses as empty', () {
      final page = parseAbsences(
        html.parse('''
          <html><body>
            <table class="listing"></table>
            <div class="botoes-show">
              Total de Faltas: 0
              Máximo de Faltas Permitido: 10
            </div>
          </body></html>
        '''),
      );
      expect(page.list, isEmpty);
      expect(page.totalAbsences, 0);
      expect(page.maxAbsences, 10);
    });
  });

  group('grades completeness and partial failure', () {
    late FakeCacheStore store;
    late CacheRepository repository;
    late SyncCoordinator coordinator;
    late DateTime now;

    setUp(() {
      now = DateTime.utc(2026, 1, 1, 12);
      store = FakeCacheStore();
      repository = CacheRepository(
        store: store,
        accountKey: () => 'test_account',
        clock: () => now,
      );
      coordinator = SyncCoordinator(
        engine: SyncEngine(repository: repository),
        repository: repository,
        clock: () => now,
      );
    });

    test('three consecutive incomplete reads keep the cached grade and escalate',
        () async {
      await coordinator.record(
        spec: ResourceCatalog.grades,
        value: _grade('Subject A', average: 7),
        scope: 'a',
      );

      for (var i = 0; i < 3; i++) {
        await coordinator.sync<GradeComponent>(
          spec: ResourceCatalog.grades,
          scope: 'a',
          force: true,
          fetch: () async =>
              throw const ClassicIncompleteException('missing grade table'),
        );
      }

      final state = coordinator.stateFor('grades', scope: 'a');
      expect(state.lastOutcome, SyncOutcome.incomplete);
      expect(state.consecutiveIncomplete, 3);

      final records = await coordinator.readAllCached(ResourceCatalog.grades);
      expect(records.single.value.officialAverage, 7);

      expect(
        coordinator.notices.where(
          (n) => n.kind == SyncNoticeKind.failed && n.resource == 'grades',
        ),
        isNotEmpty,
      );
    });

    test(
      '3 of 8 subject failures write the 5 successes and leave 3 untouched',
      () async {
        for (var i = 0; i < 8; i++) {
          await coordinator.record(
            spec: ResourceCatalog.grades,
            value: _grade('Subject $i', average: 5),
            scope: 's$i',
          );
        }

        for (var i = 0; i < 5; i++) {
          await coordinator.sync<GradeComponent>(
            spec: ResourceCatalog.grades,
            scope: 's$i',
            force: true,
            fetch: () async => _grade('Subject $i', average: 9),
          );
        }
        for (var i = 5; i < 8; i++) {
          await coordinator.sync<GradeComponent>(
            spec: ResourceCatalog.grades,
            scope: 's$i',
            force: true,
            fetch: () async => throw Exception('subject failed'),
          );
        }

        final records = await coordinator.readAllCached(ResourceCatalog.grades);
        expect(records, hasLength(8));
        for (var i = 0; i < 8; i++) {
          final value = records
              .firstWhere((r) => r.scope == 's$i')
              .value;
          expect(value.officialAverage, i < 5 ? 9 : 5, reason: 'scope s$i');
        }
      },
    );
  });

  group('attendance completeness', () {
    late FakeCacheStore store;
    late CacheRepository repository;
    late SyncCoordinator coordinator;
    late DateTime now;

    setUp(() {
      now = DateTime.utc(2026, 1, 1, 12);
      store = FakeCacheStore();
      repository = CacheRepository(
        store: store,
        accountKey: () => 'test_account',
        clock: () => now,
      );
      coordinator = SyncCoordinator(
        engine: SyncEngine(repository: repository),
        repository: repository,
        clock: () => now,
      );
    });

    test('an errored attendance row never replaces valid cached attendance',
        () async {
      await coordinator.record(
        spec: ResourceCatalog.attendance,
        value: _attendance('a', absences: _absences(2)),
        scope: 'a',
      );

      for (var i = 0; i < 3; i++) {
        final result = await coordinator.record(
          spec: ResourceCatalog.attendance,
          value: _attendance(
            'a',
            error: const ClassicIncompleteException('missing .listing'),
          ),
          scope: 'a',
        );
        expect(result, isNull);
      }

      final records = await coordinator.readAllCached(
        ResourceCatalog.attendance,
      );
      expect(records.single.value.absences?.totalAbsences, 2);

      final state = coordinator.stateFor('attendance', scope: 'a');
      expect(state.lastOutcome, SyncOutcome.incomplete);
      expect(state.consecutiveIncomplete, 3);
      expect(
        coordinator.notices.where(
          (n) =>
              n.kind == SyncNoticeKind.failed && n.resource == 'attendance',
        ),
        isNotEmpty,
      );
    });

    test('authoritative empty attendance writes and clears the previous value',
        () async {
      await coordinator.record(
        spec: ResourceCatalog.attendance,
        value: _attendance('a', absences: _absences(2)),
        scope: 'a',
      );

      // No "Frequência" submenu: absences == null and error == null.
      final result = await coordinator.record(
        spec: ResourceCatalog.attendance,
        value: _attendance('a'),
        scope: 'a',
      );
      expect(result, isNotNull);

      final records = await coordinator.readAllCached(
        ResourceCatalog.attendance,
      );
      expect(records.single.value.absences, isNull);
      expect(records.single.value.unavailable, isTrue);
    });
  });
}

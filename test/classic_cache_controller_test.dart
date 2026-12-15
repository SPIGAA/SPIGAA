import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:student_portal/core/models/classic.dart';
import 'package:student_portal/data/classic/classic_cache.dart';
import 'package:student_portal/data/classic/classic_cache_codec.dart';
import 'package:student_portal/data/classic/classic.dart';
import 'package:student_portal/features/classic/classic_content_controller.dart';

import 'classic_fixtures.dart';

class _MemoryCacheStorage implements ClassicCacheStorage {
  final Map<String, Map<String, dynamic>> snapshots = {};

  @override
  Future<Map<String, dynamic>?> read(String accountScope) async {
    final value = snapshots[accountScope];
    if (value == null) return null;
    return Map<String, dynamic>.from(jsonDecode(jsonEncode(value)) as Map);
  }

  @override
  Future<void> write(
    String accountScope,
    Map<String, dynamic> value,
  ) async {
    snapshots[accountScope] =
        Map<String, dynamic>.from(jsonDecode(jsonEncode(value)) as Map);
  }

  @override
  Future<void> delete(String accountScope) async {
    snapshots.remove(accountScope);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('hydrates and serves a fresh parsed snapshot without a SIGAA request', () async {
    final cache = ClassicCacheRepository(storage: _MemoryCacheStorage());
    await cache.activate('student');
    await cache.writeResource(
      'courses',
      ClassicCacheCodec.encodeCourses([
        const CourseSection(
          courseSectionId: 'section-1',
          name: 'Matemática',
          location: 'Sala A1',
          scheduleText: '2M12',
        ),
      ]),
    );

    final source = FakeClassicSource();
    final controller = ClassicContentController(
      source: source,
      cacheRepository: cache,
    );
    addTearDown(controller.dispose);

    await controller.hydrateFromCache();
    expect(controller.courses, hasLength(1));
    expect(controller.courses!.single.name, 'Matemática');

    await controller.ensureCourses();
    expect(source.log, isEmpty);
  });

  test('activity due-date changes match the same activity identity', () async {
    final cache = ClassicCacheRepository(storage: _MemoryCacheStorage());
    await cache.activate('student');
    const previous = Activity(
      courseName: 'Matemática',
      type: 'Tarefa',
      title: 'Lista 1',
      dateText: '10/12/2026',
    );
    const updated = Activity(
      courseName: 'Matemática',
      type: 'Tarefa',
      title: 'Lista 1',
      dateText: '12/12/2026',
    );

    await cache.writeResource(
      'activities',
      ClassicCacheCodec.encodeActivities([previous]),
    );
    await cache.writeResource(
      'activities',
      ClassicCacheCodec.encodeActivities([updated]),
    );

    expect(cache.changes, hasLength(1));
    expect(cache.changes.single.kind, 'updated');
  });

  test('keeps cached absences visible when one class refresh fails', () async {
    final cache = ClassicCacheRepository(storage: _MemoryCacheStorage());
    await cache.activate('student');
    final sections = parseCourseSections(
      parseDocument(fixture('portal_two_courses.html')),
    );
    await cache.writeResource(
      'attendance',
      ClassicCacheCodec.encodeAttendance([
        for (final section in sections)
          SubjectAttendance(
            courseSection: section,
            absences: AbsenceList(
              list: const [
                AbsenceDay(dateText: '10/12/2026', numOfAbsences: 2),
              ],
              totalAbsences: 2,
              maxAbsences: 20,
            ),
          ),
      ]),
    );

    final source = FakeClassicSource()
      ..onGet(ClassicApi.portalPath, fixture('portal_two_courses.html'))
      ..onPost(
        '/sigaa/portais/discente/discente.jsf',
        fixture('course_base.html'),
      )
      ..onPost(
        '/sigaa/ensino/turma/consultar_turma.jsf',
        '<html><body>temporary malformed attendance response</body></html>',
      )
      ..onPost(
        '/sigaa/ensino/turma/consultar_turma.jsf',
        fixture('attendance.html'),
      );
    final controller = ClassicContentController(
      source: source,
      cacheRepository: cache,
    );
    addTearDown(controller.dispose);

    await controller.hydrateFromCache();
    expect(controller.attendance!.first.absences!.totalAbsences, 2);

    await controller.refreshAttendance();

    expect(controller.attendance, hasLength(2));
    expect(controller.attendance!.first.error, isNotNull);
    expect(controller.attendance!.first.absences!.totalAbsences, 2);
    expect(controller.attendance!.last.error, isNull);
    expect(controller.attendance!.last.absences, isNotNull);
  });
}

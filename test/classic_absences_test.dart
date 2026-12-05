import 'package:flutter_test/flutter_test.dart';
import 'package:student_portal/data/classic/classic.dart';
import 'package:student_portal/models.dart';

import 'classic_fixtures.dart';

void main() {
  test('parses total, maximum, present days, and absence counts', () {
    final result = parseAbsences(parseDocument(fixture('attendance.html')));

    expect(result.totalAbsences, greaterThanOrEqualTo(0));
    expect(result.maxAbsences, greaterThan(0));
    expect(result.remainingAbsences, result.maxAbsences - result.totalAbsences);
    expect(
      result.absenceRatio,
      closeTo(result.totalAbsences / result.maxAbsences, 0.0001),
    );
    expect(
      result.list.every(
        (day) =>
            day.dateText.trim().isNotEmpty &&
            day.numOfAbsences >= 0 &&
            (day.date == null || day.dateText.trim().isNotEmpty),
      ),
      isTrue,
    );
  });

  test('ClassicApi navigates to the attendance submenu through JSF', () async {
    final source = FakeClassicSource()
      ..onPost(
        '/sigaa/ensino/turma/consultar_turma.jsf',
        fixture('attendance.html'),
      );
    final api = ClassicApi(source);

    final result = await api.absences(
      parseDocument(fixture('course_base.html')),
    );

    expect(result, isNotNull);
    expect(result!.totalAbsences, greaterThanOrEqualTo(0));
    expect(source.log, ['POST /sigaa/ensino/turma/consultar_turma.jsf']);
  });

  test('returns unavailable when a class has no attendance submenu', () async {
    final source = FakeClassicSource();
    final api = ClassicApi(source);
    final courseWithoutAttendance = parseDocument(
      fixture('course_base.html').replaceFirst(
        RegExp(
          r'<div class="opcao" onclick="[^\"]*frequencia.*?</div>\s*</div>',
          dotAll: true,
        ),
        '',
      ),
    );

    expect(await api.absences(courseWithoutAttendance), isNull);
    expect(source.log, isEmpty);
  });

  test('attendanceSummary reads every class in portal order', () async {
    final source = FakeClassicSource()
      ..onGet(ClassicApi.portalPath, fixture('portal_two_courses.html'))
      ..onPost(
        '/sigaa/portais/discente/discente.jsf',
        fixture('course_base.html'),
      )
      ..onPost(
        '/sigaa/portais/discente/discente.jsf',
        fixture('course_base.html'),
      )
      ..onPost(
        '/sigaa/ensino/turma/consultar_turma.jsf',
        fixture('attendance.html'),
      )
      ..onPost(
        '/sigaa/ensino/turma/consultar_turma.jsf',
        fixture('attendance.html'),
      );
    final progress = <AttendanceLoadProgress>[];
    final loaded = <SubjectAttendance>[];

    final result = await ClassicApi(
      source,
    ).attendanceSummary(onProgress: progress.add, onSubjectLoaded: loaded.add);

    expect(result.map((subject) => subject.courseSection.courseSectionId), [
      'fixture-section-a',
      'fixture-section-b',
    ]);
    expect(result.every((subject) => subject.absences != null), isTrue);
    expect(loaded.length, 2);
    expect(progress.first.total, 2);
    expect(progress.first.completed, 0);
    expect(progress.last.completed, 2);
  });

  test('attendanceSummary marks missing attendance as unavailable', () async {
    final courseWithoutAttendance = fixture('course_base.html').replaceFirst(
      RegExp(
        r'<div class="opcao" onclick="[^\"]*frequencia.*?</div>\s*</div>',
        dotAll: true,
      ),
      '',
    );
    final source = FakeClassicSource()
      ..onGet(ClassicApi.portalPath, fixture('portal_two_courses.html'))
      ..onPost('/sigaa/portais/discente/discente.jsf', courseWithoutAttendance)
      ..onPost(
        '/sigaa/portais/discente/discente.jsf',
        fixture('course_base.html'),
      )
      ..onPost(
        '/sigaa/ensino/turma/consultar_turma.jsf',
        fixture('attendance.html'),
      );

    final result = await ClassicApi(source).attendanceSummary();

    expect(result.first.unavailable, isTrue);
    expect(result.first.error, isNull);
    expect(result.last.absences, isNotNull);
  });

  test('attendanceSummary isolates a broken class and keeps loading', () async {
    final source = FakeClassicSource()
      ..onGet(ClassicApi.portalPath, fixture('portal_two_courses.html'))
      ..onPost(
        '/sigaa/portais/discente/discente.jsf',
        fixture('course_base.html'),
      )
      ..onPost(
        '/sigaa/portais/discente/discente.jsf',
        fixture('course_base.html'),
      )
      ..onPost(
        '/sigaa/ensino/turma/consultar_turma.jsf',
        '<html><body>bad attendance page</body></html>',
      )
      ..onPost(
        '/sigaa/ensino/turma/consultar_turma.jsf',
        fixture('attendance.html'),
      );

    final result = await ClassicApi(source).attendanceSummary();

    expect(result.length, 2);
    expect(result.first.error, isA<ClassicFormatException>());
    expect(result.last.absences, isNotNull);
  });

  test('attendanceSummary stops when the classic session expires', () async {
    final source = FakeClassicSource()
      ..onGet(ClassicApi.portalPath, fixture('portal_two_courses.html'))
      ..onPost(
        '/sigaa/portais/discente/discente.jsf',
        '<html><body><a href="expirada.jsp">expired</a></body></html>',
      );

    expect(
      ClassicApi(source).attendanceSummary(),
      throwsA(isA<ClassicNeedsRelinkException>()),
    );
  });
}

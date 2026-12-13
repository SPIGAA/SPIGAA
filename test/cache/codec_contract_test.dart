// Contract tests for the cache codecs and the JSF form guard.
//
// These tests verify the fidelity and form-safety rules in the offline-cache
// plan §5. Assertions are written against the fixed contract and must not be
// weakened if production code deviates — report the exact deviation instead.

import 'package:flutter_test/flutter_test.dart';
import 'package:student_portal/data/cache/cache_codec.dart';
import 'package:student_portal/data/cache/cache_form_guard.dart';
import 'package:student_portal/data/cache/codecs/api_models.dart';
import 'package:student_portal/data/cache/codecs/classic_models.dart';
import 'package:student_portal/models.dart';

final DateTime fixedDate = DateTime.utc(2026, 10, 2, 12);

UserProfile buildProfile({
  String username = '2026001',
  String name = 'José',
  String surname = 'da Silva',
  String email = 'jose@example.test',
}) {
  return UserProfile(
    username: username,
    name: name,
    surname: surname,
    email: email,
  );
}

Enrollment buildEnrollment({
  int enrollmentNumber = 2026001,
  int studentId = 123,
  String course = 'Ciência da Computação',
  int year = 2026,
  int term = 2,
}) {
  return Enrollment(
    enrollmentNumber: enrollmentNumber,
    studentId: studentId,
    course: course,
    year: year,
    term: term,
  );
}

ClassSession buildClass({
  String courseName = 'Cálculo I',
  bool active = true,
  String location = 'Sala C104',
  String start = '19:00',
  String end = '20:40',
  int order = 1,
}) {
  return ClassSession(
    courseName: courseName,
    active: active,
    location: location,
    start: start,
    end: end,
    order: order,
  );
}

ScheduleDay buildDay({
  int weekday = 2,
  String weekdayLabel = 'Segunda-feira',
  required List<ClassSession> classes,
}) {
  return ScheduleDay(
    weekday: weekday,
    weekdayLabel: weekdayLabel,
    classes: classes,
  );
}

CourseSection buildSection({
  String id = 'T1',
  String name = 'Cálculo I',
  String? location,
  String? scheduleText,
}) {
  return CourseSection(
    courseSectionId: id,
    name: name,
    location: location,
    scheduleText: scheduleText,
  );
}

PortalNews buildNews({
  String id = '1',
  String title = 'Notícia',
  String description = 'Texto da notícia',
  Uri? link,
  bool coordination = false,
}) {
  return PortalNews(
    id: id,
    title: title,
    description: description,
    link: link,
    coordination: coordination,
  );
}

Activity buildActivity({
  String courseName = 'Cálculo I',
  String type = 'Prova',
  String title = 'Prova 1',
  String dateText = '02/10/2026 12:00',
  DateTime? date,
  bool completed = false,
}) {
  return Activity(
    courseName: courseName,
    type: type,
    title: title,
    dateText: dateText,
    date: date,
    completed: completed,
  );
}

AcademicIndex buildIndex({
  String acronym = 'MC',
  String title = 'Média de Conclusão',
  String value = '8.5',
}) {
  return AcademicIndex(acronym: acronym, title: title, value: value);
}

CourseIntegralization buildIntegralization({
  String? pendingRequiredHours = '800',
  String? pendingElectiveHours = '120',
  String? totalCurriculumHours = '3200',
  double? percentComplete = 40.0,
  String? percentText = '40% Integralizado',
}) {
  return CourseIntegralization(
    pendingRequiredHours: pendingRequiredHours,
    pendingElectiveHours: pendingElectiveHours,
    totalCurriculumHours: totalCurriculumHours,
    percentComplete: percentComplete,
    percentText: percentText,
  );
}

AbsenceDay buildAbsence({
  String dateText = '02/10/2026',
  DateTime? date,
  int numOfAbsences = 2,
}) {
  return AbsenceDay(
    dateText: dateText,
    date: date,
    numOfAbsences: numOfAbsences,
  );
}

Assessment buildAssessment({
  String abbreviation = 'P1',
  String name = 'Prova 1',
  num? grade,
  num? weight,
}) {
  return Assessment(
    abbreviation: abbreviation,
    name: name,
    grade: grade,
    weight: weight,
  );
}

GradeUnit buildUnit({
  num? grade,
  required List<Assessment> assessments,
  bool isRecovery = false,
}) {
  return GradeUnit(
    grade: grade,
    assessments: assessments,
    isRecovery: isRecovery,
  );
}

GradeComponent buildGradeComponent({
  String description = 'Cálculo I',
  num? officialAverage,
  num? finalResult,
  int year = 2026,
  int term = 2,
  required List<GradeUnit> units,
}) {
  return GradeComponent(
    description: description,
    officialAverage: officialAverage,
    finalResult: finalResult,
    year: year,
    term: term,
    units: units,
  );
}

void main() {
  group('round trip', () {
    test('ProfileCodec preserves unicode name and email', () {
      const codec = ProfileCodec();
      final value = buildProfile(
        name: 'José',
        surname: 'Conceição',
        email: 'josé.conceição@example.test',
      );

      expect(codec.resource, 'profile');

      final decoded = codec.decode(codec.encode(value));

      expect(decoded.username, value.username);
      expect(decoded.name, value.name);
      expect(decoded.surname, value.surname);
      expect(decoded.email, value.email);
    });

    test('EnrollmentListCodec round-trips every field and empty list', () {
      const codec = EnrollmentListCodec();
      final values = <Enrollment>[
        buildEnrollment(),
        buildEnrollment(
          enrollmentNumber: 2025017,
          studentId: 456,
          course: 'Engenharia Elétrica',
          year: 2025,
          term: 1,
        ),
      ];

      expect(codec.resource, 'enrollments');

      final decoded = codec.decode(codec.encode(values));

      expect(decoded, hasLength(2));
      for (var i = 0; i < values.length; i++) {
        expect(decoded[i].enrollmentNumber, values[i].enrollmentNumber);
        expect(decoded[i].studentId, values[i].studentId);
        expect(decoded[i].course, values[i].course);
        expect(decoded[i].year, values[i].year);
        expect(decoded[i].term, values[i].term);
      }

      expect(codec.decode(codec.encode(<Enrollment>[])), isEmpty);
    });

    test('ScheduleListCodec keeps class start and end strings exact', () {
      const codec = ScheduleListCodec();
      final values = <ScheduleDay>[
        buildDay(
          classes: [
            buildClass(
              courseName: 'Cálculo I',
              start: '19:00',
              end: '20:40',
              order: 1,
            ),
            buildClass(
              courseName: 'Física I',
              location: 'Sala B202',
              start: '20:50',
              end: '22:30',
              order: 2,
            ),
          ],
        ),
      ];

      expect(codec.resource, 'schedule');

      final decoded = codec.decode(codec.encode(values));

      expect(decoded, hasLength(1));
      final day = decoded.single;
      expect(day.weekday, 2);
      expect(day.weekdayLabel, 'Segunda-feira');
      expect(day.classes, hasLength(2));

      expect(day.classes[0].courseName, 'Cálculo I');
      expect(day.classes[0].active, isTrue);
      expect(day.classes[0].location, 'Sala C104');
      expect(day.classes[0].start, '19:00');
      expect(day.classes[0].end, '20:40');
      expect(day.classes[0].order, 1);

      expect(day.classes[1].courseName, 'Física I');
      expect(day.classes[1].location, 'Sala B202');
      expect(day.classes[1].start, '20:50');
      expect(day.classes[1].end, '22:30');
      expect(day.classes[1].order, 2);

      expect(codec.decode(codec.encode(<ScheduleDay>[])), isEmpty);
    });

    test('CourseSectionsCodec round-trips null and present optional text', () {
      const codec = CourseSectionsCodec();
      final values = <CourseSection>[
        buildSection(id: 'T1', name: 'Cálculo I'),
        buildSection(
          id: 'T2',
          name: 'Física I',
          location: 'Sala B202',
          scheduleText: '6T12 *',
        ),
      ];

      expect(codec.resource, 'courses');

      final decoded = codec.decode(codec.encode(values));

      expect(decoded, hasLength(2));
      expect(decoded[0].courseSectionId, 'T1');
      expect(decoded[0].name, 'Cálculo I');
      expect(decoded[0].location, isNull);
      expect(decoded[0].scheduleText, isNull);

      expect(decoded[1].courseSectionId, 'T2');
      expect(decoded[1].name, 'Física I');
      expect(decoded[1].location, 'Sala B202');
      expect(decoded[1].scheduleText, '6T12 *');
    });

    test('PortalNewsListCodec round-trips Uri and null link', () {
      const codec = PortalNewsListCodec();
      final values = <PortalNews>[
        buildNews(
          id: 'n1',
          title: 'Com link',
          description: 'Descrição 1',
          link: Uri.parse('https://example.test/x'),
          coordination: true,
        ),
        buildNews(id: 'n2', title: 'Sem link', description: 'Descrição 2'),
      ];

      expect(codec.resource, 'portal_news');

      final decoded = codec.decode(codec.encode(values));

      expect(decoded, hasLength(2));
      expect(decoded[0].id, 'n1');
      expect(decoded[0].title, 'Com link');
      expect(decoded[0].description, 'Descrição 1');
      expect(decoded[0].link, Uri.parse('https://example.test/x'));
      expect(decoded[0].coordination, isTrue);

      expect(decoded[1].id, 'n2');
      expect(decoded[1].title, 'Sem link');
      expect(decoded[1].description, 'Descrição 2');
      expect(decoded[1].link, isNull);
      expect(decoded[1].coordination, isFalse);
    });

    test('ActivitiesCodec round-trips dates and keeps dateText verbatim', () {
      const codec = ActivitiesCodec();
      final values = <Activity>[
        buildActivity(
          title: 'Prova 1',
          dateText: '02/10/2026 12:00',
          date: fixedDate,
          completed: true,
        ),
        buildActivity(
          title: 'Trabalho',
          type: '',
          dateText: 'sem data',
          date: null,
        ),
      ];

      expect(codec.resource, 'activities');

      final decoded = codec.decode(codec.encode(values));

      expect(decoded, hasLength(2));
      expect(decoded[0].courseName, 'Cálculo I');
      expect(decoded[0].type, 'Prova');
      expect(decoded[0].title, 'Prova 1');
      expect(decoded[0].dateText, '02/10/2026 12:00');
      expect(decoded[0].date, fixedDate);
      expect(decoded[0].completed, isTrue);

      expect(decoded[1].type, '');
      expect(decoded[1].title, 'Trabalho');
      expect(decoded[1].dateText, 'sem data');
      expect(decoded[1].date, isNull);
      expect(decoded[1].completed, isFalse);
    });

    test('AcademicSummaryCodec drops the detail form but keeps other data', () {
      const codec = AcademicSummaryCodec();
      final value = AcademicSummary(
        indices: [
          buildIndex(),
          buildIndex(
            acronym: 'IRA',
            title: 'Índice de Rendimento',
            value: '7.2',
          ),
        ],
        integralization: buildIntegralization(percentComplete: 40.0),
        indicesDetailForm: JsfForm(
          action: Uri.parse('/x'),
          fields: {'javax.faces.ViewState': 'secret'},
        ),
      );

      final encoded = codec.encode(value);
      final text = encoded.toString();

      expect(text, isNot(contains('javax.faces.ViewState')));
      expect(text, isNot(contains('javax.faces.ClientWindow')));
      expect(() => assertNoFormFields(encoded), returnsNormally);

      final decoded = codec.decode(encoded);

      expect(decoded.indicesDetailForm, isNull);
      expect(decoded.indices, hasLength(2));
      expect(decoded.indices[0].acronym, 'MC');
      expect(decoded.indices[0].title, 'Média de Conclusão');
      expect(decoded.indices[0].value, '8.5');
      expect(decoded.indices[1].acronym, 'IRA');
      expect(decoded.indices[1].title, 'Índice de Rendimento');
      expect(decoded.indices[1].value, '7.2');

      final integralization = decoded.integralization;
      expect(integralization, isNotNull);
      expect(integralization!.pendingRequiredHours, '800');
      expect(integralization.pendingElectiveHours, '120');
      expect(integralization.totalCurriculumHours, '3200');
      expect(integralization.percentComplete, 40.0);
      expect(integralization.percentText, '40% Integralizado');

      final withoutIntegralization = AcademicSummary(
        indices: [buildIndex()],
        integralization: null,
      );
      expect(
        codec.decode(codec.encode(withoutIntegralization)).integralization,
        isNull,
      );
    });

    test('AttendanceCodec round-trips absences and unavailable subjects', () {
      const codec = AttendanceCodec();
      final value = SubjectAttendance(
        courseSection: buildSection(
          id: 'T1',
          name: 'Cálculo I',
          location: 'Sala C104',
          scheduleText: '6T12 *',
        ),
        absences: AbsenceList(
          list: [
            buildAbsence(
              dateText: '02/10/2026',
              date: fixedDate,
              numOfAbsences: 2,
            ),
            buildAbsence(
              dateText: '09/10/2026',
              date: DateTime.utc(2026, 10, 9, 12),
              numOfAbsences: 4,
            ),
          ],
          totalAbsences: 6,
          maxAbsences: 18,
        ),
      );

      expect(codec.resource, 'attendance');

      final decoded = codec.decode(codec.encode(value));

      expect(decoded.courseSection.courseSectionId, 'T1');
      expect(decoded.courseSection.name, 'Cálculo I');
      expect(decoded.courseSection.location, 'Sala C104');
      expect(decoded.courseSection.scheduleText, '6T12 *');
      expect(decoded.error, isNull);
      expect(decoded.absences, isNotNull);

      final absences = decoded.absences!;
      expect(absences.totalAbsences, 6);
      expect(absences.maxAbsences, 18);
      expect(absences.list, hasLength(2));
      expect(absences.list[0].dateText, '02/10/2026');
      expect(absences.list[0].date, fixedDate);
      expect(absences.list[0].numOfAbsences, 2);
      expect(absences.list[1].dateText, '09/10/2026');
      expect(absences.list[1].date, DateTime.utc(2026, 10, 9, 12));
      expect(absences.list[1].numOfAbsences, 4);

      final unavailable = SubjectAttendance(
        courseSection: buildSection(id: 'T9', name: 'Sem frequência'),
        absences: null,
        error: null,
      );
      final restored = codec.decode(codec.encode(unavailable));

      expect(restored.absences, isNull);
      expect(restored.error, isNull);
      expect(restored.unavailable, isTrue);
    });

    test('GradesCodec preserves numeric form exactly and stays form-free', () {
      const codec = GradesCodec();
      final value = buildGradeComponent(
        officialAverage: null,
        finalResult: null,
        units: [
          buildUnit(
            grade: 6.75,
            isRecovery: true,
            assessments: [
              buildAssessment(
                abbreviation: 'P1',
                name: 'Prova 1',
                grade: 0.333,
                weight: 1.0,
              ),
              buildAssessment(
                abbreviation: 'P2',
                name: 'Prova 2',
                grade: -0.0,
                weight: null,
              ),
            ],
          ),
          buildUnit(
            grade: 10,
            assessments: [
              buildAssessment(
                abbreviation: 'P3',
                name: 'Prova 3',
                grade: 6.75,
                weight: 2.5,
              ),
              buildAssessment(
                abbreviation: 'T1',
                name: 'Trabalho',
                grade: 10,
                weight: 1,
              ),
            ],
          ),
        ],
      );

      final encoded = codec.encode(value);
      expect(() => assertNoFormFields(encoded), returnsNormally);

      final decoded = codec.decode(encoded);

      expect(decoded.description, 'Cálculo I');
      expect(decoded.year, 2026);
      expect(decoded.term, 2);
      expect(decoded.officialAverage, isNull);
      expect(decoded.finalResult, isNull);
      expect(decoded.units, hasLength(2));

      List<String?> numericText(GradeComponent component) {
        return <num?>[
          component.officialAverage,
          component.finalResult,
          for (final unit in component.units) ...[
            unit.grade,
            for (final assessment in unit.assessments) ...[
              assessment.grade,
              assessment.weight,
            ],
          ],
        ].map((number) => number?.toString()).toList(growable: false);
      }

      expect(numericText(decoded), numericText(value));

      final firstUnit = decoded.units[0];
      expect(firstUnit.isRecovery, isTrue);
      expect(firstUnit.assessments[0].grade!.toString(), '0.333');
      expect(firstUnit.assessments[1].grade!.toString(), '-0.0');
      expect(firstUnit.assessments[1].weight, isNull);
      expect(decoded.units[1].isRecovery, isFalse);
    });
  });

  group('digest', () {
    test('EnrollmentListCodec digest ignores list order', () {
      const codec = EnrollmentListCodec();
      final values = <Enrollment>[
        buildEnrollment(),
        buildEnrollment(
          enrollmentNumber: 2025017,
          studentId: 456,
          course: 'Engenharia Elétrica',
          year: 2025,
          term: 1,
        ),
      ];

      expect(codec.digest(values), codec.digest(values.reversed.toList()));
    });

    test('ScheduleListCodec digest ignores day order', () {
      const codec = ScheduleListCodec();
      final values = <ScheduleDay>[
        buildDay(
          weekday: 2,
          classes: [buildClass(order: 1), buildClass(order: 2)],
        ),
        buildDay(
          weekday: 3,
          weekdayLabel: 'Terça-feira',
          classes: [buildClass(courseName: 'Física I', order: 1)],
        ),
      ];

      expect(codec.digest(values), codec.digest(values.reversed.toList()));
    });

    test('CourseSectionsCodec digest ignores list order', () {
      const codec = CourseSectionsCodec();
      final values = <CourseSection>[
        buildSection(id: 'T1', name: 'Cálculo I'),
        buildSection(id: 'T2', name: 'Física I', location: 'Sala B202'),
      ];

      expect(codec.digest(values), codec.digest(values.reversed.toList()));
    });

    test('PortalNewsListCodec digest ignores list order', () {
      const codec = PortalNewsListCodec();
      final values = <PortalNews>[
        buildNews(id: 'n1', title: 'Primeira'),
        buildNews(id: 'n2', title: 'Segunda', coordination: true),
      ];

      expect(codec.digest(values), codec.digest(values.reversed.toList()));
    });

    test('ActivitiesCodec digest ignores list order', () {
      const codec = ActivitiesCodec();
      final values = <Activity>[
        buildActivity(
          title: 'Prova 1',
          dateText: '02/10/2026',
          date: fixedDate,
        ),
        buildActivity(
          courseName: 'Física I',
          title: 'Trabalho',
          dateText: 'sem data',
        ),
      ];

      expect(codec.digest(values), codec.digest(values.reversed.toList()));
    });

    test('GradesCodec digest is stable and changes with grades or units', () {
      const codec = GradesCodec();
      GradeComponent build({num grade = 6.75, bool extraUnit = false}) {
        return buildGradeComponent(
          units: [
            buildUnit(
              grade: grade,
              assessments: [buildAssessment(grade: grade, weight: 2.0)],
            ),
            if (extraUnit)
              buildUnit(
                grade: 7.5,
                assessments: [buildAssessment(grade: 7.5, weight: 1.0)],
              ),
          ],
        );
      }

      final base = build();
      final same = build();
      final changedGrade = build(grade: 7.5);
      final extraUnit = build(extraUnit: true);

      expect(codec.digest(base), codec.digest(same));
      expect(codec.digest(base), isNot(codec.digest(changedGrade)));
      expect(codec.digest(base), isNot(codec.digest(extraUnit)));
    });

    test('AttendanceCodec digest ignores absence-list order', () {
      const codec = AttendanceCodec();
      final first = buildAbsence(
        dateText: '02/10/2026',
        date: fixedDate,
        numOfAbsences: 2,
      );
      final second = buildAbsence(
        dateText: '09/10/2026',
        date: DateTime.utc(2026, 10, 9, 12),
        numOfAbsences: 4,
      );

      SubjectAttendance subject(List<AbsenceDay> days) {
        return SubjectAttendance(
          courseSection: buildSection(id: 'T1', name: 'Cálculo I'),
          absences: AbsenceList(list: days, totalAbsences: 6, maxAbsences: 18),
        );
      }

      expect(
        codec.digest(subject([first, second])),
        codec.digest(subject([second, first])),
      );
    });
  });

  group('form guard', () {
    test('reports a nested view-state key by path', () {
      final payload = <String, Object?>{
        'outer': <String, Object?>{
          'items': <Object?>[
            <String, Object?>{'ok': 1},
            <String, Object?>{'javax.faces.ViewState': 'x'},
          ],
        },
      };

      expect(containsFormFields(payload), isTrue);
      expect(
        () => assertNoFormFields(payload),
        throwsA(
          isA<CacheFormLeakException>().having(
            (exception) => exception.path,
            'path',
            isNotEmpty,
          ),
        ),
      );
    });

    test('detects the exact serialised form shape', () {
      final payload = <String, Object?>{
        'action': '/a',
        'fields': <String, Object?>{'x': 'y'},
      };

      expect(containsFormFields(payload), isTrue);
      expect(
        () => assertNoFormFields(payload),
        throwsA(isA<CacheFormLeakException>()),
      );
    });

    test('does not flag near-miss shapes or form-like text', () {
      final threeKeys = <String, Object?>{
        'action': '/a',
        'fields': <String, Object?>{'x': 'y'},
        'extra': 1,
      };
      final nonStringAction = <String, Object?>{
        'action': 1,
        'fields': <String, Object?>{'x': 'y'},
      };
      final text = <String, Object?>{
        'script': 'jsfcljs(document.forms[0], ...)',
        'login': 'user.login',
        'state': 'javax.faces.ViewState',
        'shape': '{action,fields}',
        'nested': <Object?>['jsfcljs', 'user.login'],
      };

      for (final payload in [threeKeys, nonStringAction, text]) {
        expect(containsFormFields(payload), isFalse);
        expect(() => assertNoFormFields(payload), returnsNormally);
      }
    });

    test('portal news keeps jsfcljs and user.login text unchanged', () {
      const codec = PortalNewsListCodec();
      final description = 'Os termos jsfcljs e user.login são apenas texto.';
      final values = <PortalNews>[buildNews(description: description)];

      final encoded = codec.encode(values);
      expect(() => assertNoFormFields(encoded), returnsNormally);

      final decoded = codec.decode(encoded);
      expect(decoded.single.description, description);
    });
  });

  group('strict decoding', () {
    final emptyMapDecoders = <String, void Function()>{
      'ProfileCodec': () => const ProfileCodec().decode(<String, Object?>{}),
      'EnrollmentListCodec': () =>
          const EnrollmentListCodec().decode(<String, Object?>{}),
      'ScheduleListCodec': () =>
          const ScheduleListCodec().decode(<String, Object?>{}),
      'CourseSectionsCodec': () =>
          const CourseSectionsCodec().decode(<String, Object?>{}),
      'PortalNewsListCodec': () =>
          const PortalNewsListCodec().decode(<String, Object?>{}),
      'ActivitiesCodec': () =>
          const ActivitiesCodec().decode(<String, Object?>{}),
      'AcademicSummaryCodec': () =>
          const AcademicSummaryCodec().decode(<String, Object?>{}),
      'AttendanceCodec': () =>
          const AttendanceCodec().decode(<String, Object?>{}),
      'GradesCodec': () => const GradesCodec().decode(<String, Object?>{}),
    };

    for (final entry in emptyMapDecoders.entries) {
      test('${entry.key} rejects an empty map with CacheCodecException', () {
        expect(entry.value, throwsA(isA<CacheCodecException>()));
      });
    }

    test('wrong-typed fields throw CacheCodecException', () {
      const grades = GradesCodec();
      final gradesJson = grades.encode(
        buildGradeComponent(
          units: [
            buildUnit(assessments: [buildAssessment(grade: 6.75)]),
          ],
        ),
      )..['year'] = 'x';

      expect(
        () => grades.decode(gradesJson),
        throwsA(isA<CacheCodecException>()),
      );

      const profile = ProfileCodec();
      final profileJson = profile.encode(buildProfile())..['username'] = 42;

      expect(
        () => profile.decode(profileJson),
        throwsA(isA<CacheCodecException>()),
      );
    });

    test('canonicalJson is order-independent and rejects bad values', () {
      final first = <String, Object?>{
        'a': 1,
        'b': <String, Object?>{'x': 1, 'y': 2},
      };
      final second = <String, Object?>{
        'b': <String, Object?>{'y': 2, 'x': 1},
        'a': 1,
      };

      expect(canonicalJson(first), canonicalJson(second));
      expect(digestOf(first), digestOf(second));

      final intKey = <Object?, Object?>{1: 'x'};
      expect(() => canonicalJson(intKey), throwsA(isA<CacheCodecException>()));
      expect(
        () => canonicalJson(double.nan),
        throwsA(isA<CacheCodecException>()),
      );
    });

    test('numeric helpers preserve exact string and int/double forms', () {
      expect(encodeNum(0.333), '0.333');
      expect(encodeNum(-0.0), '-0.0');
      expect(decodeNum('10', 'x'), isA<int>());
      expect(decodeNum('10.0', 'x'), isA<double>());
      expect(() => decodeInt(1.0, 'x'), throwsA(isA<CacheCodecException>()));
    });
  });
}

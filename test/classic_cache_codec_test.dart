import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:student_portal/data/classic/classic_cache_codec.dart';
import 'package:student_portal/models.dart';

void main() {
  group('ClassicCacheCodec timetable and enrollment snapshots', () {
    test('round-trips enrollment identity and academic period', () {
      const enrollments = [
        Enrollment(
          enrollmentNumber: 202612345,
          studentId: 9876,
          course: 'Análise e Desenvolvimento de Sistemas',
          year: 2026,
          term: 2,
        ),
      ];

      final restored = ClassicCacheCodec.decodeEnrollments(
        ClassicCacheCodec.encodeEnrollments(enrollments),
      );

      expect(restored, hasLength(1));
      expect(restored.single.studentId, 9876);
      expect(restored.single.enrollmentNumber, 202612345);
      expect(restored.single.course, contains('Desenvolvimento'));
      expect(restored.single.year, 2026);
      expect(restored.single.term, 2);
    });

    test('round-trips weekly schedule classes and their locations', () {
      const schedule = [
        ScheduleDay(
          weekday: 2,
          weekdayLabel: 'Segunda-feira',
          classes: [
            ClassSession(
              courseName: 'Programação Mobile',
              active: true,
              location: 'Lab 03',
              start: '18:30',
              end: '20:10',
              order: 1,
            ),
            ClassSession(
              courseName: 'Banco de Dados',
              active: true,
              location: 'Sala C104',
              start: '20:20',
              end: '22:00',
              order: 2,
            ),
          ],
        ),
      ];

      final restored = ClassicCacheCodec.decodeSchedule(
        ClassicCacheCodec.encodeSchedule(schedule),
      );

      expect(restored, hasLength(1));
      expect(restored.single.weekday, 2);
      expect(restored.single.weekdayLabel, 'Segunda-feira');
      expect(restored.single.classes, hasLength(2));
      expect(restored.single.classes.first.courseName, 'Programação Mobile');
      expect(restored.single.classes.first.location, 'Lab 03');
      expect(restored.single.classes.last.start, '20:20');
    });
  });

  group('ClassicCacheCodec per-class snapshots', () {
    test('round-trips lesson content but strips JSF attachment commands', () {
      final lesson = LessonPlanEntry(
        title: 'Introdução',
        content: 'Conteúdo da aula',
        dateText: '12/12/2026',
        start: DateTime(2026, 12, 12),
        attachments: [
          Attachment(
            name: 'material.pdf',
            command: JsfForm(
              action: Uri.parse('https://sigaa.ifsc.edu.br/submit'),
              fields: const {
                'javax.faces.ViewState': 'must-not-be-persisted',
                'id': 'session-bound-command',
              },
            ),
          ),
        ],
      );

      final encoded = ClassicCacheCodec.encodeLessons([lesson]);
      final serialized = jsonEncode(encoded);
      final restored = ClassicCacheCodec.decodeLessons(encoded);

      expect(serialized, isNot(contains('javax.faces.ViewState')));
      expect(serialized, isNot(contains('session-bound-command')));
      expect(restored.single.content, 'Conteúdo da aula');
      expect(restored.single.attachments.single.name, 'material.pdf');
      expect(restored.single.attachments.single.command, isNull);
    });

    test('round-trips class participants and role', () {
      final page = ParticipantsPage(
        teachers: [
          Participant(
            name: 'Docente',
            role: ParticipantRole.teacher,
            photo: Uri.parse('https://sigaa.ifsc.edu.br/verFoto?id=private-key'),
            education: 'Mestre',
          ),
        ],
        students: [
          Participant(name: 'Estudante', role: ParticipantRole.student),
        ],
      );

      final encoded = ClassicCacheCodec.encodeParticipants(page);
      final restored = ClassicCacheCodec.decodeParticipants(encoded);

      expect(jsonEncode(encoded), isNot(contains('private-key')));
      expect(restored.teachers.single.name, 'Docente');
      expect(restored.teachers.single.role, ParticipantRole.teacher);
      expect(restored.teachers.single.photo, isNull);
      expect(restored.students.single.role, ParticipantRole.student);
    });

    test('round-trips class news without retaining its JSF opener', () {
      final item = CourseNews(
        id: '42',
        title: 'Alteração de sala',
        dateText: '14/12/2026',
        openForm: JsfForm(
          action: Uri.parse('https://sigaa.ifsc.edu.br/news'),
          fields: const {'javax.faces.ViewState': 'temporary'},
        ),
      );

      final encoded = ClassicCacheCodec.encodeCourseNews([item]);
      final restored = ClassicCacheCodec.decodeCourseNews(encoded);

      expect(jsonEncode(encoded), isNot(contains('javax.faces.ViewState')));
      expect(restored.single.title, 'Alteração de sala');
      expect(restored.single.openForm, isNull);
    });

    test('round-trips task list as read-only data without delivery forms', () {
      final task = Task(
        title: 'Relatório',
        description: 'Enviar o relatório',
        dateText: '10/12/2026',
        hasGrade: true,
        isGroupTask: false,
        submitted: false,
        canSubmit: true,
        isPastDeadline: false,
        status: TaskStatus.pending,
        openSubmissionForm: JsfForm(
          action: Uri.parse('https://sigaa.ifsc.edu.br/task'),
          fields: const {'javax.faces.ViewState': 'temporary'},
        ),
      );

      final encoded = ClassicCacheCodec.encodeTasks([task]);
      final restored = ClassicCacheCodec.decodeTasks(encoded);

      expect(jsonEncode(encoded), isNot(contains('javax.faces.ViewState')));
      expect(restored.single.title, 'Relatório');
      expect(restored.single.status, TaskStatus.pending);
      expect(restored.single.canSubmit, isTrue);
      expect(restored.single.openSubmissionForm, isNull);
    });

    test('round-trips quiz list as read-only data without answer forms', () {
      final quiz = Quiz(
        title: 'Avaliação 1',
        startText: '12/12/2026 08:00',
        endText: '19/12/2026 22:00',
        submitted: false,
        canRespond: true,
        isPastDeadline: false,
        status: QuizStatus.available,
        openAnswersForm: JsfForm(
          action: Uri.parse('https://sigaa.ifsc.edu.br/quiz'),
          fields: const {'javax.faces.ViewState': 'temporary'},
        ),
      );

      final encoded = ClassicCacheCodec.encodeQuizzes([quiz]);
      final restored = ClassicCacheCodec.decodeQuizzes(encoded);

      expect(jsonEncode(encoded), isNot(contains('javax.faces.ViewState')));
      expect(restored.single.title, 'Avaliação 1');
      expect(restored.single.status, QuizStatus.available);
      expect(restored.single.openAnswersForm, isNull);
    });

    test('represents a class with no attendance page distinctly from a miss', () {
      final encoded = ClassicCacheCodec.encodeAbsences(null);

      expect(encoded['unavailable'], isTrue);
      expect(ClassicCacheCodec.decodeAbsences(encoded), isNull);
    });
  });
}

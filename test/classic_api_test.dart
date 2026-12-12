// ClassicApi orchestration over a fake HTML source: same code path the
// WebView runs in production, fed with saved fixtures (no network).

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import 'package:student_portal/data/classic/classic.dart';
import 'package:student_portal/data/classic/classic_grade_recovery.dart';
import 'package:student_portal/models.dart';

import 'classic_fixtures.dart';

String gradeCourseBase() => fixture('course_base.html').replaceFirst(
  '/sigaa/ensino/turma/consultar_turma.jsf',
  '/sigaa/ava/index.jsf',
);

String fixtureCourseSectionId() =>
    parseCourseSections(parseDocument(fixture('portal.html')))
        .first
        .courseSectionId;

void main() {
  late FakeClassicSource fake;
  late ClassicApi api;

  setUp(() {
    fake = FakeClassicSource();
    api = ClassicApi(fake);
  });

  group('portal', () {
    test('courseSections() parses the class list', () async {
      fake.onGet(ClassicApi.portalPath, fixture('portal.html'));
      final courseSections = await api.courseSections();
      expect(courseSections, isNotEmpty);
      expect(courseSections.first.name, isNotEmpty);
    });

    test(
      'academicSummary() parses the profile sections from the portal',
      () async {
        fake.onGet(ClassicApi.portalPath, fixture('portal.html'));
        final summary = await api.academicSummary();
        expect(summary.indices, isNotEmpty);
        expect(
          summary.integralization?.percentComplete,
          inInclusiveRange(0, 100),
        );
        expect(fake.log, ['GET ${ClassicApi.portalPath}']);
      },
    );

    test('portalNews() parses the news arrays', () async {
      fake.onGet(ClassicApi.portalPath, fixture('portal.html'));
      final items = await api.portalNews();
      expect(items, isNotEmpty);
    });

    test('portalNewsDetail() fetches the full story for one preview', () async {
      final item = parsePortalNews(fixture('portal.html')).first;
      final path =
          '${ClassicApi.portalNewsDetailPath}?id=${item.id}&ajaxRequest=true';
      fake.onGet(path, fixture('portal_news_detail.html'));

      final detail = await api.portalNewsDetail(item);

      expect(
        detail.content,
        contains('Rest of the story that the preview cut off.'),
      );
      expect(fake.log, ['GET $path']);
    });
  });

  group('grades', () {
    test(
      'collects grouped evaluations from each class Ver Notas report',
      () async {
        fake.onGet(ClassicApi.portalPath, fixture('grades_portal.html'));
        fake.onGet(ClassicApi.coursesPath, fixture('turmas.html'));
        fake.onPost('/sigaa/portais/discente/turmas.jsf', gradeCourseBase());
        fake.onPost('/sigaa/ava/index.jsf', fixture('grades.html'));

        final grades = await api.gradeComponents();

        expect(grades, isNotEmpty);
        expect(
          grades.every((grade) => grade.description.trim().isNotEmpty),
          isTrue,
        );
        // No special columns in this report: nothing replaces the app's own
        // calculation and no unit is a recovery row.
        expect(grades.every((grade) => grade.finalResult == null), isTrue);
        expect(
          grades.every((grade) => grade.units.every((u) => !u.isRecovery)),
          isTrue,
        );
        expect(fake.log, [
          'GET ${ClassicApi.portalPath}',
          'GET ${ClassicApi.coursesPath}',
          'POST /sigaa/portais/discente/turmas.jsf',
          'POST /sigaa/ava/index.jsf',
        ]);
      },
    );

    test('reports per-class progress while collecting reports', () async {
      fake.onGet(ClassicApi.portalPath, fixture('grades_portal.html'));
      fake.onGet(ClassicApi.coursesPath, fixture('turmas.html'));
      fake.onPost('/sigaa/portais/discente/turmas.jsf', gradeCourseBase());
      fake.onPost('/sigaa/ava/index.jsf', fixture('grades.html'));

      final events = <GradesLoadProgress>[];
      final loaded = <GradeComponent>[];
      final result = await api.gradeComponents(
        onProgress: events.add,
        onGradeLoaded: (id, grade) => loaded.add(grade),
      );

      expect(events, isNotEmpty);
      expect(events.first.completed, 0);
      expect(events.first.total, greaterThan(0));
      expect(events.any((event) => event.currentSubject != null), isTrue);
      expect(events.last.completed, events.last.total);
      expect(loaded, isNotEmpty);
      expect(loaded, hasLength(result.length));
    });

    test(
      '"Resultado Final" and "Recuperação" are not ordinary units',
      () async {
        fake.onGet(ClassicApi.portalPath, fixture('grades_portal.html'));
        fake.onGet(ClassicApi.coursesPath, fixture('turmas.html'));
        fake.onPost('/sigaa/portais/discente/turmas.jsf', gradeCourseBase());
        fake.onPost('/sigaa/ava/index.jsf', fixture('grades_recovery.html'));

        final component = (await api.gradeComponents()).single;

        // The two real units, in order, keep SIGAA's own values.
        expect(
          component.units.where((u) => !u.isRecovery).map((u) => u.grade),
          [4, 7],
        );
        expect(component.units.map((u) => u.isRecovery), [false, false, true]);
        // "Resultado Final" is stored on its own, never as a unit.
        expect(component.finalResult, 9);
        expect(component.officialAverage, 5);
        expect(component.units, hasLength(3));
        expect(component.units.last.grade, 8);
      },
    );

    test('excludes historic classes not shown on the current portal', () async {
      fake.onGet(ClassicApi.portalPath, fixture('grades_portal.html'));
      fake.onGet(ClassicApi.coursesPath, fixture('turmas_history.html'));
      fake.onPost('/sigaa/portais/discente/turmas.jsf', gradeCourseBase());
      fake.onPost(
        '/sigaa/portais/discente/turmas.jsf',
        gradeCourseBase().replaceFirst('TEST101', 'TEST202'),
      );
      fake.onPost('/sigaa/ava/index.jsf', fixture('grades.html'));
      fake.onPost(
        '/sigaa/ava/index.jsf',
        fixture('grades.html').replaceFirst('TEST101', 'TEST202'),
      );

      final grades = await api.gradeComponents();
      final currentSections = parseCourseSections(
        parseDocument(fixture('grades_portal.html')),
      );

      expect(grades.length, currentSections.length);
      expect(grades, isNotEmpty);
    });

    test('rejects a grade report returned for a different class', () async {
      fake.onGet(ClassicApi.portalPath, fixture('grades_portal.html'));
      fake.onGet(ClassicApi.coursesPath, fixture('turmas.html'));
      fake.onPost('/sigaa/portais/discente/turmas.jsf', gradeCourseBase());
      fake.onPost(
        '/sigaa/ava/index.jsf',
        fixture('grades.html').replaceFirst('TEST101', 'OTHER999'),
      );

      // The wrong-course report is still rejected — it is never parsed into a
      // grade. It is now reported per subject instead of aborting the batch,
      // so the other subjects can still load.
      final failures = <ClassicGradeFailure>[];
      final grades = await api.gradeComponents(onSubjectFailed: failures.add);

      expect(grades, isEmpty);
      expect(failures, hasLength(1));
      expect(failures.single.error, isA<ClassicFormatException>());
      expect(
        failures.single.kind,
        anyOf(
          ClassicGradeFailureKind.wrongCourse,
          ClassicGradeFailureKind.format,
        ),
      );
    });

    test(
      'reopens the class and retries once when SIGAA returns stale grades',
      () async {
        fake.onGet(ClassicApi.portalPath, fixture('grades_portal.html'));
        fake.onGet(ClassicApi.coursesPath, fixture('turmas.html'));
        fake.onPost('/sigaa/portais/discente/turmas.jsf', gradeCourseBase());
        fake.onPost('/sigaa/portais/discente/turmas.jsf', gradeCourseBase());
        fake.onPost(
          '/sigaa/ava/index.jsf',
          fixture('grades.html').replaceFirst('TEST101', 'OTHER999'),
        );
        fake.onPost('/sigaa/ava/index.jsf', fixture('grades.html'));

        final grades = await api.gradeComponents();

        expect(grades, isNotEmpty);
        expect(
          fake.log
              .where((entry) => entry == 'POST /sigaa/ava/index.jsf')
              .length,
          2,
        );
      },
    );

    // === New C2 regression tests (coordinated contracts) ===

    test('submenu response with mismatched courseCode is rejected (absences returns other course)', () async {
      // Open course A's base page, then request absences which returns course B's page.
      fake.onGet(ClassicApi.portalPath, fixture('portal.html'));
      fake.onPost(
        '/sigaa/portais/discente/discente.jsf',
        fixture('course_base_a.html'), // Course A: TEST101
      );
      fake.onPost(
        '/sigaa/ensino/turma/consultar_turma.jsf',
        fixture('attendance.html')
            .replaceFirst('TEST101', 'TEST102'), // Course B: TEST102
      );

      final doc = await api.openCourseSection(fixtureCourseSectionId());
      await expectLater(
        api.absences(doc),
        throwsA(isA<ClassicWrongCourseException>()),
      );
    });

    test('expected courseCode is passed through submenu operations (participants/absences/courseNews/tasks/quizzes)', () async {
      // We verify the guard is active by having each submenu return a mismatched courseCode
      // and expecting ClassicWrongCourseException.
      // The test queues POST responses for each submenu call to a different course's fixture.

      // 1) participants() -> returns course B's participants page
      fake.onGet(ClassicApi.portalPath, fixture('portal.html'));
      fake.onPost(
        '/sigaa/portais/discente/discente.jsf',
        fixture('course_base_a.html'),
      );
      fake.onPost(
        '/sigaa/ensino/turma/consultar_turma.jsf',
        fixture('participants.html').replaceFirst('TEST101', 'TEST102'),
      );
      final doc = await api.openCourseSection(fixtureCourseSectionId());
      await expectLater(
        api.participants(doc),
        throwsA(isA<ClassicWrongCourseException>()),
      );
      fake.log.clear();

      // 2) absences() -> returns course B's attendance page
      fake.onPost(
        '/sigaa/portais/discente/discente.jsf',
        fixture('course_base_a.html'),
      );
      fake.onPost(
        '/sigaa/ensino/turma/consultar_turma.jsf',
        fixture('attendance.html').replaceFirst('TEST101', 'TEST102'),
      );
      final doc2 = await api.openCourseSection(fixtureCourseSectionId());
      await expectLater(
        api.absences(doc2),
        throwsA(isA<ClassicWrongCourseException>()),
      );
      fake.log.clear();

      // 3) courseNews() -> returns course B's news page
      fake.onPost(
        '/sigaa/portais/discente/discente.jsf',
        fixture('course_base_a.html'),
      );
      fake.onPost(
        '/sigaa/ensino/turma/consultar_turma.jsf',
        fixture('news.html').replaceFirst('TEST101', 'TEST102'),
      );
      final doc3 = await api.openCourseSection(fixtureCourseSectionId());
      await expectLater(
        api.courseNews(doc3),
        throwsA(isA<ClassicWrongCourseException>()),
      );
      fake.log.clear();

      // 4) tasks() -> returns course B's tasks page
      fake.onPost(
        '/sigaa/portais/discente/discente.jsf',
        fixture('course_base_a.html'),
      );
      fake.onPost(
        '/sigaa/ensino/turma/consultar_turma.jsf',
        fixture('tasks.html').replaceFirst('TEST101', 'TEST102'),
      );
      final doc4 = await api.openCourseSection(fixtureCourseSectionId());
      await expectLater(
        api.tasks(doc4),
        throwsA(isA<ClassicWrongCourseException>()),
      );
      fake.log.clear();

      // 5) quizzes() -> returns course B's quizzes page
      fake.onPost(
        '/sigaa/portais/discente/discente.jsf',
        fixture('course_base_a.html'),
      );
      fake.onPost(
        '/sigaa/ensino/turma/consultar_turma.jsf',
        fixture('quizzes.html').replaceFirst('TEST101', 'TEST102'),
      );
      final doc5 = await api.openCourseSection(fixtureCourseSectionId());
      await expectLater(
        api.quizzes(doc5),
        throwsA(isA<ClassicWrongCourseException>()),
      );
    });

    test('lessons toggle POST receives expectedCourseCode (paged lesson fixture -> toggle response mismatched -> rejected)', () async {
      fake.onGet(ClassicApi.portalPath, fixture('portal.html'));
      fake.onPost(
        '/sigaa/portais/discente/discente.jsf',
        fixture('course_base_a.html'), // Course A
      );
      // First POST to lessons returns paginated view for course A
      fake.onPost(
        '/sigaa/ensino/turma/consultar_turma.jsf',
        fixture('paginated_lessons.html'),
      );
      // Toggle POST returns the list view but for course B (mismatched)
      fake.onPost(
        '/sigaa/ensino/turma/consultar_turma.jsf',
        fixture('lessons.html').replaceFirst('TEST101', 'TEST102'),
      );

      final doc = await api.openCourseSection(fixtureCourseSectionId());
      await expectLater(
        api.lessons(doc),
        throwsA(isA<ClassicWrongCourseException>()),
      );
    });

    test('lessons initial submenu rejects a mismatched courseCode', () async {
      fake.onGet(ClassicApi.portalPath, fixture('portal.html'));
      fake.onPost(
        '/sigaa/portais/discente/discente.jsf',
        fixture('course_base_a.html'), // Course A
      );
      // The initial Principal submenu answers with course B's page.
      fake.onPost(
        '/sigaa/ensino/turma/consultar_turma.jsf',
        fixture('paginated_lessons.html').replaceFirst('TEST101', 'TEST102'),
      );

      final doc = await api.openCourseSection(fixtureCourseSectionId());
      await expectLater(
        api.lessons(doc),
        throwsA(isA<ClassicWrongCourseException>()),
      );
    });

    test('wrong-course grade response triggers cache invalidation + fresh listing (GET coursesPath twice, turmas POST twice)', () async {
      // Two course sections in the portal
      fake.onGet(ClassicApi.portalPath, fixture('grades_portal.html'));
      // First listing fetch
      fake.onGet(ClassicApi.coursesPath, fixture('turmas_two_current.html'));
      // First turmas POST for section A
      fake.onPost('/sigaa/portais/discente/turmas.jsf', gradeCourseBase());
      // Grade report returns wrong course (OTHER999)
      fake.onPost(
        '/sigaa/ava/index.jsf',
        fixture('grades.html').replaceFirst('TEST101', 'OTHER999'),
      );
      // Fresh listing fetch (after invalidateCache)
      fake.onGet(ClassicApi.coursesPath, fixture('turmas_two_current.html'));
      // Retry turmas POST for same section A
      fake.onPost('/sigaa/portais/discente/turmas.jsf', gradeCourseBase());
      // Correct grade report
      fake.onPost('/sigaa/ava/index.jsf', fixture('grades.html'));

      final failures = <ClassicGradeFailure>[];
      await api.gradeComponents(onSubjectFailed: failures.add);

      // Verify: GET coursesPath happened twice, POST turmas.jsf happened twice
      final getCoursesCount = fake.log
          .where((entry) => entry == 'GET ${ClassicApi.coursesPath}')
          .length;
      final postTurmasCount = fake.log
          .where((entry) => entry == 'POST /sigaa/portais/discente/turmas.jsf')
          .length;
      expect(getCoursesCount, 2);
      expect(postTurmasCount, 2);
    });

    test('original courseSectionId reconstructed correctly (retried POST carries original idTurma)', () async {
      fake.onGet(ClassicApi.portalPath, fixture('grades_portal.html'));
      fake.onGet(ClassicApi.coursesPath, fixture('turmas_two_current.html'));
      fake.onPost('/sigaa/portais/discente/turmas.jsf', gradeCourseBase());
      fake.onPost(
        '/sigaa/ava/index.jsf',
        fixture('grades.html').replaceFirst('TEST101', 'OTHER999'),
      );
      fake.onGet(ClassicApi.coursesPath, fixture('turmas_two_current.html'));
      fake.onPost('/sigaa/portais/discente/turmas.jsf', gradeCourseBase());
      fake.onPost('/sigaa/ava/index.jsf', fixture('grades.html'));

      final failures = <ClassicGradeFailure>[];
      await api.gradeComponents(onSubjectFailed: failures.add);

      // Both turmas POSTs should have the same idTurma (fixture-section-a)
      // The form field from the onclick is 'formTurmas:open', not 'formTurmas'
      final turmasPosts = fake.postFieldsLog
          .where(
            (fields) => fields.any(
              (f) => f.key == 'formTurmas:open' && f.value == 'formTurmas:open',
            ),
          )
          .toList();
      expect(turmasPosts, hasLength(2));
      for (final fields in turmasPosts) {
        final idTurma = fields.firstWhere((f) => f.key == 'idTurma').value;
        expect(idTurma, 'fixture-section-a');
      }
    });

    test('wrong-course retry happens at most once (two wrong-course grade reports -> no third POST / returns failure)', () async {
      fake.onGet(ClassicApi.portalPath, fixture('grades_portal.html'));
      fake.onGet(ClassicApi.coursesPath, fixture('turmas.html'));
      fake.onPost('/sigaa/portais/discente/turmas.jsf', gradeCourseBase());
      // First wrong-course report
      fake.onPost(
        '/sigaa/ava/index.jsf',
        fixture('grades.html').replaceFirst('TEST101', 'OTHER999'),
      );
      // Retry with fresh listing
      fake.onGet(ClassicApi.coursesPath, fixture('turmas.html'));
      fake.onPost('/sigaa/portais/discente/turmas.jsf', gradeCourseBase());
      // Second wrong-course report (still wrong) -> should fail, no third retry
      fake.onPost(
        '/sigaa/ava/index.jsf',
        fixture('grades.html').replaceFirst('TEST101', 'OTHER999'),
      );

      final failures = <ClassicGradeFailure>[];
      final grades = await api.gradeComponents(onSubjectFailed: failures.add);

      expect(grades, isEmpty);
      expect(failures, hasLength(1));
      expect(failures.single.kind, ClassicGradeFailureKind.wrongCourse);
      // Only two POSTs to ava/index.jsf (first + retry), not three
      final postGradesCount = fake.log
          .where((entry) => entry == 'POST /sigaa/ava/index.jsf')
          .length;
      expect(postGradesCount, 2);
    });

    test('missing section in fresh listing does not substitute another section (original wrong-course failure preserved)', () async {
      // Fresh listing omits the section that failed; the retry should not
      // pick a different section and the original failure is reported.
      fake.onGet(ClassicApi.portalPath, fixture('grades_portal.html'));
      fake.onGet(ClassicApi.coursesPath, fixture('turmas_two_current.html'));
      fake.onPost('/sigaa/portais/discente/turmas.jsf', gradeCourseBase());
      fake.onPost(
        '/sigaa/ava/index.jsf',
        fixture('grades.html').replaceFirst('TEST101', 'OTHER999'),
      );
      // Fresh listing has only section B (fixture-section-b), not section A
      fake.onGet(ClassicApi.coursesPath, fixture('turmas_single_b.html'));
      // No retry POST for section A because it's missing from fresh listing

      final failures = <ClassicGradeFailure>[];
      final grades = await api.gradeComponents(onSubjectFailed: failures.add);

      expect(grades, isEmpty);
      expect(failures, hasLength(1));
      expect(failures.single.kind, ClassicGradeFailureKind.wrongCourse);
      // Only one turmas POST (no retry for missing section)
      final postTurmasCount = fake.log
          .where((entry) => entry == 'POST /sigaa/portais/discente/turmas.jsf')
          .length;
      expect(postTurmasCount, 1);
    });

    test('second wrong-course result fails rather than retrying indefinitely', () async {
      // This is essentially the same as "wrong-course retry happens at most once"
      // but spelled out as a distinct assertion: after the internal retry, a second
      // wrong-course throws rather than scheduling another retry. The outer attempt
      // count remains 1 because the wrong-course retry happens inside
      // _gradeReportForTarget, not via the outer retry loop.
      fake.onGet(ClassicApi.portalPath, fixture('grades_portal.html'));
      fake.onGet(ClassicApi.coursesPath, fixture('turmas.html'));
      fake.onPost('/sigaa/portais/discente/turmas.jsf', gradeCourseBase());
      fake.onPost(
        '/sigaa/ava/index.jsf',
        fixture('grades.html').replaceFirst('TEST101', 'OTHER999'),
      );
      fake.onGet(ClassicApi.coursesPath, fixture('turmas.html'));
      fake.onPost('/sigaa/portais/discente/turmas.jsf', gradeCourseBase());
      fake.onPost(
        '/sigaa/ava/index.jsf',
        fixture('grades.html').replaceFirst('TEST101', 'OTHER999'),
      );

      final failures = <ClassicGradeFailure>[];
      final grades = await api.gradeComponents(onSubjectFailed: failures.add);

      expect(grades, isEmpty);
      expect(failures, hasLength(1));
      expect(failures.single.kind, ClassicGradeFailureKind.wrongCourse);
      // Outer attempt count is 1 (the wrong-course retry is internal to
      // _gradeReportForTarget). Verify exactly two grade report POSTs occurred.
      expect(failures.single.attempts, 1);
      final postGradesCount = fake.log
          .where((entry) => entry == 'POST /sigaa/ava/index.jsf')
          .length;
      expect(postGradesCount, 2);
    });
  });

  group('class flow', () {
    test(
      'openCourseSection posts the portal command link and validates',
      () async {
        fake.onGet(ClassicApi.portalPath, fixture('portal.html'));
        fake.onPost(
          '/sigaa/portais/discente/discente.jsf',
          fixture('course_base.html'),
        );
        final doc = await api.openCourseSection(fixtureCourseSectionId());
        expect(courseCodeLine(doc), isNotEmpty);
        expect(fake.log, [
          'GET ${ClassicApi.portalPath}',
          'POST /sigaa/portais/discente/discente.jsf',
        ]);
      },
    );

    test(
      'openCourseSection rejects an answer that is not a class page',
      () async {
        fake.onGet(ClassicApi.portalPath, fixture('portal.html'));
        fake.onPost(
          '/sigaa/portais/discente/discente.jsf',
          fixture('portal.html'), // no #linkCodigoTurma
        );
        await expectLater(
          api.openCourseSection(fixtureCourseSectionId()),
          throwsA(isA<ClassicFormatException>()),
        );
      },
    );

    test(
      'openCourseSection retries with the canonical class-list form',
      () async {
        fake.onGet(ClassicApi.portalPath, fixture('grades_portal.html'));
        fake.onPost(
          '/sigaa/portais/discente/discente.jsf',
          fixture('grades_portal.html'), // stale portal form response
        );
        fake.onGet(ClassicApi.coursesPath, fixture('turmas.html'));
        fake.onPost(
          '/sigaa/portais/discente/turmas.jsf',
          fixture('course_base.html'),
        );

        final doc = await api.openCourseSection(fixtureCourseSectionId());

        expect(courseCodeLine(doc), isNotEmpty);
        expect(fake.log, [
          'GET ${ClassicApi.portalPath}',
          'POST /sigaa/portais/discente/discente.jsf',
          'GET ${ClassicApi.coursesPath}',
          'POST /sigaa/portais/discente/turmas.jsf',
        ]);
      },
    );

    test('lessons() reads the list view directly', () async {
      fake.onPost(
        '/sigaa/ensino/turma/consultar_turma.jsf',
        fixture('lessons.html'),
      );
      final doc = parseDocument(fixture('course_base.html'));
      final lessons = await api.lessons(doc);
      expect(lessons, isNotEmpty);
      expect(fake.log, hasLength(1)); // single submenu POST, no toggle
    });

    test('lessons() toggles a paginated page to the list view', () async {
      fake.onPost(
        '/sigaa/ensino/turma/consultar_turma.jsf',
        fixture('paginated_lessons.html'),
      );
      fake.onPost(
        '/sigaa/ensino/turma/consultar_turma.jsf',
        fixture('lessons.html'),
      );
      final doc = parseDocument(fixture('course_base.html'));
      final lessons = await api.lessons(doc);
      expect(lessons, isNotEmpty);
      expect(fake.log, hasLength(2)); // submenu POST + view toggle POST
    });

    test('participants() and courseNews() route through the menu', () async {
      fake.onPost(
        '/sigaa/ensino/turma/consultar_turma.jsf',
        fixture('participants.html'),
      );
      fake.onPost(
        '/sigaa/ensino/turma/consultar_turma.jsf',
        fixture('news.html'),
      );
      final doc = parseDocument(fixture('course_base.html'));

      final participants = await api.participants(doc);
      expect(participants.teachers, isNotEmpty);
      expect(participants.students, isNotEmpty);

      final newsItems = await api.courseNews(doc);
      expect(newsItems, isNotEmpty);

      fake.onPost(
        '/sigaa/ensino/turma/noticia/consultar_noticias.jsf',
        fixture('news_detail.html'),
      );
      final detail = await api.newsDetail(newsItems.first);
      expect(detail.content.trim(), isNotEmpty);
    });

    test('tarefas() and questionarios() route through the menu', () async {
      fake.onPost(
        '/sigaa/ensino/turma/consultar_turma.jsf',
        fixture('tasks.html'),
      );
      fake.onPost(
        '/sigaa/ensino/turma/consultar_turma.jsf',
        fixture('quizzes.html'),
      );
      final doc = parseDocument(fixture('course_base.html'));

      final tasks = await api.tasks(doc);
      expect(tasks, isNotEmpty);

      final quizzes = await api.quizzes(doc);
      expect(quizzes, isNotEmpty);
    });

    test(
      'taskSubmission reads sent files and correction without delivery POST',
      () async {
        final tasks = parseTasks(
          parseDocument(fixture('tasks.html')),
          Uri.parse('https://sigaa.ifsc.edu.br'),
        );
        final submitted = tasks.firstWhere(
          (task) => task.viewSubmissionForm != null,
        );
        fake.onPost(
          '/sigaa/ensino/turma/tarefa/consultar_tarefa.jsf',
          fixture('task_submission.html'),
        );

        final details = await api.taskSubmission(submitted);
        expect(details.submittedFiles, isNotEmpty);
        expect(
          details.submittedFiles.every((file) => file.name.trim().isNotEmpty),
          isTrue,
        );
        expect(details.submittedFiles.single.uri.path, '/sigaa/verProducao');
        expect(details.submissionComments.trim(), isNotEmpty);
        expect(details.gradeText, isNotEmpty);
        expect(details.correctionComments, isNotEmpty);
        expect(details.correctionFiles, isNotEmpty);
        expect(
          details.correctionFiles.every((file) => file.name.trim().isNotEmpty),
          isTrue,
        );
        expect(fake.log, [
          'POST /sigaa/ensino/turma/tarefa/consultar_tarefa.jsf',
        ]);
      },
    );

    test(
      'a task with only a delivery control cannot open submission details',
      () async {
        final tasks = parseTasks(
          parseDocument(fixture('tasks.html')),
          Uri.parse('https://sigaa.ifsc.edu.br'),
        );
        final pending = tasks.firstWhere(
          (task) => task.openSubmissionForm != null,
        );

        await expectLater(
          api.taskSubmission(pending),
          throwsA(isA<ClassicFormatException>()),
        );
        expect(fake.log, isEmpty);
      },
    );

    test(
      'a course section without the menu entry is empty, not an error',
      () async {
        // parseSubmenu fails before any request — nothing is queued.
        final doc = parseDocument('<div class="menuTurma"></div>');
        expect(await api.tasks(doc), isEmpty);
        expect(await api.quizzes(doc), isEmpty);
        expect(fake.log, isEmpty);
      },
    );
  });

  group('session guards', () {
    test('expired session asks for a re-link', () async {
      fake.onGet(
        ClassicApi.portalPath,
        '<html><body>Sessão expirada. <a href="expirada.jsp">entrar</a></body></html>',
      );
      await expectLater(
        api.courseSections(),
        throwsA(isA<ClassicNeedsRelinkException>()),
      );
    });

    test('the login page also means re-link', () async {
      fake.onGet(
        ClassicApi.portalPath,
        '<form><input name="user.login"/></form>',
      );
      await expectLater(
        api.courseSections(),
        throwsA(isA<ClassicNeedsRelinkException>()),
      );
    });

    test('captcha answers surface as a classic error', () async {
      fake.onGet(
        ClassicApi.portalPath,
        '<html><body>Verificação captcha necessária!</body></html>',
      );
      await expectLater(api.courseSections(), throwsA(isA<ClassicException>()));
    });
  });

  group('attachment downloads', () {
    Attachment attachment(JsfForm command) =>
        Attachment(name: 'Slides.pdf', command: command);

    JsfForm command() => JsfForm(
      action: Uri.parse(
        'https://sigaa.ifsc.edu.br/sigaa/ensino/turma/aula_virtual.jsf',
      ),
      fields: const {'javax.faces.ViewState': 'j_id9'},
    );

    test(
      'downloadAttachment replays the command and returns the bytes',
      () async {
        final pdf = Uint8List.fromList('%PDF-1.4 conteúdo'.codeUnits);
        fake.onPostBytes('/sigaa/ensino/turma/aula_virtual.jsf', pdf);

        final bytes = await api.downloadAttachment(attachment(command()));

        expect(bytes, pdf);
        expect(fake.log, ['POST_BYTES /sigaa/ensino/turma/aula_virtual.jsf']);
      },
    );

    test('an HTML answer from a dead session asks for a re-link', () async {
      fake.onPostBytes(
        '/sigaa/ensino/turma/aula_virtual.jsf',
        utf8.encode('<html><form><input name="user.login"/></form></html>'),
      );
      await expectLater(
        api.downloadAttachment(attachment(command())),
        throwsA(isA<ClassicNeedsRelinkException>()),
      );
    });

    test('a real file is never mistaken for a dead session', () async {
      final bytes = Uint8List.fromList([
        ...'%PDF-1.4\n'.codeUnits,
        ...List.generate(64 * 1024, (i) => i % 256),
        // Marker past the inspected head window → no false alarm on a
        // large binary that happens to contain the words.
        ...utf8.encode('user.login'),
      ]);
      fake.onPostBytes('/sigaa/ensino/turma/aula_virtual.jsf', bytes);
      await expectLater(
        api.downloadAttachment(attachment(command())),
        completes,
      );
    });

    test('links without a download command are rejected', () async {
      await expectLater(
        api.downloadAttachment(
          Attachment(name: 'vídeo', link: Uri.parse('https://x')),
        ),
        throwsA(isA<ClassicFormatException>()),
      );
      expect(fake.log, isEmpty);
    });
  });

  group('existing task file downloads', () {
    test('GETs the signed read-only file URL as bytes', () async {
      final url = Uri.parse(
        'https://sigaa.ifsc.edu.br/sigaa/verProducao'
        '?idProducao=fixture-id&key=fixture-key',
      );
      final file = TaskSubmissionFile(name: 'correcao.pdf', uri: url);
      final pdf = Uint8List.fromList('%PDF-1.7 correction'.codeUnits);
      fake.onGetBytes(url.toString(), pdf);

      expect(await api.downloadTaskSubmissionFile(file), pdf);
      expect(fake.log, ['GET_BYTES /sigaa/verProducao']);
    });

    test('rejects a cross-origin submission file URL', () async {
      final file = TaskSubmissionFile(
        name: 'foreign.pdf',
        uri: Uri.parse('https://example.com/file.pdf'),
      );
      await expectLater(
        api.downloadTaskSubmissionFile(file),
        throwsA(isA<ClassicFormatException>()),
      );
      expect(fake.log, isEmpty);
    });
  });

  group('quiz flow', () {
    Quiz fixtureQuiz({required bool respond}) => parseQuizzes(
      parseDocument(fixture('quizzes.html')),
      api.origin,
    ).firstWhere((quiz) => quiz.canRespond == respond);

    Future<QuizAttempt> loadAttempt() async {
      final quiz = fixtureQuiz(respond: true);
      fake.onPost(
        quiz.openAnswersForm!.action.path,
        fixture('quiz_intro.html'),
      );
      final intro = await api.quizIntro(quiz);
      fake.onPost(intro.accessForm!.action.path, fixture('quiz_attempt.html'));
      return api.startQuizAttempt(intro);
    }

    test('starts a counted attempt only when explicitly asked', () async {
      final quiz = fixtureQuiz(respond: true);
      expect(fake.log, isEmpty);

      fake.onPost(
        quiz.openAnswersForm!.action.path,
        fixture('quiz_intro.html'),
      );
      final intro = await api.quizIntro(quiz);
      expect(intro.accessForm, isNotNull);
      expect(fake.log, ['POST ${quiz.openAnswersForm!.action.path}']);
    });

    test('sends every answer, including repeated checkbox names', () async {
      final attempt = await loadAttempt();
      fake.onPost(attempt.submitAction.path, fixture('quiz_result.html'));

      final result = await api.submitQuiz(attempt, [
        QuizAnswer(
          fieldName: 'form:dataTableQuestionario:0:unicaEscolha',
          values: ['fixture-option-b'],
        ),
        QuizAnswer(
          fieldName: 'form:dataTableQuestionario:1:multiplaEscolha',
          values: ['fixture-check-a', 'fixture-check-b'],
        ),
        QuizAnswer(
          fieldName: 'form:dataTableQuestionario:2:respostaTextual',
          text: 'Synthetic text answer',
        ),
      ]);

      expect(result!.scoreText, '100%');
      final sent = fake.postFieldsLog.last;
      expect(
        sent.any(
          (field) =>
              field.key == 'javax.faces.ViewState' && field.value == 'j_id9',
        ),
        isTrue,
      );
      expect(
        sent
            .where(
              (field) =>
                  field.key == 'form:dataTableQuestionario:1:multiplaEscolha',
            )
            .map((field) => field.value),
        ['fixture-check-a', 'fixture-check-b'],
      );
      expect(
        sent.any(
          (field) =>
              field.key == 'form:dataTableQuestionario:2:respostaTextual' &&
              field.value == 'Synthetic text answer',
        ),
        isTrue,
      );
      expect(
        sent.any(
          (field) =>
              field.key == 'form:enviarRespostas' && field.value == 'Enviar',
        ),
        isTrue,
      );
    });

    test(
      'blocks an attempt with unanswered questions before any POST',
      () async {
        final attempt = await loadAttempt();
        fake.log.clear();

        await expectLater(
          api.submitQuiz(attempt, const []),
          throwsA(isA<ClassicException>()),
        );
        expect(
          fake.log.where(
            (entry) => entry.contains('formResponderQuestionario.jsf'),
          ),
          isEmpty,
        );
      },
    );

    test('blocks sending a question type the app cannot answer', () async {
      final attempt = QuizAttempt(
        title: 'Synthetic Quiz',
        questions: [
          QuizQuestion(
            key: 'unsupported',
            number: 1,
            statement: 'Synthetic unsupported question',
            content: [],
            kind: QuizQuestionKind.unsupported,
            fieldName: '',
          ),
        ],
        submitAction: Uri.parse(
          'https://sigaa.ifsc.edu.br/sigaa/ava/QuestionarioTurma/'
          'formResponderQuestionario.jsf',
        ),
        baseFields: {},
        submitField: 'form:enviarRespostas',
        submitValue: 'Enviar',
      );
      await expectLater(
        api.submitQuiz(attempt, const []),
        throwsA(isA<ClassicException>()),
      );
      expect(fake.log, isEmpty);
    });

    test(
      'reads a submitted result without touching the answering form',
      () async {
        final quiz = fixtureQuiz(respond: false);
        fake.onPost(
          quiz.viewAnswersForm!.action.path,
          fixture('quiz_result.html'),
        );

        final result = await api.quizResult(quiz);

        expect(result.scoreText, '100%');
        expect(fake.log, ['POST ${quiz.viewAnswersForm!.action.path}']);
      },
    );

    test('rejects quiz images hosted outside SIGAA', () async {
      await expectLater(
        api.quizImage(Uri.parse('https://example.com/image.png')),
        throwsA(isA<ClassicException>()),
      );
      expect(fake.log, isEmpty);
    });
  });
}

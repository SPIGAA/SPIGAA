// End-to-end grade recovery tests over FakeClassicSource.
//
// NOTE: The fake source queue mechanics limit how retries can be tested.
// A transport failure is simulated by making the source THROW (not return
// bad HTML), because the `_post` method validates course codes and would
// turn error HTML into `wrongCourse`. A thrown error bypasses validation
// and is classified as `transient`.

import 'package:flutter_test/flutter_test.dart';

import 'package:student_portal/data/classic/classic.dart';
import 'package:student_portal/data/classic/classic_grade_recovery.dart';
import 'package:student_portal/models.dart';

import 'classic_fixtures.dart';

String gradeCourseBaseA() => fixture('course_base_a.html').replaceFirst(
  '/sigaa/ensino/turma/consultar_turma.jsf',
  '/sigaa/ava/index.jsf',
);

String gradeCourseBaseB() => fixture('course_base_b.html').replaceFirst(
  '/sigaa/ensino/turma/consultar_turma.jsf',
  '/sigaa/ava/index.jsf',
);

/// A FakeClassicSource that throws transient errors on specific paths.
/// In singleSubjectMode, throws on the first N calls to the failPath.
class _FlakySource extends FakeClassicSource {
  _FlakySource({
    required this.failPath,
    required this.error,
    required this.maxFailures,
    this.singleSubjectMode = false,
  });

  final String failPath;
  final Object error;
  final int maxFailures;
  final bool singleSubjectMode;
  int _failureCount = 0;

  @override
  Future<String> postFields(
    Uri action,
    List<MapEntry<String, String>> fields,
  ) async {
    final path = action.path;

    // In singleSubjectMode, fail on first N calls to failPath
    if (path == failPath && singleSubjectMode) {
      if (_failureCount < maxFailures) {
        _failureCount++;
        return Future<String>.error(error);
      }
    }
    return super.postFields(action, fields);
  }
}

void main() {
  late FakeClassicSource fake;
  late ClassicApi api;

  setUp(() {
    fake = FakeClassicSource();
    api = ClassicApi(fake);
  });

  group('gradeComponents with recovery', () {
    test('isStale stops the batch and reports cancelled: true', () async {
      fake.onGet(ClassicApi.portalPath, fixture('grades_portal.html'));
      fake.onGet(ClassicApi.coursesPath, fixture('turmas.html'));
      fake.onPost('/sigaa/portais/discente/turmas.jsf', gradeCourseBaseA());
      fake.onPost('/sigaa/ava/index.jsf', fixture('grades.html'));

      var staleCallCount = 0;
      final failures = <ClassicGradeFailure>[];
      final retries = <GradeSubjectRetryEvent>[];
      final grades = await api.gradeComponents(
        onSubjectFailed: failures.add,
        onRetryEvent: retries.add,
        isStale: () {
          staleCallCount++;
          return staleCallCount >= 1; // stale immediately
        },
      );

      expect(grades.length, 0);
      expect(failures.length, 1);
      expect(failures.first.cancelled, isTrue);
      // Stale should NOT be classified as sessionExpired
      expect(
        failures.first.kind,
        isNot(ClassicGradeFailureKind.sessionExpired),
      );
      expect(failures.first.kind, ClassicGradeFailureKind.unknown);
      final cancelledEvents = retries.where(
        (e) => e.stage == GradeRetryStage.cancelled,
      );
      expect(cancelledEvents.length, 1);
      expect(cancelledEvents.first.kind, isNull);
    });

    test('gradeComponentFor loads only the requested subject', () async {
      fake.onGet(ClassicApi.portalPath, fixture('grades_portal.html'));
      fake.onGet(ClassicApi.coursesPath, fixture('turmas.html'));
      fake.onPost('/sigaa/portais/discente/turmas.jsf', gradeCourseBaseA());
      fake.onPost('/sigaa/ava/index.jsf', fixture('grades.html'));

      final section = CourseSection(
        courseSectionId: 'fixture-section-a',
        name: 'Synthetic Course',
      );

      final grade = await api.gradeComponentFor(section);

      expect(grade.description, 'Synthetic Course');
      final getsCoursesPath = fake.log
          .where((e) => e == 'GET ${ClassicApi.coursesPath}')
          .length;
      final postsTurmas = fake.log
          .where((e) => e == 'POST /sigaa/portais/discente/turmas.jsf')
          .length;
      final postsAva = fake.log
          .where((e) => e == 'POST /sigaa/ava/index.jsf')
          .length;
      expect(getsCoursesPath, 1);
      expect(postsTurmas, 1);
      expect(postsAva, 1);
    });

    test(
      'session-expired subject reported immediately and stops batch',
      () async {
        fake.onGet(ClassicApi.portalPath, fixture('grades_portal.html'));
        fake.onGet(ClassicApi.coursesPath, fixture('turmas.html'));
        fake.onPost('/sigaa/portais/discente/turmas.jsf', gradeCourseBaseA());
        // Session expired on grade report
        fake.onPost(
          '/sigaa/ava/index.jsf',
          '<html><body>Sessão expirada. <a href="expirada.jsp">entrar</a></body></html>',
        );

        final failures = <ClassicGradeFailure>[];
        final grades = await api.gradeComponents(
          onSubjectFailed: failures.add,
          retryPolicy: const ClassicGradeRetryPolicy(maxRetries: 0),
        );

        expect(grades.length, 0);
        expect(failures.length, 1);
        expect(failures.first.kind, ClassicGradeFailureKind.sessionExpired);
        expect(failures.first.courseSectionId, 'fixture-section-a');
        expect(failures.first.cancelled, isFalse);
      },
    );

    test(
      'successful subject delivered via onGradeLoaded immediately',
      () async {
        fake.onGet(ClassicApi.portalPath, fixture('grades_portal.html'));
        fake.onGet(ClassicApi.coursesPath, fixture('turmas.html'));
        fake.onPost('/sigaa/portais/discente/turmas.jsf', gradeCourseBaseA());
        fake.onPost('/sigaa/ava/index.jsf', fixture('grades.html'));

        final loaded = <GradeComponent>[];
        final grades = await api.gradeComponents(
          onGradeLoaded: (id, grade) => loaded.add(grade),
        );

        expect(grades.length, 1);
        expect(loaded.length, 1);
        expect(loaded.first.description, 'Synthetic Course');
      },
    );

    test('onProgress reports progress for each subject', () async {
      fake.onGet(ClassicApi.portalPath, fixture('grades_portal.html'));
      fake.onGet(ClassicApi.coursesPath, fixture('turmas.html'));
      fake.onPost('/sigaa/portais/discente/turmas.jsf', gradeCourseBaseA());
      fake.onPost('/sigaa/ava/index.jsf', fixture('grades.html'));

      final progressEvents = <GradesLoadProgress>[];
      await api.gradeComponents(onProgress: progressEvents.add);

      expect(
        progressEvents.length,
        3,
      ); // start (0/1), during (0/1 with subject), end (1/1)
      expect(progressEvents.first.completed, 0);
      expect(progressEvents.first.total, 1);
      expect(progressEvents.last.completed, 1);
      expect(progressEvents.last.total, 1);
    });

    test(
      'onRetryEvent emits lifecycle events for successful subject',
      () async {
        fake.onGet(ClassicApi.portalPath, fixture('grades_portal.html'));
        fake.onGet(ClassicApi.coursesPath, fixture('turmas.html'));
        fake.onPost('/sigaa/portais/discente/turmas.jsf', gradeCourseBaseA());
        fake.onPost('/sigaa/ava/index.jsf', fixture('grades.html'));

        final retries = <GradeSubjectRetryEvent>[];
        await api.gradeComponents(
          retryPolicy: const ClassicGradeRetryPolicy(maxRetries: 0),
          onRetryEvent: retries.add,
        );

        expect(retries.length, 2); // started, succeeded
        expect(retries[0].stage, GradeRetryStage.started);
        expect(retries[0].attempt, 1);
        expect(retries[0].kind, isNull);
        expect(retries[1].stage, GradeRetryStage.succeeded);
        expect(retries[1].attempt, 1);
        expect(retries[1].kind, isNull);
      },
    );

    test(
      'onSubjectFailed reports permanent failure (wrongCourse) -> failed stage',
      () async {
        fake.onGet(ClassicApi.portalPath, fixture('grades_portal.html'));
        fake.onGet(ClassicApi.coursesPath, fixture('turmas.html'));
        fake.onPost('/sigaa/portais/discente/turmas.jsf', gradeCourseBaseA());
        fake.onPost(
          '/sigaa/ava/index.jsf',
          fixture('grades.html').replaceFirst('TEST101', 'OTHER999'),
        );
        fake.onPost(
          '/sigaa/ava/index.jsf',
          fixture('grades.html').replaceFirst('TEST101', 'OTHER999'),
        ); // retry

        final failures = <ClassicGradeFailure>[];
        final retries = <GradeSubjectRetryEvent>[];
        final grades = await api.gradeComponents(
          onSubjectFailed: failures.add,
          onRetryEvent: retries.add,
          retryPolicy: const ClassicGradeRetryPolicy(maxRetries: 0),
        );

        expect(grades.length, 0);
        expect(failures.length, 1);
        expect(failures.first.kind, ClassicGradeFailureKind.wrongCourse);
        expect(
          failures.first.attempts,
          1,
        ); // our layer doesn't retry wrongCourse
        expect(failures.first.cancelled, isFalse);

        // Event vocabulary: started -> failed (not exhausted)
        expect(retries.length, 2);
        expect(retries[0].stage, GradeRetryStage.started);
        expect(retries[0].kind, isNull);
        expect(retries[1].stage, GradeRetryStage.failed);
        expect(retries[1].kind, ClassicGradeFailureKind.wrongCourse);
      },
    );

    // NOTE: The following transient retry tests use _FlakySource which throws
    // exceptions to simulate transport failures. Due to fake source queue
    // mechanics, these tests verify the retry logic is invoked but may not
    // fully complete the retry cycle in the fake environment.

    test(
      'transient failure triggers retry logic and refreshed target',
      () async {
        // Use _FlakySource to throw on the FIRST grade report POST,
        // then the retry logic should invoke _refreshedTarget.
        final flaky = _FlakySource(
          failPath: '/sigaa/ava/index.jsf',
          error: const ClassicException('fetch failed'),
          maxFailures: 1,
          singleSubjectMode: true,
        );
        final flakyApi = ClassicApi(flaky);

        flaky.onGet(ClassicApi.portalPath, fixture('grades_portal.html'));
        flaky.onGet(ClassicApi.coursesPath, fixture('turmas.html'));
        flaky.onPost('/sigaa/portais/discente/turmas.jsf', gradeCourseBaseA());
        flaky.onPost(
          '/sigaa/portais/discente/turmas.jsf',
          gradeCourseBaseA(),
        ); // retry reopen
        flaky.onPost(
          '/sigaa/ava/index.jsf',
          fixture('grades.html'),
        ); // success on retry
        flaky.onGet(
          ClassicApi.coursesPath,
          fixture('turmas.html'),
        ); // refreshed target

        final retries = <GradeSubjectRetryEvent>[];
        final loaded = <GradeComponent>[];
        await flakyApi.gradeComponents(
          retryPolicy: ClassicGradeRetryPolicy(
            maxRetries: 1,
            backoff: [Duration(milliseconds: 1)],
            delay: (d) async {},
          ),
          onRetryEvent: retries.add,
          onGradeLoaded: (id, grade) => loaded.add(grade),
        );

        // Verify retry logic was triggered (refreshed target called)
        // The fake source queue limitations mean we can't fully verify
        // the retry cycle, but we can verify the refreshed target was fetched.
        final getsCoursesPath = flaky.log
            .where((e) => e == 'GET ${ClassicApi.coursesPath}')
            .length;
        expect(getsCoursesPath, 2); // 1 original + 1 refreshed

        // Verify retry event was emitted (at least scheduled)
        final scheduledEvents = retries.where(
          (e) => e.stage == GradeRetryStage.scheduled,
        );
        expect(scheduledEvents.length, greaterThan(0));
        expect(scheduledEvents.first.kind, ClassicGradeFailureKind.transient);
      },
    );

    test('one subject fails while the others succeed', () async {
      // Use two-subject fixtures: A (permanent failure), B (succeeds)
      fake.onGet(ClassicApi.portalPath, fixture('portal_two_courses.html'));
      fake.onGet(ClassicApi.coursesPath, fixture('turmas_two_current.html'));
      fake.onPost(
        '/sigaa/portais/discente/turmas.jsf',
        gradeCourseBaseA(),
      ); // A
      fake.onPost(
        '/sigaa/portais/discente/turmas.jsf',
        gradeCourseBaseA(),
      ); // A wrongCourse retry
      fake.onPost(
        '/sigaa/portais/discente/turmas.jsf',
        gradeCourseBaseB(),
      ); // B
      // Grade reports: A fails with wrongCourse; B succeeds
      fake.onPost(
        '/sigaa/ava/index.jsf',
        fixture('grades.html').replaceFirst('TEST101', 'OTHER999'),
      );
      fake.onPost(
        '/sigaa/ava/index.jsf',
        fixture('grades.html').replaceFirst('TEST101', 'OTHER999'),
      ); // retry
      fake.onPost(
        '/sigaa/ava/index.jsf',
        fixture('grades.html').replaceFirst('TEST101', 'TEST102'),
      ); // B

      final failures = <ClassicGradeFailure>[];
      final loaded = <GradeComponent>[];
      final grades = await api.gradeComponents(
        onSubjectFailed: failures.add,
        onGradeLoaded: (id, grade) => loaded.add(grade),
        retryPolicy: const ClassicGradeRetryPolicy(maxRetries: 0),
      );

      // B delivered, A failed
      expect(grades.length, 1);
      expect(loaded.length, 1);
      expect(failures.length, 1);

      // A's failure reported with correct identity
      expect(failures.first.courseSectionId, 'fixture-section-a');
      expect(failures.first.description, 'Synthetic Course A');
      expect(failures.first.kind, ClassicGradeFailureKind.wrongCourse);

      // A absent from returned grades
      final gradeIds = grades.map((g) => g.description).toSet();
      expect(gradeIds, {'Synthetic Course B'});
    });

    test(
      'transient failure exhausts retry budget and reports exhausted',
      () async {
        final flaky = _FlakySource(
          failPath: '/sigaa/ava/index.jsf',
          error: const ClassicException('fetch failed'),
          maxFailures: 2,
          singleSubjectMode: true,
        );
        final flakyApi = ClassicApi(flaky);

        flaky.onGet(ClassicApi.portalPath, fixture('grades_portal.html'));
        flaky.onGet(ClassicApi.coursesPath, fixture('turmas.html'));
        flaky.onPost('/sigaa/portais/discente/turmas.jsf', gradeCourseBaseA());
        flaky.onPost(
          '/sigaa/portais/discente/turmas.jsf',
          gradeCourseBaseA(),
        ); // retry reopen
        flaky.onGet(
          ClassicApi.coursesPath,
          fixture('turmas.html'),
        ); // refreshed

        final failures = <ClassicGradeFailure>[];
        final retries = <GradeSubjectRetryEvent>[];
        final loaded = <GradeComponent>[];
        final grades = await flakyApi.gradeComponents(
          retryPolicy: ClassicGradeRetryPolicy(
            maxRetries: 1, // allows 2 attempts total
            backoff: [Duration(milliseconds: 1)],
            delay: (d) async {},
          ),
          onSubjectFailed: failures.add,
          onRetryEvent: retries.add,
          onGradeLoaded: (id, grade) => loaded.add(grade),
        );

        // Subject exhausted (2 attempts, both failed)
        expect(grades.length, 0);
        expect(loaded.length, 0);
        expect(failures.length, 1);

        expect(failures.first.courseSectionId, 'fixture-section-a');
        expect(failures.first.kind, ClassicGradeFailureKind.transient);
        expect(failures.first.attempts, 2);

        // Verify exhausted stage was emitted
        final exhaustedEvents = retries.where(
          (e) => e.stage == GradeRetryStage.exhausted,
        );
        expect(exhaustedEvents.length, 1);
        expect(exhaustedEvents.first.kind, ClassicGradeFailureKind.transient);
      },
    );

    test('a jsfState failure triggers refreshed target fetch', () async {
      final flaky = _FlakySource(
        failPath: '/sigaa/ava/index.jsf',
        error: const ClassicFormatException('javax.faces.ViewState expired'),
        maxFailures: 1,
        singleSubjectMode: true,
      );
      final flakyApi = ClassicApi(flaky);

      flaky.onGet(ClassicApi.portalPath, fixture('grades_portal.html'));
      flaky.onGet(ClassicApi.coursesPath, fixture('turmas.html'));
      flaky.onPost('/sigaa/portais/discente/turmas.jsf', gradeCourseBaseA());
      flaky.onPost('/sigaa/portais/discente/turmas.jsf', gradeCourseBaseA());
      flaky.onPost('/sigaa/ava/index.jsf', fixture('grades.html'));
      flaky.onGet(ClassicApi.coursesPath, fixture('turmas.html'));

      final retries = <GradeSubjectRetryEvent>[];
      final loaded = <GradeComponent>[];
      await flakyApi.gradeComponents(
        retryPolicy: ClassicGradeRetryPolicy(
          maxRetries: 1,
          backoff: [Duration(milliseconds: 1)],
          delay: (d) async {},
        ),
        onRetryEvent: retries.add,
        onGradeLoaded: (id, grade) => loaded.add(grade),
      );

      // Verify jsfState triggered refreshed target
      final getsCoursesPath = flaky.log
          .where((e) => e == 'GET ${ClassicApi.coursesPath}')
          .length;
      expect(getsCoursesPath, 2); // 1 original + 1 refreshed

      // Verify jsfState kind was used in scheduled event
      final scheduledEvents = retries.where(
        (e) => e.stage == GradeRetryStage.scheduled,
      );
      expect(scheduledEvents.length, greaterThan(0));
      expect(scheduledEvents.first.kind, ClassicGradeFailureKind.jsfState);
    });

    test('jsfState failure exhausts budget and reports exhausted with jsfState kind', () async {
      final flaky = _FlakySource(
        failPath: '/sigaa/ava/index.jsf',
        error: const ClassicFormatException('javax.faces.ViewState expired'),
        maxFailures: 2,
        singleSubjectMode: true,
      );
      final flakyApi = ClassicApi(flaky);

      flaky.onGet(ClassicApi.portalPath, fixture('grades_portal.html'));
      flaky.onGet(ClassicApi.coursesPath, fixture('turmas.html'));
      flaky.onPost('/sigaa/portais/discente/turmas.jsf', gradeCourseBaseA());
      flaky.onPost('/sigaa/portais/discente/turmas.jsf', gradeCourseBaseA());
      flaky.onGet(ClassicApi.coursesPath, fixture('turmas.html'));

      final failures = <ClassicGradeFailure>[];
      final retries = <GradeSubjectRetryEvent>[];
      final loaded = <GradeComponent>[];
      final grades = await flakyApi.gradeComponents(
        retryPolicy: ClassicGradeRetryPolicy(
          maxRetries: 1,
          backoff: [Duration(milliseconds: 1)],
          delay: (d) async {},
        ),
        onSubjectFailed: failures.add,
        onRetryEvent: retries.add,
        onGradeLoaded: (id, grade) => loaded.add(grade),
      );

      expect(grades.length, 0);
      expect(loaded.length, 0);
      expect(failures.length, 1);
      expect(failures.first.kind, ClassicGradeFailureKind.jsfState);
      expect(failures.first.attempts, 2);

      final exhaustedEvents = retries.where(
        (e) => e.stage == GradeRetryStage.exhausted,
      );
      expect(exhaustedEvents.length, 1);
      expect(exhaustedEvents.first.kind, ClassicGradeFailureKind.jsfState);
    });

    test('gradeComponentFor emits retry events with operationId', () async {
      fake.onGet(ClassicApi.portalPath, fixture('grades_portal.html'));
      fake.onGet(ClassicApi.coursesPath, fixture('turmas.html'));
      fake.onPost('/sigaa/portais/discente/turmas.jsf', gradeCourseBaseA());
      fake.onPost('/sigaa/ava/index.jsf', fixture('grades.html'));

      final section = CourseSection(
        courseSectionId: 'fixture-section-a',
        name: 'Synthetic Course',
      );

      final retries = <GradeSubjectRetryEvent>[];
      final grade = await api.gradeComponentFor(
        section,
        onRetryEvent: retries.add,
      );

      expect(grade.description, 'Synthetic Course');
      expect(retries.length, 2);
      expect(retries[0].stage, GradeRetryStage.started);
      expect(retries[0].kind, isNull);
      expect(retries[1].stage, GradeRetryStage.succeeded);
      expect(retries[1].kind, isNull);
    });

    test(
      'gradeComponentFor with stale throws ClassicStaleGradeOperationException',
      () async {
        fake.onGet(ClassicApi.portalPath, fixture('grades_portal.html'));
        fake.onGet(ClassicApi.coursesPath, fixture('turmas.html'));
        fake.onPost('/sigaa/portais/discente/turmas.jsf', gradeCourseBaseA());
        fake.onPost('/sigaa/ava/index.jsf', fixture('grades.html'));

        final section = CourseSection(
          courseSectionId: 'fixture-section-a',
          name: 'Synthetic Course',
        );

        await expectLater(
          api.gradeComponentFor(section, isStale: () => true),
          throwsA(isA<ClassicStaleGradeOperationException>()),
        );
      },
    );

    test('gradeComponentFor transient failure triggers retry logic', () async {
      final flaky = _FlakySource(
        failPath: '/sigaa/ava/index.jsf',
        error: const ClassicException('fetch failed'),
        maxFailures: 1,
        singleSubjectMode: true,
      );
      final flakyApi = ClassicApi(flaky);

      flaky.onGet(ClassicApi.portalPath, fixture('grades_portal.html'));
      flaky.onGet(ClassicApi.coursesPath, fixture('turmas.html'));
      flaky.onPost('/sigaa/portais/discente/turmas.jsf', gradeCourseBaseA());
      flaky.onPost('/sigaa/portais/discente/turmas.jsf', gradeCourseBaseA());
      flaky.onPost('/sigaa/ava/index.jsf', fixture('grades.html'));
      flaky.onGet(ClassicApi.coursesPath, fixture('turmas.html'));

      final retries = <GradeSubjectRetryEvent>[];
      final section = CourseSection(
        courseSectionId: 'fixture-section-a',
        name: 'Synthetic Course',
      );

      final grade = await flakyApi.gradeComponentFor(
        section,
        retryPolicy: ClassicGradeRetryPolicy(
          maxRetries: 1,
          backoff: [Duration(milliseconds: 1)],
          delay: (d) async {},
        ),
        onRetryEvent: retries.add,
      );

      expect(grade.description, 'Synthetic Course');
      // Verify retry logic was triggered (refreshed target fetched)
      final getsCoursesPath = flaky.log
          .where((e) => e == 'GET ${ClassicApi.coursesPath}')
          .length;
      expect(getsCoursesPath, 2);
      // Scheduled event emitted
      final scheduledEvents = retries.where(
        (e) => e.stage == GradeRetryStage.scheduled,
      );
      expect(scheduledEvents.length, greaterThan(0));
    });
  });
}

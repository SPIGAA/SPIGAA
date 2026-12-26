// ClassicContentController: per-slot de-duplication, generation/epoch
// invalidation and progressive attendance. Runs the real ClassicApi over
// FakeClassicSource fixtures; only the transport is faked, never the network.

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:spigaa/core/contracts/classic_source.dart';
import 'package:spigaa/data/classic/classic.dart';
import 'package:spigaa/integration/classic/classic_content_controller.dart';
import 'package:spigaa/models.dart';

import 'classic_fixtures.dart';

const _portalPath = ClassicApi.portalPath;
const _courseOpenPath = '/sigaa/portais/discente/discente.jsf';
const _attendancePath = '/sigaa/ensino/turma/consultar_turma.jsf';

/// One suspended GET, released by a test. The response is fixed at request
/// time so two overlapping fetches can be answered out of order.
class _Gate {
  _Gate(this.html);

  final String html;
  final completer = Completer<void>();
}

class GatedSource extends FakeClassicSource {
  final gates = <_Gate>[];
  final responses = <String>[];
  int getRequests = 0;

  @override
  Future<String> get(String path) {
    getRequests++;
    log.add('GET $path');
    final gate = _Gate(responses[gates.length]);
    gates.add(gate);
    return gate.completer.future.then((_) => gate.html);
  }
}

class FlakySource extends FakeClassicSource {
  int getCalls = 0;
  int failGets = 0;
  Object? getError;

  @override
  Future<String> get(String path) async {
    getCalls++;
    if (failGets > 0) {
      failGets--;
      log.add('GET $path');
      throw getError!;
    }
    return super.get(path);
  }
}

class _RecordingCacheSink implements ClassicContentCacheSink {
  List<SubjectAttendance>? attendance;

  @override
  void recordCourses(List<CourseSection> courses) {}

  @override
  void recordNews(List<PortalNews> items) {}

  @override
  void recordActivities(List<Activity> items) {}

  @override
  void recordAcademicSummary(AcademicSummary summary) {}

  @override
  void recordAttendance(List<SubjectAttendance> items) {
    attendance = List.of(items);
  }
}

/// Gates only explicitly held GETs. Unlike [GatedSource], every other request
/// runs against the fixture queues, so a test can load normally and then stop
/// exactly one follow-up read (an attendance retry, for example).
class HoldNextSource extends FakeClassicSource {
  int getRequests = 0;
  int _pendingHolds = 0;
  final _gates = <int, Completer<void>>{};
  final _entered = <int, Completer<void>>{};

  void holdNext() {
    final index = getRequests + _pendingHolds;
    _pendingHolds++;
    _gates[index] = Completer<void>();
    _entered[index] = Completer<void>();
  }

  Future<void> entered(int index) => _entered[index]!.future;

  void releaseAll() {
    for (final gate in _gates.values) {
      if (!gate.isCompleted) gate.complete();
    }
    _gates.clear();
    _pendingHolds = 0;
  }

  @override
  Future<String> get(String path) async {
    final index = getRequests++;
    final html = await super.get(path);
    final gate = _gates.remove(index);
    if (gate != null) {
      _pendingHolds--;
      _entered[index]?.complete();
      await gate.future;
    }
    return html;
  }
}

/// Calls [ensureCourses] from build, after a sibling has subscribed to the
/// controller. Used to prove notifications are deferred out of the build phase.
class _EnsureOnBuild extends StatefulWidget {
  const _EnsureOnBuild({required this.controller});

  final ClassicContentController controller;

  @override
  State<_EnsureOnBuild> createState() => _EnsureOnBuildState();
}

class _EnsureOnBuildState extends State<_EnsureOnBuild> {
  @override
  Widget build(BuildContext context) {
    // Intentionally not awaited: this fires a load from build to verify
    // notifications are deferred out of the build phase.
    unawaited(widget.controller.ensureCourses());
    return const SizedBox.shrink();
  }
}

FakeClassicSource attendanceSource() => FakeClassicSource()
  ..onGet(_portalPath, fixture('portal_two_courses.html'))
  ..onPost(_courseOpenPath, fixture('course_base.html'))
  ..onPost(_attendancePath, fixture('attendance.html'));

/// One GET that suspends on [gate] and then fails with [failure], so a test
/// can land hydration while the live load is still running.
class _GatedFailureSource implements ClassicHtmlSource {
  _GatedFailureSource(this.gate, this.failure, this.onEntered);

  final Completer<void> gate;
  final Object failure;
  final void Function() onEntered;
  var _entered = false;

  @override
  Future<String> get(String path) async {
    if (!_entered) {
      _entered = true;
      onEntered();
    }
    await gate.future;
    throw failure;
  }

  @override
  Future<Uint8List> getBytes(Uri url) async {
    await gate.future;
    throw failure;
  }

  @override
  Future<String> post(Uri action, Map<String, String> fields) async {
    await gate.future;
    throw failure;
  }

  @override
  Future<String> postFields(
    Uri action,
    List<MapEntry<String, String>> fields,
  ) async {
    await gate.future;
    throw failure;
  }

  @override
  Future<Uint8List> postBytes(Uri action, Map<String, String> fields) async {
    await gate.future;
    throw failure;
  }

  @override
  Future<String> postMultipart(
    Uri action,
    Map<String, String> fields, {
    required String fileField,
    required String fileName,
    required Uint8List fileBytes,
  }) async {
    await gate.future;
    throw failure;
  }

  @override
  void invalidateCache(String path) {}
}

List<CourseSection> attendanceSections() =>
    parseCourseSections(parseDocument(fixture('portal_two_courses.html')));

void main() {
  // The controller defers notifications that would land mid-frame, which needs
  // an initialized scheduler binding even in these non-widget tests.
  TestWidgetsFlutterBinding.ensureInitialized();
  group('de-duplication', () {
    test('two concurrent ensureCourses() share one GET', () async {
      final source = FakeClassicSource()..onGet(_portalPath, fixture('portal.html'));
      final controller = ClassicContentController(source: source);

      final first = controller.ensureCourses();
      final second = controller.ensureCourses();

      expect(identical(first, second), isTrue);
      await Future.wait([first, second]);
      expect(controller.courses, isNotEmpty);
      expect(
        source.log.where((entry) => entry == 'GET $_portalPath'),
        hasLength(1),
      );
    });

    test(
      'news, activities and academic summary de-duplicate per slot',
      () async {
        final source = FakeClassicSource()..onGet(_portalPath, fixture('portal.html'));
        final controller = ClassicContentController(source: source);

        final newsFirst = controller.ensureNews();
        final newsSecond = controller.ensureNews();
        final activitiesFirst = controller.ensureActivities();
        final activitiesSecond = controller.ensureActivities();
        final summaryFirst = controller.ensureAcademicSummary();
        final summarySecond = controller.ensureAcademicSummary();

        expect(identical(newsFirst, newsSecond), isTrue);
        expect(identical(activitiesFirst, activitiesSecond), isTrue);
        expect(identical(summaryFirst, summarySecond), isTrue);

        await Future.wait([newsFirst, activitiesFirst, summaryFirst]);

        // One GET per independent slot, even though all read the portal page.
        expect(
          source.log.where((entry) => entry == 'GET $_portalPath'),
          hasLength(3),
        );
        expect(controller.news, isNotEmpty);
        expect(controller.activities, isNotNull);
        expect(controller.academicSummary, isNotNull);
      },
    );
  });

  group('supersession and invalidation', () {
    test(
      'refresh supersedes an in-flight ensure; stale result is ignored',
      () async {
        final source = GatedSource()
          ..responses.addAll([
            fixture('portal.html'),
            fixture('portal_two_courses.html'),
          ]);
        final controller = ClassicContentController(source: source);

        final oldEnsure = controller.ensureCourses();
        final newRefresh = controller.refreshCourses();
        expect(source.getRequests, 2);

        // The newer operation finishes first.
        source.gates[1].completer.complete();
        await newRefresh;
        expect(controller.courses, hasLength(2));
        expect(controller.coursesLoading, isFalse);

        // The older operation then finishes; it must not change the value.
        source.gates[0].completer.complete();
        await oldEnsure;
        expect(controller.courses, hasLength(2));
        expect(controller.coursesLoading, isFalse);
      },
    );

    test(
      'invalidateAll drops in-flight work and a new ensure refetches',
      () async {
        final source = GatedSource()
          ..responses.addAll([
            fixture('portal.html'),
            fixture('portal_two_courses.html'),
          ]);
        final controller = ClassicContentController(source: source);

        final staleEnsure = controller.ensureCourses();
        controller.invalidateAll();

        expect(controller.courses, isNull);
        expect(controller.coursesError, isNull);
        expect(controller.coursesLoading, isFalse);

        final freshEnsure = controller.ensureCourses();
        expect(source.getRequests, 2);

        source.gates[1].completer.complete();
        await freshEnsure;
        expect(controller.courses, hasLength(2));

        source.gates[0].completer.complete();
        await staleEnsure;
        expect(controller.courses, hasLength(2));
      },
    );

    test('completion updates state even with no listener attached', () async {
      final source = GatedSource()..responses.add(fixture('portal.html'));
      final controller = ClassicContentController(source: source);

      void listener() {}
      controller.addListener(listener);
      controller.removeListener(listener);

      final future = controller.ensureCourses();
      source.gates.single.completer.complete();
      await future;

      expect(controller.courses, isNotEmpty);
      expect(controller.coursesLoading, isFalse);
    });
  });

  group('errors', () {
    test(
      'errors are stored unchanged; ensure does not retry, refresh does',
      () async {
        final source = FlakySource()
          ..onGet(_portalPath, fixture('portal.html'))
          ..failGets = 1
          ..getError = const ClassicNeedsRelinkException();
        final controller = ClassicContentController(source: source);

        await controller.ensureCourses();

        expect(controller.courses, isNull);
        expect(controller.coursesLoading, isFalse);
        expect(controller.coursesError, isA<ClassicNeedsRelinkException>());
        expect(identical(controller.coursesError, source.getError), isTrue);

        final callsAfterError = source.getCalls;
        await controller.ensureCourses();
        expect(
          source.getCalls,
          callsAfterError,
          reason: 'ensure must not retry',
        );

        await controller.refreshCourses();
        expect(source.getCalls, callsAfterError + 1);
        expect(controller.coursesError, isNull);
        expect(controller.courses, isNotEmpty);
      },
    );
  });

  group('attendance', () {
    test(
      'summary populates progressively and completes with the full list',
      () async {
        final source = attendanceSource();
        final controller = ClassicContentController(source: source);
        final lengths = <int>[];
        final progresses = <AttendanceLoadProgress?>[];

        controller.addListener(() {
          if (controller.attendanceLoading) {
            lengths.add(controller.attendance?.length ?? 0);
          }
          progresses.add(controller.attendanceProgress);
        });

        await controller.ensureAttendance();

        expect(controller.attendance, hasLength(2));
        expect(
          controller.attendance!.every((subject) => subject.absences != null),
          isTrue,
        );
        expect(controller.attendanceError, isNull);
        expect(controller.attendanceLoading, isFalse);
        expect(controller.attendanceProgress, isNull);

        // The first subject was visible while the second one was still loading.
        expect(lengths, contains(1));
        final progress = progresses.whereType<AttendanceLoadProgress>().toList();
        expect(progress.first.total, 2);
        expect(progress.first.completed, 0);
        expect(progress.last.completed, 2);
      },
    );

    test(
      'same-class retries de-duplicate into one attendanceFor flow',
      () async {
        final source = attendanceSource();
        final controller = ClassicContentController(source: source);
        final sections = attendanceSections();
        await controller.ensureAttendance();
        source.log.clear();

        final first = controller.retryAttendance(sections[0]);
        final second = controller.retryAttendance(sections[0]);

        expect(identical(first, second), isTrue);
        expect(controller.attendanceRetrying, {sections[0].courseSectionId});

        await first;

        expect(source.log, [
          'GET $_portalPath',
          'POST $_courseOpenPath',
          'POST $_attendancePath',
        ]);
        expect(controller.attendanceRetrying, isEmpty);
        expect(controller.attendance, hasLength(2));
      },
    );

    test('different classes retry independently', () async {
      final source = attendanceSource();
      final controller = ClassicContentController(source: source);
      final sections = attendanceSections();
      await controller.ensureAttendance();
      source.log.clear();

      final first = controller.retryAttendance(sections[0]);
      final second = controller.retryAttendance(sections[1]);

      expect(identical(first, second), isFalse);
      expect(controller.attendanceRetrying, {
        sections[0].courseSectionId,
        sections[1].courseSectionId,
      });

      await Future.wait([first, second]);

      expect(
        source.log.where((entry) => entry == 'GET $_portalPath'),
        hasLength(2),
      );
      expect(
        source.log.where((entry) => entry == 'POST $_courseOpenPath'),
        hasLength(2),
      );
      expect(
        source.log.where((entry) => entry == 'POST $_attendancePath'),
        hasLength(2),
      );
      expect(controller.attendanceRetrying, isEmpty);
    });

    test('a failed class retry stores the error on that class', () async {
      final source = FlakySource()
        ..onGet(_portalPath, fixture('portal_two_courses.html'))
        ..onPost(_courseOpenPath, fixture('course_base.html'))
        ..onPost(_attendancePath, fixture('attendance.html'));
      final controller = ClassicContentController(source: source);
      final sections = attendanceSections();
      await controller.ensureAttendance();

      source
        ..failGets = 1
        ..getError = const ClassicNeedsRelinkException();
      await controller.retryAttendance(sections[0]);

      expect(
        controller.attendance!.first.error,
        isA<ClassicNeedsRelinkException>(),
      );
      expect(controller.attendance!.last.error, isNull);
      expect(controller.attendanceRetrying, isEmpty);

      // A later retry replaces the error row with the successful read.
      await controller.retryAttendance(sections[0]);
      expect(controller.attendance!.first.error, isNull);
      expect(controller.attendance!.first.absences, isNotNull);
    });

    test('summary errors stay observable and only refresh retries', () async {
      final source = FlakySource()
        ..onGet(_portalPath, fixture('portal_two_courses.html'))
        ..onPost(_courseOpenPath, fixture('course_base.html'))
        ..onPost(_attendancePath, fixture('attendance.html'))
        ..failGets = 1
        ..getError = const ClassicNeedsRelinkException();
      final controller = ClassicContentController(source: source);

      await controller.ensureAttendance();

      expect(controller.attendance, isNull);
      expect(controller.attendanceLoading, isFalse);
      expect(controller.attendanceProgress, isNull);
      expect(controller.attendanceError, isA<ClassicNeedsRelinkException>());

      final callsAfterError = source.getCalls;
      await controller.ensureAttendance();
      expect(
        source.getCalls,
        callsAfterError,
        reason: 'ensure must not auto-retry an error',
      );

      await controller.refreshAttendance();
      expect(controller.attendanceError, isNull);
      expect(controller.attendance, hasLength(2));
    });
  });

  group('regressions', () {
    test('a retry during the summary wins over the summary row', () async {
      // The summary's own read for class A fails; the retry started as soon as
      // the failed row appears succeeds and must survive the final summary
      // list. Class B succeeds normally.
      final source = FakeClassicSource()
        ..onGet(_portalPath, fixture('portal_two_courses.html'))
        ..onPost(_courseOpenPath, fixture('course_base.html'))
        ..onPost(
          _attendancePath,
          '<html><body>bad attendance page</body></html>',
        )
        ..onPost(_attendancePath, fixture('attendance.html'));
      final controller = ClassicContentController(source: source);

      var retried = false;
      Future<void>? retry;
      controller.addListener(() {
        if (retried) return;
        if (!controller.attendanceLoading) return;
        if (controller.attendance?.length != 1) return;
        retried = true;
        retry = controller.retryAttendance(
          controller.attendance!.first.courseSection,
        );
      });

      await controller.ensureAttendance();
      expect(retried, isTrue, reason: 'the failed first row was visible');
      await retry;

      expect(controller.attendance, hasLength(2));
      expect(controller.attendance!.first.error, isNull);
      expect(controller.attendance!.first.absences, isNotNull);
      expect(controller.attendance!.last.error, isNull);
      expect(controller.attendanceLoading, isFalse);
      expect(controller.attendanceRetrying, isEmpty);
    });

    test(
      'final attendance result preserves cached counts when revalidation fails',
      () async {
        final source = FakeClassicSource()
          ..onGet(_portalPath, fixture('portal_two_courses.html'))
          ..onPost(_courseOpenPath, fixture('course_base.html'))
          ..onPost(_attendancePath, '<html><body>bad attendance page</body></html>')
          ..onPost(_attendancePath, fixture('attendance.html'));
        final sink = _RecordingCacheSink();
        final controller = ClassicContentController(
          source: source,
          cacheSink: sink,
        );
        final sections = attendanceSections();
        const cachedAbsences = AbsenceList(
          list: [],
          totalAbsences: 3,
          maxAbsences: 20,
        );
        controller.hydrateFromCache(
          attendance: [
            SubjectAttendance(
              courseSection: sections.first,
              absences: cachedAbsences,
            ),
          ],
        );

        await controller.refreshAttendance();

        final rows = controller.attendance!;
        expect(rows, hasLength(2));
        expect(rows.first.absences?.totalAbsences, 3);
        expect(rows.first.error, isNotNull);
        expect(rows.last.absences, isNotNull);
        expect(rows.last.error, isNull);
        // The retained first row was not fetched by this load, so it must not
        // be recorded as a fresh cache success. The fetched second row is.
        expect(sink.attendance, isNotNull);
        expect(sink.attendance, hasLength(1));
        expect(
          sink.attendance!.single.courseSection.courseSectionId,
          sections.last.courseSectionId,
        );
        expect(sink.attendance!.single.absences, isNotNull);
      },
    );

    test(
      'retained cached counts keep their provenance across a later failed refresh',
      () async {
        final source = FlakySource()
          ..onGet(_portalPath, fixture('portal_two_courses.html'))
          ..onPost(_courseOpenPath, fixture('course_base.html'))
          ..onPost(_attendancePath, '<html><body>bad attendance page</body></html>')
          ..onPost(_attendancePath, fixture('attendance.html'));
        final sink = _RecordingCacheSink();
        final controller = ClassicContentController(
          source: source,
          cacheSink: sink,
        );
        final sections = attendanceSections();
        const cachedA = AbsenceList(list: [], totalAbsences: 3, maxAbsences: 20);
        const cachedB = AbsenceList(list: [], totalAbsences: 4, maxAbsences: 20);
        controller.hydrateFromCache(
          attendance: [
            SubjectAttendance(courseSection: sections.first, absences: cachedA),
            SubjectAttendance(courseSection: sections.last, absences: cachedB),
          ],
        );

        // A's page read fails (retained cached counts), B's read succeeds.
        await controller.refreshAttendance();
        var rows = controller.attendance!;
        expect(rows, hasLength(2));
        expect(rows.first.absences?.totalAbsences, 3);
        expect(rows.first.error, isNotNull);
        expect(rows.last.absences, isNotNull);
        expect(rows.last.error, isNull);
        // Only the fresh row is recorded to the cache.
        expect(
          sink.attendance!.single.courseSection.courseSectionId,
          sections.last.courseSectionId,
        );

        // The next refresh fails entirely. The list still contains retained
        // cache-backed counts, so they must survive as known-good fallback.
        source
          ..failGets = 1
          ..getError = const ClassicTimeoutException();
        await controller.refreshAttendance();

        expect(controller.attendanceError, isNotNull);
        rows = controller.attendance!;
        expect(rows, hasLength(2));
        expect(rows.first.absences?.totalAbsences, 3);
        expect(rows.last.absences, isNotNull);
        // The failed load recorded nothing to the cache.
        expect(
          sink.attendance!.single.courseSection.courseSectionId,
          sections.last.courseSectionId,
        );
      },
    );

    test(
      'fully live attendance clears the cache provenance',
      () async {
        final source = FlakySource()
          ..onGet(_portalPath, fixture('portal_two_courses.html'))
          ..onPost(_courseOpenPath, fixture('course_base.html'))
          ..onPost(_attendancePath, fixture('attendance.html'));
        final controller = ClassicContentController(source: source);
        final sections = attendanceSections();
        const cachedA = AbsenceList(list: [], totalAbsences: 3, maxAbsences: 20);
        const cachedB = AbsenceList(list: [], totalAbsences: 4, maxAbsences: 20);
        controller.hydrateFromCache(
          attendance: [
            SubjectAttendance(courseSection: sections.first, absences: cachedA),
            SubjectAttendance(courseSection: sections.last, absences: cachedB),
          ],
        );

        // Every row is replaced by live counts: no cache-backed row remains.
        await controller.refreshAttendance();
        expect(controller.attendance, hasLength(2));
        expect(
          controller.attendance!.every((row) => row.error == null),
          isTrue,
        );

        // A later failed refresh has no cache-backed fallback to keep: the
        // provenance was consumed when live data replaced every row.
        source
          ..failGets = 1
          ..getError = const ClassicTimeoutException();
        await controller.refreshAttendance();

        expect(controller.attendanceError, isNotNull);
        expect(controller.attendance, isNull);
      },
    );

    test(
      'retry before any rows is a no-op with no transport request',
      () async {
        final source = attendanceSource();
        final controller = ClassicContentController(source: source);
        final section = attendanceSections().first;
        final before = List<String>.of(source.log);

        await controller.retryAttendance(section);

        expect(source.log, before);
        expect(controller.attendanceRetrying, isEmpty);
        expect(controller.attendance, isNull);
      },
    );

    test(
      'invalidation releases an awaited ensure without the transport',
      () async {
        final source = GatedSource()..responses.add(fixture('portal.html'));
        final controller = ClassicContentController(source: source);

        final ensure = controller.ensureCourses();
        controller.invalidateAll();

        // The slot reset completes the awaiter immediately; the gated transport
        // is still suspended.
        await ensure;
        expect(controller.courses, isNull);
        expect(controller.coursesLoading, isFalse);
        expect(source.gates.single.completer.isCompleted, isFalse);

        source.gates.single.completer.complete();
      },
    );

    test(
      'invalidation releases an awaited retry without the transport',
      () async {
        final source = HoldNextSource()
          ..onGet(_portalPath, fixture('portal_two_courses.html'))
          ..onPost(_courseOpenPath, fixture('course_base.html'))
          ..onPost(_attendancePath, fixture('attendance.html'));
        final controller = ClassicContentController(source: source);
        final section = attendanceSections().first;

        await controller.ensureAttendance();
        expect(controller.attendance, hasLength(2));

        source.holdNext();
        final retry = controller.retryAttendance(section);
        await source.entered(3);
        expect(controller.attendanceRetrying, {section.courseSectionId});

        controller.invalidateAll();
        await retry;

        expect(controller.attendance, isNull);
        expect(controller.attendanceRetrying, isEmpty);
        source.releaseAll();
      },
    );

    test('post-dispose calls start no request and do not throw', () async {
      final source = FakeClassicSource()
        ..onGet(_portalPath, fixture('portal_two_courses.html'))
        ..onPost(_courseOpenPath, fixture('course_base.html'))
        ..onPost(_attendancePath, fixture('attendance.html'));
      final controller = ClassicContentController(source: source);
      final section = attendanceSections().first;
      controller.dispose();
      final before = List<String>.of(source.log);

      await controller.ensureCourses();
      await controller.refreshCourses();
      await controller.ensureAttendance();
      await controller.refreshAttendance();
      await controller.retryAttendance(section);

      expect(source.log, before);
    });

    test(
      'a failed refresh clears stale data and a later refresh recovers',
      () async {
        final source = FlakySource()..onGet(_portalPath, fixture('portal_two_courses.html'));
        final controller = ClassicContentController(source: source);

        await controller.ensureCourses();
        final old = controller.courses;
        expect(old, hasLength(2));

        source
          ..failGets = 1
          ..getError = const ClassicFormatException(
            'synthetic refresh failure',
          );
        await controller.refreshCourses();

        expect(controller.courses, isNull);
        expect(controller.coursesError, isA<ClassicFormatException>());
        expect(controller.coursesLoading, isFalse);

        final callsAfterError = source.getCalls;
        await controller.ensureCourses();
        expect(
          source.getCalls,
          callsAfterError,
          reason: 'ensure must not auto-retry an observable error',
        );

        await controller.refreshCourses();
        expect(controller.coursesError, isNull);
        expect(controller.courses, isNotNull);
        expect(identical(controller.courses, old), isFalse);
      },
    );
  });

  group('cache-first stale-while-revalidate', () {
    test('hydrated courses stay visible when revalidation fails', () async {
      final cached = parseCourseSections(parseDocument(fixture('portal.html')));
      final source = FlakySource()
        ..failGets = 1
        ..getError = const ClassicFormatException('offline');
      source.onGet(_portalPath, fixture('portal_two_courses.html'));
      final controller = ClassicContentController(source: source);
      addTearDown(controller.dispose);

      controller.hydrateFromCache(courses: cached);
      expect(controller.courses, same(cached));

      await controller.ensureCourses();

      expect(source.log.last, 'GET $_portalPath');
      expect(source.getCalls, 1);
      expect(controller.courses, same(cached));
      expect(controller.coursesError, isA<ClassicFormatException>());
      expect(controller.coursesLoading, isFalse);

      await controller.refreshCourses();
      expect(controller.coursesError, isNull);
      expect(controller.courses, isNot(same(cached)));
      expect(controller.courses, isNotEmpty);
    });

    test('hydration never overwrites a live slot', () async {
      final source = FakeClassicSource()..onGet(_portalPath, fixture('portal_two_courses.html'));
      final controller = ClassicContentController(source: source);
      addTearDown(controller.dispose);
      await controller.ensureCourses();
      final live = controller.courses;
      final reads = source.log.length;

      controller.hydrateFromCache(
        courses: parseCourseSections(parseDocument(fixture('portal.html'))),
      );

      expect(controller.courses, same(live));
      expect(source.log.length, reads);
    });

    test(
      'hydration landing mid-load survives a later live-load failure (_begin)',
      () async {
        final gate = Completer<void>();
        var entered = false;
        final failure = const ClassicFormatException('offline');
        final source = FakeClassicSource();
        // One gated GET whose release makes the live load fail.
        source.onGet(_portalPath, fixture('portal_two_courses.html'));
        final gated = _GatedFailureSource(gate, failure, () => entered = true);
        final controller = ClassicContentController(source: gated);
        addTearDown(controller.dispose);

        final load = controller.refreshCourses();
        while (!entered) {
          await Future<void>.delayed(Duration.zero);
        }
        // Hydration lands while the live load is already running.
        final cached = parseCourseSections(parseDocument(fixture('portal.html')));
        controller.hydrateFromCache(courses: cached);
        expect(controller.courses, same(cached));

        gate.complete();
        await load;

        // The hydrated value is preserved and the request error stays
        // observable.
        expect(controller.courses, same(cached));
        expect(controller.coursesError, same(failure));
        expect(controller.coursesLoading, isFalse);
      },
    );

    test(
      'hydration landing mid-load survives a later live-load failure (attendance)',
      () async {
        final gate = Completer<void>();
        var entered = false;
        final failure = const ClassicFormatException('offline');
        final gated = _GatedFailureSource(gate, failure, () => entered = true);
        final controller = ClassicContentController(source: gated);
        addTearDown(controller.dispose);

        final load = controller.refreshAttendance();
        while (!entered) {
          await Future<void>.delayed(Duration.zero);
        }
        final cachedRow = SubjectAttendance(
          courseSection: const CourseSection(
            courseSectionId: 'cached-section',
            name: 'Cached Course',
          ),
          absences: const AbsenceList(
            list: [],
            totalAbsences: 0,
            maxAbsences: 20,
          ),
        );
        controller.hydrateFromCache(attendance: [cachedRow]);
        expect(controller.attendance, same(controller.attendance));
        expect(controller.attendance, isNotNull);

        gate.complete();
        await load;

        expect(controller.attendance, isNotNull);
        expect(
          controller.attendance!.single.courseSection.courseSectionId,
          'cached-section',
        );
        expect(controller.attendanceError, same(failure));
        expect(controller.attendanceLoading, isFalse);
      },
    );
  });

  testWidgets('ensure called from build defers its notification', (
    tester,
  ) async {
    final source = FakeClassicSource()..onGet(_portalPath, fixture('portal.html'));
    final controller = ClassicContentController(source: source);
    addTearDown(controller.dispose);
    var listenerBuilds = 0;

    await tester.pumpWidget(
      MaterialApp(
        home: Column(
          children: [
            ListenableBuilder(
              listenable: controller,
              builder: (context, child) {
                listenerBuilds++;
                return const SizedBox.shrink();
              },
            ),
            _EnsureOnBuild(controller: controller),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(controller.courses, isNotEmpty);
    expect(listenerBuilds, greaterThan(1));
    expect(
      source.log.where((entry) => entry == 'GET $_portalPath'),
      hasLength(1),
    );
  });
}

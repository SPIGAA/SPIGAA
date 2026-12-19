/// Fetch + parse orchestration over SIGAA.
///
/// The HTML source is abstract: production runs it on the linked WebView
/// (`ClassicDataController`), tests feed saved fixtures through a fake —
/// same code path, no network, no WebView.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:html/dom.dart';
import 'package:spigaa/core/contracts/classic_exceptions.dart';
import 'package:spigaa/core/contracts/classic_source.dart';
import 'package:spigaa/core/contracts/grade_recovery.dart';
import 'package:spigaa/core/models/classic.dart';
import 'package:spigaa/core/models/grade_scrape_priority.dart';
import 'package:spigaa/core/models/grades.dart';
import 'package:spigaa/core/models/quiz.dart';
import 'package:spigaa/data/classic/absence_parser.dart';
import 'package:spigaa/data/classic/course_parser.dart';
import 'package:spigaa/data/classic/grades_parser.dart';
import 'package:spigaa/data/classic/html_text.dart';
import 'package:spigaa/data/classic/jsf.dart';
import 'package:spigaa/data/classic/lessons_parser.dart';
import 'package:spigaa/data/classic/members_parser.dart';
import 'package:spigaa/data/classic/news_parser.dart';
import 'package:spigaa/data/classic/portal_parser.dart';
import 'package:spigaa/data/classic/quiz_attempt_parser.dart';
import 'package:spigaa/data/classic/quizzes_parser.dart';
import 'package:spigaa/data/classic/task_delivery_parser.dart';
import 'package:spigaa/data/classic/task_submission_parser.dart';
import 'package:spigaa/data/classic/tasks_parser.dart';
import 'package:spigaa/data/health/service_health.dart';
import 'package:spigaa/data/logging.dart';

typedef _GradeTarget = ({
  String courseSectionId,
  String courseCode,
  String description,
  String periodText,
  JsfForm form,
});

/// Resolves an ordering of current sections for classic scraping, putting
/// courses with missing/incomplete API data first.
///
/// [sections] carries the portal's current section identities; [scrapeSections]
/// carries scheduling-only listing metadata (description/period/code) and must
/// never be used to attach REST grades to a section.
typedef GradeSectionPrioritizer =
    Future<List<String>> Function(
      List<CourseSection> sections,
      List<GradeScrapeSection> scrapeSections,
    );

/// Fetches SIGAA pages through [source] and parses them into models.
class ClassicApi {
  ClassicApi(
    this.source, {
    Uri? origin,
    this.healthObserver,
    this.healthObserverProvider,
  }) : origin = origin ?? Uri.parse('https://sigaa.ifsc.edu.br');

  final ClassicHtmlSource source;
  final Uri origin;

  /// Reports outcomes of real SIGAA fetch/parse operations to health tracking.
  final ServiceHealthObserver? healthObserver;

  /// Resolves a session-scoped observer when each operation starts.
  final ServiceHealthObserver? Function()? healthObserverProvider;

  ServiceHealthObserver? _captureObserver() => healthObserverProvider?.call() ?? healthObserver;

  void _report(
    ServiceHealthOutcome outcome, {
    ServiceHealthObserver? observer,
  }) {
    (observer ?? _captureObserver())?.call(
      ServiceHealthObservation(MonitoredService.sigaaWeb, outcome),
    );
  }

  Future<T> _observe<T>(
    Future<T> Function() operation, {
    bool Function(T result)? isEmpty,
  }) async {
    final observer = _captureObserver();
    try {
      final result = await operation();
      _report(
        (isEmpty?.call(result) ?? false)
            ? ServiceHealthOutcome.expectedEmpty
            : ServiceHealthOutcome.success,
        observer: observer,
      );
      return result;
    } catch (error) {
      _report(_outcomeForError(error), observer: observer);
      rethrow;
    }
  }

  static ServiceHealthOutcome _outcomeForError(Object error) {
    if (error is ClassicNeedsRelinkException) {
      return ServiceHealthOutcome.authentication;
    }
    if (error is ClassicTimeoutException) {
      return ServiceHealthOutcome.timeout;
    }
    if (error is ClassicWrongCourseException) {
      return ServiceHealthOutcome.validation;
    }
    if (error is ClassicSubmenuAbsentException) {
      return ServiceHealthOutcome.expectedEmpty;
    }
    if (error is ClassicFormatException) {
      final message = error.message.toLowerCase();
      if (message.contains('viewstate') ||
          message.contains('view state') ||
          message.contains('javax.faces')) {
        return ServiceHealthOutcome.validation;
      }
      return ServiceHealthOutcome.parseError;
    }
    if (error is ClassicException) {
      final message = error.message.toLowerCase();
      if (message.contains('captcha') ||
          message.contains('challenge') ||
          message.contains('turnstile')) {
        return ServiceHealthOutcome.validation;
      }
      return ServiceHealthOutcome.connection;
    }
    return ServiceHealthOutcome.unknown;
  }

  /// The portal page: feeds both the class list and the news box.
  static const String portalPath = '/sigaa/portais/discente/discente.jsf';

  /// SIGAA's canonical class list; it can reopen a class when a portal form is
  /// stale or the portal POST returns its home page instead of the class.
  static const String coursesPath = '/sigaa/portais/discente/turmas.jsf';

  /// Enrolled classes, from the portal's "Componente Curricular" table.
  Future<List<CourseSection>> courseSections() => _observe(
    () async {
      final html = await _get(portalPath);
      return parseCourseSections(parseDocument(html));
    },
    isEmpty: (items) => items.isEmpty,
  );

  /// Grades only from the classes shown on the main student portal (the
  /// current semester). `turmas.jsf` supplies reliable open forms for those
  /// IDs, but its archived periods are deliberately excluded.
  ///
  /// [onProgress] fires once the current classes are known and again before
  /// and after each report, so the UI can show which subject is being read.
  /// [onGradeLoaded] fires as soon as each subject's report is parsed, so the
  /// screen can populate subjects while the remaining reports are fetched. It
  /// delivers the subject's `idTurma` together with the grade, so callers key
  /// subjects by identity instead of guessing from the display name.
  /// [onSubjectFailed] fires once per failed subject after retries are
  /// exhausted (or immediately for permanent and session failures).
  /// [onSubjectEmpty] fires when a class has no "Ver Notas" submenu.
  /// [prioritizeSections] resolves the order in which current sections are
  /// scraped (for example, API-incomplete courses first). It runs after the
  /// portal class list is known and before reports are opened.
  /// [onRetryEvent] emits sanitized retry lifecycle events for observability.
  /// [retryPolicy] controls transient/jsfState-failure retries (injectable delay for tests).
  /// [isStale] checked before every attempt; when true, stops the batch and
  /// reports the pending failure with [ClassicGradeFailure.cancelled] = true.
  Future<List<GradeComponent>> gradeComponents({
    void Function(GradesLoadProgress progress)? onProgress,
    void Function(String courseSectionId, GradeComponent grade)? onGradeLoaded,
    void Function(ClassicGradeFailure failure)? onSubjectFailed,
    void Function(String courseSectionId, String description)? onSubjectEmpty,
    GradeSectionPrioritizer? prioritizeSections,
    void Function(GradeSubjectRetryEvent event)? onRetryEvent,
    ClassicGradeRetryPolicy? retryPolicy,
    bool Function()? isStale,
  }) async {
    final observer = _captureObserver();
    try {
      final currentSections = await courseSections();
      final listedTargets = await _gradeTargetsFromListing();
      final targetsById = {
        for (final target in listedTargets) target.courseSectionId: target,
      };
      final missingIds = currentSections
          .where((section) => !targetsById.containsKey(section.courseSectionId))
          .map((section) => section.courseSectionId)
          .toList();
      if (missingIds.isNotEmpty) {
        throw const ClassicFormatException(
          'one or more current classes are missing from the SIGAA class list',
        );
      }
      var targets = currentSections
          .map((section) => targetsById[section.courseSectionId]!)
          .toList();
      if (prioritizeSections != null) {
        final scrapeSections = <GradeScrapeSection>[
          for (final target in targets)
            _scrapeSectionFor(target),
        ];
        final prioritized = await prioritizeSections(
          currentSections,
          scrapeSections,
        );
        final rank = <String, int>{
          for (var i = 0; i < prioritized.length; i++) prioritized[i]: i,
        };
        if (rank.isNotEmpty) {
          final priorityTargets = <_GradeTarget>[];
          final rest = <_GradeTarget>[];
          for (final target in targets) {
            if (rank.containsKey(target.courseSectionId)) {
              priorityTargets.add(target);
            } else {
              rest.add(target);
            }
          }
          priorityTargets.sort(
            (a, b) => rank[a.courseSectionId]!.compareTo(
              rank[b.courseSectionId]!,
            ),
          );
          targets = [...priorityTargets, ...rest];
        }
      }
      final grades = <GradeComponent>[];
      final policy = retryPolicy ?? const ClassicGradeRetryPolicy();
      appLog('SIGAA grades: found ${targets.length} current-semester classes');
      onProgress?.call(GradesLoadProgress(completed: 0, total: targets.length));

      for (var index = 0; index < targets.length; index++) {
        var target = targets[index];

        // Check staleness before each subject attempt
        if (isStale?.call() == true) {
          final failure = ClassicGradeFailure(
            kind: ClassicGradeFailureKind.unknown,
            error: const ClassicStaleGradeOperationException(),
            courseSectionId: target.courseSectionId,
            description: target.description,
            attempts: 0,
            cancelled: true,
          );
          onSubjectFailed?.call(failure);
          onRetryEvent?.call(
            GradeSubjectRetryEvent(
              stage: GradeRetryStage.cancelled,
              courseSectionId: target.courseSectionId,
              description: target.description,
              attempt: 0,
              kind: null, // cancelled by staleness
            ),
          );
          appLog(
            'SIGAA grades: batch cancelled (stale) at subject ${target.courseSectionId}',
          );
          break;
        }

        appLog('SIGAA grades: opening report ${index + 1}/${targets.length}');
        onProgress?.call(
          GradesLoadProgress(
            completed: index,
            total: targets.length,
            currentSubject: target.description,
          ),
        );

        var attempt = 0;
        Object? lastError;
        GradeComponent? grade;

        while (true) {
          attempt++;
          lastError = null;

          // Check staleness before each retry attempt
          if (isStale?.call() == true) {
            final failure = ClassicGradeFailure(
              kind: ClassicGradeFailureKind.unknown,
              error: const ClassicStaleGradeOperationException(),
              courseSectionId: target.courseSectionId,
              description: target.description,
              attempts: attempt,
              cancelled: true,
            );
            onSubjectFailed?.call(failure);
            onRetryEvent?.call(
              GradeSubjectRetryEvent(
                stage: GradeRetryStage.cancelled,
                courseSectionId: target.courseSectionId,
                description: target.description,
                attempt: attempt,
                kind: null, // cancelled by staleness
              ),
            );
            appLog(
              'SIGAA grades: subject ${target.courseSectionId} cancelled (stale) on attempt $attempt',
            );
            grade = null;
            break;
          }

          // Emit started for this attempt (kind = null for started/succeeded)
          onRetryEvent?.call(
            GradeSubjectRetryEvent(
              stage: GradeRetryStage.started,
              courseSectionId: target.courseSectionId,
              description: target.description,
              attempt: attempt,
              kind: null,
            ),
          );

          try {
            final result = await _gradeReportForTarget(target);

            if (result == null) {
              appLog(
                'SIGAA grades: class ${target.courseSectionId} has no Ver Notas submenu',
              );
              onSubjectEmpty?.call(
                target.courseSectionId,
                target.description,
              );
              grade = null;
              _report(ServiceHealthOutcome.expectedEmpty, observer: observer);
            } else {
              grade = parseCourseGrades(
                result.report,
                description: target.description,
                courseHeader: result.courseHeader,
                periodText: target.periodText,
              );
              _report(ServiceHealthOutcome.success, observer: observer);
            }
            // Success
            onRetryEvent?.call(
              GradeSubjectRetryEvent(
                stage: GradeRetryStage.succeeded,
                courseSectionId: target.courseSectionId,
                description: target.description,
                attempt: attempt,
                kind: null,
              ),
            );
            break;
          } catch (error) {
            lastError = error;
            final kind = classifyClassicGradeFailure(error);
            _report(_outcomeForError(error), observer: observer);

            appLog(
              'SIGAA grades: subject ${target.courseSectionId} attempt $attempt failed (${kind.name})',
            );

            // Determine if we should retry: next attempt number is attempt + 1
            final nextAttempt = attempt + 1;
            final shouldRetry = isRetryableFailureKind(kind) && policy.allowsRetry(nextAttempt);

            if (shouldRetry) {
              onRetryEvent?.call(
                GradeSubjectRetryEvent(
                  stage: GradeRetryStage.scheduled,
                  courseSectionId: target.courseSectionId,
                  description: target.description,
                  attempt: nextAttempt,
                  kind: kind,
                ),
              );
              await policy.waitBefore(nextAttempt, delay: policy.delay);

              // Refresh target: invalidate listing cache and rebuild from fresh listing
              // to get a fresh ViewState (same as wrong-course recovery).
              final refreshed = await _refreshedTarget(target);
              if (refreshed != null) {
                target = refreshed;
              }
              // If refresh fails, keep using the previous target (original error will be reported)
              continue;
            }

            // No retry: either permanent failure (wrongCourse, format, unknown, sessionExpired)
            // or retryable but budget exhausted.
            final isExhausted = isRetryableFailureKind(kind);
            onRetryEvent?.call(
              GradeSubjectRetryEvent(
                stage: isExhausted ? GradeRetryStage.exhausted : GradeRetryStage.failed,
                courseSectionId: target.courseSectionId,
                description: target.description,
                attempt: attempt,
                kind: kind,
              ),
            );

            final failure = ClassicGradeFailure(
              kind: kind,
              error: error,
              courseSectionId: target.courseSectionId,
              description: target.description,
              attempts: attempt,
              cancelled: false,
            );
            onSubjectFailed?.call(failure);
            grade = null;
            break;
          }
        }

        if (grade != null) {
          grades.add(grade);
          onGradeLoaded?.call(target.courseSectionId, grade);
        }

        // If the failure was sessionExpired (and not cancelled), stop the batch
        if (lastError != null &&
            classifyClassicGradeFailure(lastError) == ClassicGradeFailureKind.sessionExpired) {
          appLog(
            'SIGAA grades: session expired on subject ${target.courseSectionId}; stopping batch',
          );
          break;
        }

        onProgress?.call(
          GradesLoadProgress(completed: index + 1, total: targets.length),
        );
      }

      if (targets.isEmpty) {
        _report(ServiceHealthOutcome.expectedEmpty, observer: observer);
      }
      return grades;
    } catch (error) {
      _report(_outcomeForError(error), observer: observer);
      rethrow;
    }
  }

  /// Loads exactly one subject's grades (used to resume only failed subjects).
  ///
  /// Performs a fresh listing fetch, finds the subject's form, opens it,
  /// fetches the "Ver Notas" report, and parses it. Throws the underlying
  /// error so the caller can classify it.
  Future<GradeComponent> gradeComponentFor(
    CourseSection section, {
    ClassicGradeRetryPolicy? retryPolicy,
    bool Function()? isStale,
    void Function(GradeSubjectRetryEvent event)? onRetryEvent,
  }) => _observe(() async {
    // Fresh listing to get the current form for this section
    final listedTargets = await _gradeTargetsFromListing();
    _GradeTarget target = listedTargets
        .where((t) => t.courseSectionId == section.courseSectionId)
        .firstOrNull!;
    // Note: null check above ensures target is non-null

    final policy = retryPolicy ?? const ClassicGradeRetryPolicy();
    var attempt = 0;

    while (true) {
      attempt++;

      if (isStale?.call() == true) {
        throw const ClassicStaleGradeOperationException();
      }

      // Emit started for this attempt
      onRetryEvent?.call(
        GradeSubjectRetryEvent(
          stage: GradeRetryStage.started,
          courseSectionId: section.courseSectionId,
          description: target.description,
          attempt: attempt,
          kind: null,
        ),
      );

      try {
        final result = await _gradeReportForTarget(target);
        if (result == null) {
          throw const ClassicFormatException('class has no Ver Notas submenu');
        }
        // Success
        onRetryEvent?.call(
          GradeSubjectRetryEvent(
            stage: GradeRetryStage.succeeded,
            courseSectionId: section.courseSectionId,
            description: target.description,
            attempt: attempt,
            kind: null,
          ),
        );
        return parseCourseGrades(
          result.report,
          description: target.description,
          courseHeader: result.courseHeader,
          periodText: target.periodText,
        );
      } catch (error) {
        final kind = classifyClassicGradeFailure(error);

        appLog(
          'SIGAA grades: subject ${section.courseSectionId} attempt $attempt failed (${kind.name})',
        );

        // Determine if we should retry: next attempt number is attempt + 1
        final nextAttempt = attempt + 1;
        final shouldRetry = isRetryableFailureKind(kind) && policy.allowsRetry(nextAttempt);

        if (shouldRetry) {
          onRetryEvent?.call(
            GradeSubjectRetryEvent(
              stage: GradeRetryStage.scheduled,
              courseSectionId: section.courseSectionId,
              description: target.description,
              attempt: nextAttempt,
              kind: kind,
            ),
          );
          await policy.waitBefore(nextAttempt, delay: policy.delay);

          // Refresh target: invalidate listing cache and rebuild from fresh listing
          // to get a fresh ViewState (same as wrong-course recovery).
          final refreshed = await _refreshedTarget(target);
          if (refreshed != null) {
            target = refreshed;
          }
          // If refresh fails, keep using the previous target
          continue;
        }

        // No retry: either permanent failure or retryable but budget exhausted
        final isExhausted = isRetryableFailureKind(kind);
        onRetryEvent?.call(
          GradeSubjectRetryEvent(
            stage: isExhausted ? GradeRetryStage.exhausted : GradeRetryStage.failed,
            courseSectionId: section.courseSectionId,
            description: target.description,
            attempt: attempt,
            kind: kind,
          ),
        );

        rethrow;
      }
    }
  });

  /// Academic indices and curricular progress shown in the portal profile.
  Future<AcademicSummary> academicSummary() => _observe(() async {
    final html = await _get(portalPath);
    return parseAcademicSummary(parseDocument(html), origin);
  });

  /// Portal (home) news — raw JS arrays, no DOM round-trip needed.
  Future<List<PortalNews>> portalNews() => _observe(
    () async {
      final html = await _get(portalPath);
      final items = parsePortalNews(html);
      final assignments = RegExp(
        r'\bfcontent(?:Cur)?\s*\[\d+\]\s*=',
        dotAll: true,
      ).allMatches(html).length;
      appLog(
        'SIGAA news parse: responseChars=${html.length}, '
        'newsArrayAssignments=$assignments, parsedItems=${items.length}',
      );
      return items;
    },
    isEmpty: (items) => items.isEmpty,
  );

  /// Full text behind a portal-news preview (SIGAA's news panel target).
  static const String portalNewsDetailPath = '/sigaa/portais/docente/viewNoticia.jsf';

  /// The preview in `fcontent` ends with "…"; tapping a row fetches the
  /// full story from the same detail endpoint the site's news panel uses.
  Future<PortalNewsDetail> portalNewsDetail(PortalNews item) => _observe(() async {
    final path =
        '$portalNewsDetailPath?id=${Uri.encodeComponent(item.id)}'
        '&ajaxRequest=true';
    return parsePortalNewsDetail(parseDocument(await _get(path)));
  });

  /// "Minhas activities": evaluation/quiz/assignment dates from the portal's
  /// `#assessment-portal` box — the same page fetch as courseSections/news, served
  /// from the 60 s GET cache.
  Future<List<Activity>> activities() => _observe(
    () async {
      final html = await _get(portalPath);
      final document = parseDocument(html);
      final table = document.querySelector('#avaliacao-portal > table');
      final rows = table?.querySelectorAll('tbody tr').length ?? 0;
      final items = parseActivities(document);
      appLog(
        'SIGAA activities parse: responseChars=${html.length}, '
        'assessmentTable=${table != null}, tableRows=$rows, '
        'parsedItems=${items.length}',
      );
      return items;
    },
    isEmpty: (items) => items.isEmpty,
  );

  /// Opens a class page (portal command link → JSF POST).
  Future<Document> openCourseSection(String courseSectionId) => _observe(() async {
    final html = await _get(portalPath);
    final form = parseCourseSectionOpenForm(
      parseDocument(html),
      courseSectionId,
      origin,
    );
    appLog(
      'SIGAA course open: portal form action=${form.action.path}, '
      'fields=${form.fields.keys.toList()}',
    );
    try {
      return await _post(form, validateCourseSection: true);
    } catch (error, stackTrace) {
      if (error is ClassicNeedsRelinkException) rethrow;
      try {
        final fallback = await _courseSectionFormFromListing(
          courseSectionId,
        );
        return await _post(
          fallback.form,
          validateCourseSection: true,
          expectedCourseCode: fallback.courseCode,
        );
      } catch (fallbackError) {
        appLog(
          'SIGAA course open fallback failed '
          '(${fallbackError.runtimeType})',
        );
        Error.throwWithStackTrace(error, stackTrace);
      }
    }
  });

  /// "Principal": lessons, toggling a paginated page to the list view so
  /// every lesson shows.
  Future<List<LessonPlanEntry>> lessons(Document course) => _observe(
    () async {
      final expectedCourseCode = _courseCodeFromHeader(
        courseCodeLine(course) ?? '',
      );
      var page = await _submenu(
        course,
        'Principal',
        expectedCourseCode: expectedCourseCode,
      );
      if (lessonViewType(page) == 'paged') {
        final toggle = lessonListToggle(page, origin);
        if (toggle != null) {
          page = await _post(
            toggle,
            validateCourseSection: true,
            expectedCourseCode: expectedCourseCode,
          );
        }
      }
      return parseLessons(page, origin);
    },
    isEmpty: (items) => items.isEmpty,
  );

  /// "Participantes": teachers and classmates.
  Future<ParticipantsPage> participants(Document course) => _observe(() async {
    final expectedCourseCode = _courseCodeFromHeader(
      courseCodeLine(course) ?? '',
    );
    return parseParticipants(
      await _submenu(
        course,
        'Participantes',
        expectedCourseCode: expectedCourseCode,
      ),
      origin,
    );
  });

  /// "Frequência": class absence totals and per-day attendance records.
  /// Some classes do not expose this submenu, which is distinct from a page
  /// format failure and is rendered as unavailable by the UI.
  Future<AbsenceList?> absences(Document course) => _observe(
    () async {
      try {
        final expectedCourseCode = _courseCodeFromHeader(
          courseCodeLine(course) ?? '',
        );
        return parseAbsences(
          await _submenu(
            course,
            'Frequência',
            expectedCourseCode: expectedCourseCode,
          ),
        );
      } on ClassicSubmenuAbsentException {
        return null;
      }
    },
    isEmpty: (result) => result == null,
  );

  /// Reads one class's attendance page by opening it from the portal.
  ///
  /// Throws on fetch/parse failures and on an expired session; a class with no
  /// attendance submenu is not a failure and returns [SubjectAttendance.absences]
  /// as null.
  Future<SubjectAttendance> attendanceFor(CourseSection section) => _observe(() async {
    final course = await openCourseSection(section.courseSectionId);
    return SubjectAttendance(
      courseSection: section,
      absences: await absences(course),
    );
  });

  /// Attendance for every current-semester class, in portal order.
  ///
  /// Classes are read sequentially because the WebView transport serializes
  /// JSF requests. A failure in one class becomes an error row; a dead session
  /// aborts the whole load so the UI can offer the re-link prompt instead of
  /// labeling every remaining class as broken.
  Future<List<SubjectAttendance>> attendanceSummary({
    void Function(AttendanceLoadProgress progress)? onProgress,
    void Function(SubjectAttendance subject)? onSubjectLoaded,
  }) async {
    final observer = _captureObserver();
    try {
      final sections = await courseSections();
      final results = <SubjectAttendance>[];
      appLog('SIGAA attendance: found ${sections.length} current classes');
      onProgress?.call(
        AttendanceLoadProgress(completed: 0, total: sections.length),
      );

      for (var index = 0; index < sections.length; index++) {
        final section = sections[index];
        appLog(
          'SIGAA attendance: opening class ${index + 1}/${sections.length}',
        );
        onProgress?.call(
          AttendanceLoadProgress(
            completed: index,
            total: sections.length,
            currentSubject: section.name,
          ),
        );

        SubjectAttendance result;
        try {
          result = await attendanceFor(section);
        } on ClassicNeedsRelinkException {
          rethrow;
        } catch (error) {
          _report(_outcomeForError(error), observer: observer);
          result = SubjectAttendance(courseSection: section, error: error);
        }
        results.add(result);
        onSubjectLoaded?.call(result);
        onProgress?.call(
          AttendanceLoadProgress(completed: index + 1, total: sections.length),
        );
      }
      if (sections.isEmpty) {
        _report(ServiceHealthOutcome.expectedEmpty, observer: observer);
      } else if (results.every((item) => item.error != null)) {
        _report(_outcomeForError(results.first.error!), observer: observer);
      } else {
        _report(ServiceHealthOutcome.success, observer: observer);
      }
      return results;
    } catch (error) {
      _report(_outcomeForError(error), observer: observer);
      rethrow;
    }
  }

  /// "Notícias": class news rows (each carries its opener form).
  Future<List<CourseNews>> courseNews(Document course) => _observe(
    () async {
      final expectedCourseCode = _courseCodeFromHeader(
        courseCodeLine(course) ?? '',
      );
      return parseCourseNews(
        await _submenu(
          course,
          'Notícias',
          expectedCourseCode: expectedCourseCode,
        ),
        origin,
      );
    },
    isEmpty: (items) => items.isEmpty,
  );

  /// "Tarefas": the assignment list. A courseSection whose menu has no such
  /// section is empty; delivery happens only through [submitTask].
  Future<List<Task>> tasks(Document course) => _observe(
    () async {
      try {
        final expectedCourseCode = _courseCodeFromHeader(
          courseCodeLine(course) ?? '',
        );
        return parseTasks(
          await _submenu(
            course,
            'Tarefas',
            expectedCourseCode: expectedCourseCode,
          ),
          origin,
        );
      } on ClassicSubmenuAbsentException {
        return const [];
      }
    },
    isEmpty: (items) => items.isEmpty,
  );

  /// Opens the read-only view of a task that has already been submitted.
  /// The task's delivery/open form is deliberately never used here.
  Future<TaskSubmissionDetails> taskSubmission(Task task) => _observe(() async {
    final form = task.viewSubmissionForm;
    if (!task.submitted || form == null) {
      throw const ClassicFormatException('task has no submitted-work view');
    }
    return parseTaskSubmission(await _post(form), origin);
  });

  /// Downloads a file from an existing submission using its read-only link.
  Future<Uint8List> downloadTaskSubmissionFile(TaskSubmissionFile file) => _observe(() async {
    if (file.uri.origin != origin.origin) {
      throw const ClassicFormatException(
        'submission file is not same-origin',
      );
    }
    final bytes = await source.getBytes(file.uri);
    _guardBytes(bytes);
    return bytes;
  });

  /// Submits the pending task only when explicitly invoked by the delivery UI.
  Future<void> submitTask(
    Task task, {
    required String fileName,
    required Uint8List fileBytes,
    required String comments,
  }) => _observe(() async {
    final opener = task.openSubmissionForm;
    if (task.submitted || !task.canSubmit || opener == null) {
      throw const ClassicFormatException(
        'task is not available for submission',
      );
    }
    if (fileBytes.isEmpty || fileBytes.length > 10 * 1024 * 1024) {
      throw const ClassicFormatException(
        'task attachment must be between 1 byte and 10 MB',
      );
    }
    final deliveryPage = await _post(opener);
    final form = parseTaskDeliveryForm(deliveryPage, origin);
    final fields = Map<String, String>.of(form.fields)
      ..[form.commentsField] = comments
      ..[form.submitField] = form.submitValue;
    final response = await source.postMultipart(
      form.action,
      fields,
      fileField: form.fileField,
      fileName: fileName,
      fileBytes: fileBytes,
    );
    _guard(response);
    if (response.contains('idEnviar') && response.contains('multipart/form-data')) {
      throw const ClassicException('SIGAA did not confirm the task submission');
    }
  });

  /// "Questionários": the quiz list. Starting an attempt and sending answers
  /// are separate, explicitly user-confirmed calls below.
  Future<List<Quiz>> quizzes(Document course) => _observe(
    () async {
      try {
        final expectedCourseCode = _courseCodeFromHeader(
          courseCodeLine(course) ?? '',
        );
        return parseQuizzes(
          await _submenu(
            course,
            'Questionários',
            expectedCourseCode: expectedCourseCode,
          ),
          origin,
        );
      } on ClassicSubmenuAbsentException {
        return const [];
      }
    },
    isEmpty: (items) => items.isEmpty,
  );

  /// Opens the instructions page for one quiz ("Responder"). SIGAA only
  /// counts the attempt after [startQuizAttempt], not on this page.
  Future<QuizIntro> quizIntro(Quiz quiz) => _observe(() async {
    final form = quiz.openAnswersForm;
    if (form == null) {
      throw const ClassicFormatException('quiz has no answering page');
    }
    return parseQuizIntro(await _post(form), origin);
  });

  /// Follows "Acessar Questionário", which starts a new attempt (or resumes
  /// an unfinished one) and returns the answering page.
  Future<QuizAttempt> startQuizAttempt(QuizIntro intro) => _observe(() async {
    final form = intro.accessForm;
    if (form == null) {
      throw const ClassicFormatException('quiz cannot be started');
    }
    return parseQuizAttempt(await _post(form), origin);
  });

  /// Read-only result of an attempt that was already sent.
  Future<QuizResult> quizResult(Quiz quiz) => _observe(() async {
    final form = quiz.viewAnswersForm;
    if (form == null) {
      throw const ClassicFormatException('quiz has no submitted result');
    }
    return quizResultFromForm(form);
  });

  /// Opens a result through the "Visualizar Resultado" form shown on the
  /// quiz's instructions page.
  Future<QuizResult> quizResultFromForm(JsfForm form) => _observe(() async {
    return parseQuizResult(await _post(form));
  });

  /// Sends a quiz only after the UI's explicit confirmation. Every question
  /// must be answered before this method is called; the check is repeated
  /// here so no unanswered attempt can leave the device.
  ///
  /// Returns the result summary when SIGAA answers with one; otherwise null
  /// and the caller shows a generic confirmation.
  Future<QuizResult?> submitQuiz(
    QuizAttempt attempt,
    List<QuizAnswer> answers,
  ) => _observe(() async {
    final byField = <String, QuizAnswer>{
      for (final answer in answers) answer.fieldName: answer,
    };
    for (final question in attempt.questions) {
      if (question.kind == QuizQuestionKind.unsupported) {
        throw const ClassicException(
          'quiz has a question type the app cannot answer',
        );
      }
      final answer = byField[question.fieldName];
      if (answer == null || !answer.isAnswered) {
        throw const ClassicException('quiz has unanswered questions');
      }
    }

    final fields = <MapEntry<String, String>>[...attempt.baseFields.entries];
    for (final answer in answers) {
      final text = answer.text.trim();
      if (text.isNotEmpty) {
        fields.add(MapEntry(answer.fieldName, answer.text));
      }
      for (final value in answer.values) {
        fields.add(MapEntry(answer.fieldName, value));
      }
    }
    fields.add(MapEntry(attempt.submitField, attempt.submitValue));

    final html = await source.postFields(attempt.submitAction, fields);
    _guard(html);
    final document = parseDocument(html);
    if (_questionPageIsStillOpen(document)) {
      throw const ClassicException('SIGAA did not confirm the quiz submission');
    }
    if (document.querySelector('table#resultado') == null) return null;
    try {
      return parseQuizResult(document);
    } on ClassicFormatException {
      return null;
    }
  });

  /// Authenticated image inside a quiz question (`/shared/verImagem`).
  Future<Uint8List> quizImage(Uri uri) => _observe(() async {
    if (uri.origin != origin.origin) {
      throw const ClassicException('quiz image is not same-origin');
    }
    final bytes = await source.getBytes(uri);
    _guardBytes(bytes);
    return bytes;
  });

  static bool _questionPageIsStillOpen(Document document) {
    if (document.querySelector('table.tabelaQuestionario') != null) return true;
    for (final input in document.querySelectorAll('input[type="submit"]')) {
      if ((input.attributes['name'] ?? '').endsWith('enviarRespostas')) {
        return true;
      }
    }
    return false;
  }

  /// Opens one class-news detail via its stored command-link form.
  Future<CourseNewsDetail> newsDetail(CourseNews newsItem) => _observe(() async {
    final form = newsItem.openForm;
    if (form == null) {
      throw const ClassicFormatException('news item has no open form');
    }
    return parseCourseNewsDetail(await _post(form));
  });

  /// Downloads a lesson attachment: replays its `jsfcljs` command and
  /// returns the streamed bytes (a dead session answers with the login
  /// HTML instead — [_guardBytes] turns that into the re-link prompt).
  Future<Uint8List> downloadAttachment(Attachment attachment) => _observe(() async {
    final command = attachment.command;
    if (command == null) {
      throw const ClassicFormatException(
        'attachment has no download command',
      );
    }
    final bytes = await source.postBytes(command.action, command.fields);
    _guardBytes(bytes);
    return bytes;
  });

  // ---------------------------------------------------------------- internals

  Future<String> _get(String path) async {
    final html = await source.get(path);
    _guard(html);
    return html;
  }

  Future<Document> _submenu(
    Document course,
    String label, {
    String? expectedCourseCode,
  }) async {
    return _post(
      parseSubmenu(course, label, origin),
      validateCourseSection: true,
      expectedCourseCode: expectedCourseCode,
    );
  }

  static GradeScrapeSection _scrapeSectionFor(_GradeTarget target) {
    final period = parsePeriodText(target.periodText);
    return GradeScrapeSection(
      courseSectionId: target.courseSectionId,
      description: target.description,
      courseCode: target.courseCode,
      year: period.$1 == 0 ? null : period.$1,
      term: period.$2 == 0 ? null : period.$2,
    );
  }

  /// The portal's embedded class form can be stale: SIGAA sometimes answers
  /// with the portal again. Rebuild the command from the canonical `turmas.jsf`
  /// listing, as the SIGAA client does, then retry the class open once.
  Future<({JsfForm form, String courseCode})> _courseSectionFormFromListing(
    String courseSectionId,
  ) async {
    final targets = await _gradeTargetsFromListing();
    for (final target in targets) {
      if (target.courseSectionId == courseSectionId) {
        return (form: target.form, courseCode: target.courseCode);
      }
    }
    throw ClassicFormatException(
      'course section $courseSectionId was not found in the SIGAA class list',
    );
  }

  /// Parses SIGAA's current and historic class rows. Period labels group the
  /// rows; the button column carries the JSF command form for opening a class.
  Future<List<_GradeTarget>> _gradeTargetsFromListing() async {
    final html = await _get(coursesPath);
    final document = parseDocument(html);
    final table = document.querySelector('table.listagem');
    if (table == null) {
      throw const ClassicFormatException('SIGAA class list has no table');
    }

    int? titleIndex;
    int? buttonIndex;
    final headerCells = table.querySelectorAll('thead > tr td');
    for (var index = 0; index < headerCells.length; index++) {
      switch (cellText(headerCells[index])) {
        case 'Disciplina':
          titleIndex = index;
        case '':
          buttonIndex = index;
      }
    }
    if (titleIndex == null || buttonIndex == null) {
      throw const ClassicFormatException(
        'SIGAA class list has no course or open-class column',
      );
    }

    final targets = <_GradeTarget>[];
    final seen = <String>{};
    String? periodText;
    for (final row in table.querySelectorAll('tbody > tr')) {
      final cells = row.querySelectorAll('td');
      if (cells.isEmpty) continue;
      if (cells.first.classes.contains('periodo')) {
        periodText = cellText(cells.first);
        continue;
      }
      if (periodText == null || titleIndex >= cells.length || buttonIndex >= cells.length) {
        continue;
      }

      final fullName = cellText(cells[titleIndex]);
      final nameParts = fullName.split(' - ');
      if (nameParts.isEmpty) continue;
      final courseCode = nameParts.first.trim();
      final description = nameParts.skip(1).join(' - ').trim();
      final onclick = cells[buttonIndex].querySelector('a[onclick]')?.attributes['onclick'];
      if (onclick == null) {
        throw const ClassicFormatException(
          'SIGAA class row has no open-class command',
        );
      }
      final form = parseCommandLink(document, onclick, origin);
      final courseSectionId = form.fields['idTurma'];
      if (courseSectionId == null || courseSectionId.isEmpty) {
        throw const ClassicFormatException('SIGAA class row has no class id');
      }
      if (!seen.add(courseSectionId)) continue;

      targets.add((
        courseSectionId: courseSectionId,
        courseCode: courseCode,
        description: description.isEmpty ? fullName : description,
        periodText: periodText,
        form: form,
      ));
    }
    return targets;
  }

  /// Refreshes a target by invalidating the class-listing cache and rebuilding
  /// the target from a fresh listing. This provides a fresh ViewState for retries
  /// (transient/jsfState failures), matching the wrong-course recovery behavior.
  /// Returns the refreshed target if found, or null if the subject is missing
  /// from the fresh listing.
  Future<_GradeTarget?> _refreshedTarget(_GradeTarget target) async {
    appLog('SIGAA grades: refreshing target for ${target.courseSectionId}');
    source.invalidateCache(coursesPath);
    final freshTargets = await _gradeTargetsFromListing();
    final freshTarget = freshTargets
        .where((t) => t.courseSectionId == target.courseSectionId)
        .firstOrNull;
    if (freshTarget == null) {
      appLog(
        'SIGAA grades: section ${target.courseSectionId} not found in fresh listing',
      );
      return null;
    }
    return freshTarget;
  }

  Future<({Document report, String courseHeader})?> _gradeReportForTarget(
    _GradeTarget target, {
    bool retryWrongCourse = true,
  }) async {
    try {
      final course = await _post(
        target.form,
        validateCourseSection: true,
        expectedCourseCode: target.courseCode,
      );

      final courseHeader = courseCodeLine(course)!;
      JsfForm form;
      try {
        form = parseSubmenu(course, 'Ver Notas', origin);
      } on ClassicSubmenuAbsentException {
        return null;
      }

      final report = await _post(
        form,
        expectedGradeCourseCode: target.courseCode,
      );

      return (report: report, courseHeader: courseHeader);
    } on ClassicWrongCourseException {
      if (!retryWrongCourse) rethrow;
      appLog(
        'SIGAA grades: class mismatch; invalidating cache and retrying once',
      );
      final freshTarget = await _refreshedTarget(target);
      if (freshTarget == null) {
        rethrow;
      }
      return _gradeReportForTarget(freshTarget, retryWrongCourse: false);
    }
  }

  static String _courseCodeFromHeader(String header) =>
      header.replaceFirst(RegExp(r'\s+-\s*$'), '').split(' - ').first.trim();

  Future<Document> _post(
    JsfForm form, {
    bool validateCourseSection = false,
    String? expectedCourseCode,
    String? expectedGradeCourseCode,
  }) async {
    final html = await source.post(form.action, form.fields);
    _guard(html);
    final doc = parseDocument(html);
    if (validateCourseSection) {
      final courseHeader = courseCodeLine(doc);
      final responseCode = courseHeader == null ? null : _courseCodeFromHeader(courseHeader);
      if (courseHeader == null ||
          (expectedCourseCode != null && responseCode != expectedCourseCode)) {
        appLog(
          'SIGAA class response validation failed: action=${form.action.path}, '
          'responseChars=${html.length}, classMarker=${courseHeader != null}, '
          'courseCodeMatches=${expectedCourseCode == null || responseCode == expectedCourseCode}',
        );
        // SIGAA can answer a command link with *another* class's page (its
        // "current class" server state) — the same trap sigaa-api guards.
        throw const ClassicWrongCourseException(
          'response belongs to a different class',
        );
      }
    }
    if (expectedGradeCourseCode != null) {
      final reportHeader = cellText(doc.querySelector('#relatorio h3'));
      final reportCode = _courseCodeFromHeader(reportHeader);
      if (reportHeader.isEmpty || reportCode != expectedGradeCourseCode) {
        appLog('SIGAA grade report course mismatch; code check failed');
        throw const ClassicWrongCourseException(
          'grade response belongs to a different class',
        );
      }
    }
    return doc;
  }

  /// Session-death and captcha markers; a healthy portal contains neither
  /// (verified against `portal_replay.html`).
  static void _guard(String html) {
    if (html.contains('expirada.jsp') || html.contains('user.login')) {
      throw const ClassicNeedsRelinkException();
    }
    if (html.contains('Verificação captcha necessária')) {
      throw const ClassicException('captcha challenge required');
    }
  }

  /// Same markers over a *download* response: only the head is inspected
  /// (a real file never grows past its first 64 KB of HTML this way).
  static void _guardBytes(Uint8List bytes) {
    final head = bytes.length > 64 * 1024 ? bytes.sublist(0, 64 * 1024) : bytes;
    _guard(utf8.decode(head, allowMalformed: true));
  }
}

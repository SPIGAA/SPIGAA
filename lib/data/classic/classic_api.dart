/// Fetch + parse orchestration over the classic website.
///
/// The HTML source is abstract: production runs it on the linked WebView
/// (`ClassicDataController`), tests feed saved fixtures through a fake —
/// same code path, no network, no WebView.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:html/dom.dart';

import '../../core/models/classic.dart';
import '../../core/models/grades.dart';
import '../../core/models/quiz.dart';
import '../logging.dart';
import 'classic_errors.dart';
import 'classic_session_queue.dart';
import 'course_parser.dart';
import 'html_text.dart';
import 'jsf.dart';
import 'lessons_parser.dart';
import 'members_parser.dart';
import 'news_parser.dart';
import 'portal_parser.dart';
import 'quiz_attempt_parser.dart';
import 'quizzes_parser.dart';
import 'tasks_parser.dart';
import 'task_submission_parser.dart';
import 'task_delivery_parser.dart';
import 'absence_parser.dart';
import 'grades_parser.dart';

typedef _GradeTarget = ({
  String courseSectionId,
  String courseCode,
  String description,
  String periodText,
  JsfForm form,
});

/// Where classic pages come from: same-origin GETs, JSF POSTs, and
/// byte-streaming reads for existing files.
abstract interface class ClassicHtmlSource {
  Future<String> get(String path);

  /// Same-origin GET whose response is an existing file rather than HTML.
  Future<Uint8List> getBytes(Uri url);

  Future<String> post(Uri action, Map<String, String> fields);

  /// Like [post], but preserves repeated field names (SIGAA's checkbox groups
  /// post one entry per selected value).
  Future<String> postFields(Uri action, List<MapEntry<String, String>> fields);

  /// Replays [action] as a POST and returns the response body as bytes
  /// (SIGAA streams attachments straight from the JSF command).
  Future<Uint8List> postBytes(Uri action, Map<String, String> fields);

  /// Sends a user-confirmed task attachment as a multipart form submission.
  Future<String> postMultipart(
    Uri action,
    Map<String, String> fields, {
    required String fileField,
    required String fileName,
    required Uint8List fileBytes,
  });
}

/// Fetches classic-site pages through [source] and parses them into models.
class ClassicApi {
  ClassicApi(this.source, {Uri? origin, ClassicSessionCoordinator? coordinator})
    : origin = origin ?? Uri.parse('https://sigaa.ifsc.edu.br'),
      // Every API created from the same source shares one session queue. A
      // host already owns that queue: a different coordinator would split
      // ownership of one session and is rejected. Non-host test sources keep
      // their private queue unless one is supplied explicitly.
      coordinator = (source is ClassicSessionHost &&
              coordinator != null &&
              !identical(
                coordinator,
                (source as ClassicSessionHost).sessionCoordinator,
              ))
          ? throw ArgumentError(
              'a ClassicSessionHost already owns the session coordinator',
            )
          : coordinator ??
              (source is ClassicSessionHost
                  ? (source as ClassicSessionHost).sessionCoordinator
                  : ClassicSessionCoordinator());

  final ClassicHtmlSource source;
  final Uri origin;

  /// Session-wide coordinator for stateful scraping workflows.
  final ClassicSessionCoordinator coordinator;

  /// Runs one complete stateful workflow with exclusive session ownership.
  /// Exposed for callers that must keep several API calls in one lease.
  Future<T> runWithSession<T>(
    String label,
    Future<T> Function(ClassicSessionLease lease) body, {
    ClassicOperationPriority priority = ClassicOperationPriority.normal,
  }) => coordinator.run(label, body, priority: priority);

  /// Every protected API entry point goes through here. Nested calls pass the
  /// current [lease] and reuse it instead of acquiring the queue again.
  Future<T> _operation<T>(
    String label,
    Future<T> Function(ClassicSessionLease lease) body, {
    ClassicOperationPriority priority = ClassicOperationPriority.normal,
    ClassicSessionLease? lease,
  }) => coordinator.run(label, body, priority: priority, parentLease: lease);

  /// The portal page: feeds both the class list and the news box.
  static const String portalPath = '/sigaa/portais/discente/discente.jsf';

  /// SIGAA's canonical class list; it can reopen a class when a portal form is
  /// stale or the portal POST returns its home page instead of the class.
  static const String coursesPath = '/sigaa/portais/discente/turmas.jsf';

  /// Enrolled classes, from the portal's "Componente Curricular" table.
  Future<List<CourseSection>> courseSections({ClassicSessionLease? lease}) =>
      _operation('classic course sections', (owner) async {
        final html = await _get(portalPath);
        return parseCourseSections(parseDocument(html));
      }, lease: lease);

  /// Grades only from the classes shown on the main student portal (the
  /// current semester). `turmas.jsf` supplies reliable open forms for those
  /// IDs, but its archived periods are deliberately excluded.
  ///
  /// [onProgress] fires once the current classes are known and again before
  /// and after each report, so the UI can show which subject is being read.
  /// [onGradeLoaded] fires as soon as each subject's report is parsed, so the
  /// screen can populate subjects while the remaining reports are fetched.
  Future<List<GradeComponent>> gradeComponents({
    void Function(GradesLoadProgress progress)? onProgress,
    void Function(GradeComponent grade)? onGradeLoaded,
    ClassicSessionLease? lease,
  }) async {
    // The subject list is one short background job. Each report is then its
    // own job: SIGAA's current class changes inside a report, so no other flow
    // may share that lease, but user work can run between subjects.
    final targets = await _operation(
      'classic grades setup',
      (owner) async {
        final currentSections = await courseSections(lease: owner);
        final listedTargets = await _gradeTargetsFromListing();
        final targetsById = {
          for (final target in listedTargets) target.courseSectionId: target,
        };
        final missingIds = currentSections
            .where(
              (section) => !targetsById.containsKey(section.courseSectionId),
            )
            .map((section) => section.courseSectionId)
            .toList();
        if (missingIds.isNotEmpty) {
          throw const ClassicFormatException(
            'one or more current classes are missing from the classic class list',
          );
        }
        return currentSections
            .map((section) => targetsById[section.courseSectionId]!)
            .toList(growable: false);
      },
      priority: ClassicOperationPriority.low,
      lease: lease,
    );
    final grades = <GradeComponent>[];
    appLog('classic grades: found ${targets.length} current-semester classes');
    onProgress?.call(GradesLoadProgress(completed: 0, total: targets.length));

    for (var index = 0; index < targets.length; index++) {
      final target = targets[index];
      appLog('classic grades: opening report ${index + 1}/${targets.length}');
      onProgress?.call(
        GradesLoadProgress(
          completed: index,
          total: targets.length,
          currentSubject: target.description,
        ),
      );
      final result = await _operation(
        'classic grades ${target.description}',
        (owner) => _gradeReportForTarget(target),
        priority: ClassicOperationPriority.low,
        lease: lease,
      );
      if (result == null) {
        appLog('classic grades: class has no Ver Notas submenu');
      } else {
        final grade = parseCourseGrades(
          result.report,
          description: target.description,
          courseHeader: result.courseHeader,
          periodText: target.periodText,
        );
        grades.add(grade);
        onGradeLoaded?.call(grade);
      }
      onProgress?.call(
        GradesLoadProgress(completed: index + 1, total: targets.length),
      );
    }
    return grades;
  }

  /// Academic indices and curricular progress shown in the portal profile.
  Future<AcademicSummary> academicSummary({ClassicSessionLease? lease}) =>
      _operation('classic academic summary', (owner) async {
        final html = await _get(portalPath);
        return parseAcademicSummary(parseDocument(html), origin);
      }, lease: lease);

  /// Portal (home) news — raw JS arrays, no DOM round-trip needed.
  Future<List<PortalNews>> portalNews({ClassicSessionLease? lease}) =>
      _operation('classic portal news', (owner) async {
        final html = await _get(portalPath);
        final items = parsePortalNews(html);
        final assignments = RegExp(
          r'\bfcontent(?:Cur)?\s*\[\d+\]\s*=',
          dotAll: true,
        ).allMatches(html).length;
        appLog(
          'classic portal news parse: responseChars=${html.length}, '
          'newsArrayAssignments=$assignments, parsedItems=${items.length}',
        );
        return items;
      }, lease: lease);

  /// Full text behind a portal-news preview (SIGAA's news panel target).
  static const String portalNewsDetailPath =
      '/sigaa/portais/docente/viewNoticia.jsf';

  /// The preview in `fcontent` ends with "…"; tapping a row fetches the
  /// full story from the same detail endpoint the site's news panel uses.
  Future<PortalNewsDetail> portalNewsDetail(
    PortalNews item, {
    ClassicSessionLease? lease,
  }) => _operation('classic portal news detail', (owner) async {
    final path =
        '$portalNewsDetailPath?id=${Uri.encodeComponent(item.id)}'
        '&ajaxRequest=true';
    return parsePortalNewsDetail(parseDocument(await _get(path)));
  }, lease: lease);

  /// "Minhas activities": evaluation/quiz/assignment dates from the portal's
  /// `#assessment-portal` box — the same page fetch as courseSections/news, served
  /// from the 60 s GET cache.
  Future<List<Activity>> activities({ClassicSessionLease? lease}) =>
      _operation('classic activities', (owner) async {
        final html = await _get(portalPath);
        final document = parseDocument(html);
        final table = document.querySelector('#avaliacao-portal > table');
        final rows = table?.querySelectorAll('tbody tr').length ?? 0;
        final items = parseActivities(document);
        appLog(
          'classic activities parse: responseChars=${html.length}, '
          'assessmentTable=${table != null}, tableRows=$rows, '
          'parsedItems=${items.length}',
        );
        return items;
      }, lease: lease);

  /// Opens a class page (portal command link → JSF POST).
  Future<Document> openCourseSection(
    String courseSectionId, {
    ClassicSessionLease? lease,
  }) => _operation(
    'open class $courseSectionId',
    (owner) => _openCourseSection(courseSectionId, owner),
    lease: lease,
  );

  /// Opens a subject and fetches its initial tab in one exclusive operation.
  ///
  /// This is the atomic boundary the class-detail screen uses: no background
  /// flow can open a different subject between the class POST and the submenu
  /// POST that would otherwise use a stale command form.
  Future<({Document course, Object? tab})> openCourseSectionAndTab(
    String courseSectionId,
    int tabIndex, {
    ClassicSessionLease? lease,
  }) => _operation(
    'open class $courseSectionId + tab $tabIndex',
    (owner) async {
      final course = await _openCourseSection(courseSectionId, owner);
      final tab = await _loadClassTab(course, courseSectionId, tabIndex, owner);
      return (course: course, tab: tab);
    },
    lease: lease,
  );

  /// Loads one class tab on demand. Each load establishes its own validated
  /// subject context inside the shared queue.
  Future<Object?> loadClassTab(
    Document course,
    String courseSectionId,
    int tabIndex, {
    ClassicSessionLease? lease,
  }) => _operation(
    'class tab $tabIndex',
    (owner) => _loadClassTab(course, courseSectionId, tabIndex, owner),
    lease: lease,
  );

  Future<Object?> _loadClassTab(
    Document course,
    String courseSectionId,
    int tabIndex,
    ClassicSessionLease owner,
  ) => switch (tabIndex) {
    0 => lessons(
      course,
      courseSectionId: courseSectionId,
      lease: owner,
    ),
    1 => participants(
      course,
      courseSectionId: courseSectionId,
      lease: owner,
    ),
    2 => courseNews(
      course,
      courseSectionId: courseSectionId,
      lease: owner,
    ),
    3 => absences(
      course,
      courseSectionId: courseSectionId,
      lease: owner,
    ),
    4 => tasks(course, courseSectionId: courseSectionId, lease: owner),
    5 => quizzes(course, courseSectionId: courseSectionId, lease: owner),
    _ => throw ClassicFormatException('unknown class tab index $tabIndex'),
  };

  Future<Document> _openCourseSection(
    String courseSectionId,
    ClassicSessionLease owner,
  ) async {
    // The canonical listing is the source of truth for the expected subject.
    // Without it, SIGAA can answer the portal command with whichever class its
    // server-side session currently has open, and that wrong page would become
    // the base for every later tab in this screen.
    final expected = await _courseSectionFormFromListing(courseSectionId);
    final html = await _get(portalPath);
    final form = parseCourseSectionOpenForm(
      parseDocument(html),
      courseSectionId,
      origin,
    );
    appLog(
      'classic course open: portal form action=${form.action.path}, '
      'fields=${form.fields.keys.toList()}',
    );
    try {
      return await _post(
        form,
        validateCourseSection: true,
        expectedCourseCode: expected.courseCode,
      );
    } catch (error, stackTrace) {
      if (error is ClassicNeedsRelinkException) rethrow;
      try {
        return await _post(
          expected.form,
          validateCourseSection: true,
          expectedCourseCode: expected.courseCode,
        );
      } catch (fallbackError) {
        appLog(
          'classic course open fallback failed '
          '(${fallbackError.runtimeType})',
        );
        Error.throwWithStackTrace(error, stackTrace);
      }
    }
  }

  /// "Principal": lessons, toggling a paginated page to the list view so
  /// every lesson shows.
  Future<List<LessonPlanEntry>> lessons(
    Document course, {
    String? courseSectionId,
    ClassicSessionLease? lease,
  }) => _operation('class lessons', (owner) async {
    final expected = _expectedCourseCode(course);
    var page = await _submenu(
      course,
      'Principal',
      courseSectionId: courseSectionId,
      lease: owner,
    );
    if (lessonViewType(page) == 'paged') {
      final toggle = lessonListToggle(page, origin);
      if (toggle != null) {
        page = await _post(
          toggle,
          validateCourseSection: true,
          expectedCourseCode: expected,
        );
      }
    }
    return parseLessons(page, origin);
  }, lease: lease);

  /// "Participantes": teachers and classmates.
  Future<ParticipantsPage> participants(
    Document course, {
    String? courseSectionId,
    ClassicSessionLease? lease,
  }) => _operation('class participants', (owner) async {
    return parseParticipants(
      await _submenu(
        course,
        'Participantes',
        courseSectionId: courseSectionId,
        lease: owner,
      ),
      origin,
    );
  }, lease: lease);

  /// "Frequência": class absence totals and per-day attendance records.
  /// Some classes do not expose this submenu, which is distinct from a page
  /// format failure and is rendered as unavailable by the UI.
  Future<AbsenceList?> absences(
    Document course, {
    String? courseSectionId,
    ClassicSessionLease? lease,
  }) => _operation('class absences', (owner) async {
    try {
      return parseAbsences(
        await _submenu(
          course,
          'Frequência',
          courseSectionId: courseSectionId,
          lease: owner,
        ),
      );
    } on ClassicSubmenuAbsentException {
      return null;
    }
  }, lease: lease);

  /// "Notícias": class news rows (each carries its opener form).
  Future<List<CourseNews>> courseNews(
    Document course, {
    String? courseSectionId,
    ClassicSessionLease? lease,
  }) => _operation('class news', (owner) async {
    return parseCourseNews(
      await _submenu(
        course,
        'Notícias',
        courseSectionId: courseSectionId,
        lease: owner,
      ),
      origin,
    );
  }, lease: lease);

  /// "Tarefas": the assignment list. A courseSection whose menu has no such
  /// section is empty; delivery happens only through [submitTask].
  Future<List<Task>> tasks(
    Document course, {
    String? courseSectionId,
    ClassicSessionLease? lease,
  }) => _operation('class tasks', (owner) async {
    try {
      return parseTasks(
        await _submenu(
          course,
          'Tarefas',
          courseSectionId: courseSectionId,
          lease: owner,
        ),
        origin,
      );
    } on ClassicSubmenuAbsentException {
      return const [];
    }
  }, lease: lease);

  /// Opens the read-only view of a task that has already been submitted.
  /// The task's delivery/open form is deliberately never used here.
  Future<TaskSubmissionDetails> taskSubmission(
    Task task, {
    ClassicSessionLease? lease,
  }) => _operation('task submission view', (owner) async {
    final form = task.viewSubmissionForm;
    if (!task.submitted || form == null) {
      throw const ClassicFormatException('task has no submitted-work view');
    }
    return parseTaskSubmission(await _post(form), origin);
  }, lease: lease);

  /// Downloads a file from an existing submission using its read-only link.
  Future<Uint8List> downloadTaskSubmissionFile(
    TaskSubmissionFile file, {
    ClassicSessionLease? lease,
  }) => _operation('task submission file', (owner) async {
    if (file.uri.origin != origin.origin) {
      throw const ClassicFormatException('submission file is not same-origin');
    }
    final bytes = await source.getBytes(file.uri);
    _guardBytes(bytes);
    return bytes;
  }, lease: lease);

  /// Submits the pending task only when explicitly invoked by the delivery UI.
  Future<void> submitTask(
    Task task, {
    required String fileName,
    required Uint8List fileBytes,
    required String comments,
    ClassicSessionLease? lease,
  }) => _operation(
    'task delivery',
    (owner) async {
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
      // The opener POST and the multipart send must share one lease: the
      // delivery form is only valid for the task SIGAA currently has open.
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
      if (response.contains('idEnviar') &&
          response.contains('multipart/form-data')) {
        throw const ClassicException(
          'SIGAA did not confirm the task submission',
        );
      }
    },
    priority: ClassicOperationPriority.high,
    lease: lease,
  );

  /// "Questionários": the quiz list. Starting an attempt and sending answers
  /// are separate, explicitly user-confirmed calls below.
  Future<List<Quiz>> quizzes(
    Document course, {
    String? courseSectionId,
    ClassicSessionLease? lease,
  }) => _operation('class quizzes', (owner) async {
    try {
      return parseQuizzes(
        await _submenu(
          course,
          'Questionários',
          courseSectionId: courseSectionId,
          lease: owner,
        ),
        origin,
      );
    } on ClassicSubmenuAbsentException {
      return const [];
    }
  }, lease: lease);

  /// Opens the instructions page for one quiz ("Responder"). SIGAA only
  /// counts the attempt after [startQuizAttempt], not on this page.
  Future<QuizIntro> quizIntro(
    Quiz quiz, {
    ClassicSessionLease? lease,
  }) => _operation('quiz intro', (owner) async {
    final form = quiz.openAnswersForm;
    if (form == null) {
      throw const ClassicFormatException('quiz has no answering page');
    }
    return parseQuizIntro(await _post(form), origin);
  }, priority: ClassicOperationPriority.high, lease: lease);

  /// Follows "Acessar Questionário", which starts a new attempt (or resumes
  /// an unfinished one) and returns the answering page.
  Future<QuizAttempt> startQuizAttempt(
    QuizIntro intro, {
    ClassicSessionLease? lease,
  }) => _operation('quiz start attempt', (owner) async {
    final form = intro.accessForm;
    if (form == null) {
      throw const ClassicFormatException('quiz cannot be started');
    }
    return parseQuizAttempt(await _post(form), origin);
  }, priority: ClassicOperationPriority.high, lease: lease);

  /// Re-reads the instructions and starts/resumes in one high-priority lease.
  ///
  /// The UI shows the risk disclosure before calling this, then hands the
  /// returned attempt straight to the answering screen — no other flow can
  /// navigate SIGAA between the two state-changing posts.
  Future<QuizAttempt> startQuizFrom(
    Quiz quiz, {
    ClassicSessionLease? lease,
  }) => _operation(
    'quiz intro + start',
    (owner) async {
      final intro = await quizIntro(quiz, lease: owner);
      return startQuizAttempt(intro, lease: owner);
    },
    priority: ClassicOperationPriority.high,
    lease: lease,
  );

  /// Read-only result of an attempt that was already sent.
  Future<QuizResult> quizResult(
    Quiz quiz, {
    ClassicSessionLease? lease,
  }) => _operation('quiz result', (owner) async {
    final form = quiz.viewAnswersForm;
    if (form == null) {
      throw const ClassicFormatException('quiz has no submitted result');
    }
    return quizResultFromForm(form, lease: owner);
  }, priority: ClassicOperationPriority.high, lease: lease);

  /// Opens a result through the "Visualizar Resultado" form shown on the
  /// quiz's instructions page.
  Future<QuizResult> quizResultFromForm(
    JsfForm form, {
    ClassicSessionLease? lease,
  }) => _operation('quiz result', (owner) async {
    return parseQuizResult(await _post(form));
  }, priority: ClassicOperationPriority.high, lease: lease);

  /// Sends a quiz only after the UI's explicit confirmation. Every question
  /// must be answered before this method is called; the check is repeated
  /// here so no unanswered attempt can leave the device.
  ///
  /// Returns the result summary when SIGAA answers with one; otherwise null
  /// and the caller shows a generic confirmation.
  Future<QuizResult?> submitQuiz(
    QuizAttempt attempt,
    List<QuizAnswer> answers, {
    ClassicSessionLease? lease,
  }) => _operation(
    'quiz submit',
    (owner) async {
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
        throw const ClassicException(
          'SIGAA did not confirm the quiz submission',
        );
      }
      if (document.querySelector('table#resultado') == null) return null;
      try {
        return parseQuizResult(document);
      } on ClassicFormatException {
        return null;
      }
    },
    priority: ClassicOperationPriority.high,
    lease: lease,
  );

  /// Authenticated image inside a quiz question (`/shared/verImagem`).
  Future<Uint8List> quizImage(
    Uri uri, {
    ClassicSessionLease? lease,
  }) => _operation('quiz image', (owner) async {
    if (uri.origin != origin.origin) {
      throw const ClassicException('quiz image is not same-origin');
    }
    final bytes = await source.getBytes(uri);
    _guardBytes(bytes);
    return bytes;
  }, priority: ClassicOperationPriority.high, lease: lease);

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
  Future<CourseNewsDetail> newsDetail(
    CourseNews newsItem, {
    ClassicSessionLease? lease,
  }) => _operation('class news detail', (owner) async {
    final form = newsItem.openForm;
    if (form == null) {
      throw const ClassicFormatException('news item has no open form');
    }
    return parseCourseNewsDetail(await _post(form));
  }, lease: lease);

  /// Downloads a lesson attachment: replays its `jsfcljs` command and
  /// returns the streamed bytes (a dead session answers with the login
  /// HTML instead — [_guardBytes] turns that into the re-link prompt).
  Future<Uint8List> downloadAttachment(
    Attachment attachment, {
    ClassicSessionLease? lease,
  }) => _operation('attachment download', (owner) async {
    final command = attachment.command;
    if (command == null) {
      throw const ClassicFormatException('attachment has no download command');
    }
    final bytes = await source.postBytes(command.action, command.fields);
    _guardBytes(bytes);
    return bytes;
  }, lease: lease);

  // ---------------------------------------------------------------- internals

  Future<String> _get(String path) async {
    final html = await source.get(path);
    _guard(html);
    return html;
  }

  /// Posts one submenu command after proving which class it belongs to.
  ///
  /// A generic `#linkCodigoTurma` marker is not enough: SIGAA can answer a
  /// command with whichever class its server-side session currently has open.
  /// The expected course code comes from the command's own document and is
  /// checked on every response. On mismatch the canonical `turmas.jsf` form
  /// reopens the class and the submenu is posted once more.
  Future<Document> _submenu(
    Document course,
    String label, {
    String? courseSectionId,
    ClassicSessionLease? lease,
    bool retryWrongCourse = true,
  }) async {
    // Parse the menu first: a class without that entry is a legitimate empty
    // tab, not a missing subject context.
    final form = parseSubmenu(course, label, origin);
    final expectedCode = _expectedCourseCode(course);
    try {
      return await _post(
        form,
        validateCourseSection: true,
        expectedCourseCode: expectedCode,
      );
    } on ClassicWrongCourseException {
      if (!retryWrongCourse || courseSectionId == null) rethrow;
      appLog('classic submenu "$label" context mismatch; reopening once');
      final fallback = await _courseSectionFormFromListing(courseSectionId);
      final reopened = await _post(
        fallback.form,
        validateCourseSection: true,
        expectedCourseCode: fallback.courseCode,
      );
      final retryForm = parseSubmenu(reopened, label, origin);
      return await _post(
        retryForm,
        validateCourseSection: true,
        expectedCourseCode: fallback.courseCode,
      );
    }
  }

  /// Course code carried by a class page, or an explicit failure when the
  /// page cannot establish a subject context at all.
  String _expectedCourseCode(Document course) {
    final header = courseCodeLine(course);
    if (header == null) {
      throw const ClassicFormatException('class page has no course code');
    }
    final code = _courseCodeFromHeader(header);
    if (code.isEmpty) {
      throw const ClassicFormatException('class page has an empty course code');
    }
    return code;
  }

  /// The portal's embedded class form can be stale: SIGAA sometimes answers
  /// with the portal again. Rebuild the command from the canonical `turmas.jsf`
  /// listing, as the classic client does, then retry the class open once.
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
      'course section $courseSectionId was not found in the classic class list',
    );
  }

  /// Parses SIGAA's current and historic class rows. Period labels group the
  /// rows; the button column carries the JSF command form for opening a class.
  Future<List<_GradeTarget>> _gradeTargetsFromListing() async {
    final html = await _get(coursesPath);
    final document = parseDocument(html);
    final table = document.querySelector('table.listagem');
    if (table == null) {
      throw const ClassicFormatException('classic class list has no table');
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
        'classic class list has no course or open-class column',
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
      if (periodText == null ||
          titleIndex >= cells.length ||
          buttonIndex >= cells.length) {
        continue;
      }

      final fullName = cellText(cells[titleIndex]);
      final nameParts = fullName.split(' - ');
      if (nameParts.isEmpty) continue;
      final courseCode = nameParts.first.trim();
      final description = nameParts.skip(1).join(' - ').trim();
      final onclick = cells[buttonIndex]
          .querySelector('a[onclick]')
          ?.attributes['onclick'];
      if (onclick == null) {
        throw const ClassicFormatException(
          'classic class row has no open-class command',
        );
      }
      final form = parseCommandLink(document, onclick, origin);
      final courseSectionId = form.fields['idTurma'];
      if (courseSectionId == null || courseSectionId.isEmpty) {
        throw const ClassicFormatException('classic class row has no class id');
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

      return (
        report: await _post(form, expectedGradeCourseCode: target.courseCode),
        courseHeader: courseHeader,
      );
    } on ClassicWrongCourseException {
      if (!retryWrongCourse) rethrow;
      appLog('classic grades: class mismatch; reopening and retrying once');
      return _gradeReportForTarget(target, retryWrongCourse: false);
    }
  }

  String _courseCodeFromHeader(String header) =>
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
      final responseCode = courseHeader == null
          ? null
          : _courseCodeFromHeader(courseHeader);
      if (courseHeader == null ||
          (expectedCourseCode != null && responseCode != expectedCourseCode)) {
        appLog(
          'classic class response validation failed: action=${form.action.path}, '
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
        appLog('classic grade report course mismatch; code check failed');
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

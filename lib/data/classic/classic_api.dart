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
import '../logging.dart';
import 'classic_errors.dart';
import 'course_parser.dart';
import 'html_text.dart';
import 'jsf.dart';
import 'lessons_parser.dart';
import 'members_parser.dart';
import 'news_parser.dart';
import 'portal_parser.dart';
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
  ClassicApi(this.source, {Uri? origin})
    : origin = origin ?? Uri.parse('https://sigaa.ifsc.edu.br');

  final ClassicHtmlSource source;
  final Uri origin;

  /// The portal page: feeds both the class list and the news box.
  static const String portalPath = '/sigaa/portais/discente/discente.jsf';

  /// SIGAA's canonical class list; it can reopen a class when a portal form is
  /// stale or the portal POST returns its home page instead of the class.
  static const String coursesPath = '/sigaa/portais/discente/turmas.jsf';

  /// Enrolled classes, from the portal's "Componente Curricular" table.
  Future<List<CourseSection>> courseSections() async {
    final html = await _get(portalPath);
    return parseCourseSections(parseDocument(html));
  }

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
  }) async {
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
        'one or more current classes are missing from the classic class list',
      );
    }
    final targets = currentSections
        .map((section) => targetsById[section.courseSectionId]!)
        .toList(growable: false);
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
      final result = await _gradeReportForTarget(target);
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
  Future<AcademicSummary> academicSummary() async {
    final html = await _get(portalPath);
    return parseAcademicSummary(parseDocument(html), origin);
  }

  /// Portal (home) news — raw JS arrays, no DOM round-trip needed.
  Future<List<PortalNews>> portalNews() async {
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
  }

  /// Full text behind a portal-news preview (SIGAA's news panel target).
  static const String portalNewsDetailPath =
      '/sigaa/portais/docente/viewNoticia.jsf';

  /// The preview in `fcontent` ends with "…"; tapping a row fetches the
  /// full story from the same detail endpoint the site's news panel uses.
  Future<PortalNewsDetail> portalNewsDetail(PortalNews item) async {
    final path =
        '$portalNewsDetailPath?id=${Uri.encodeComponent(item.id)}'
        '&ajaxRequest=true';
    return parsePortalNewsDetail(parseDocument(await _get(path)));
  }

  /// "Minhas activities": evaluation/quiz/assignment dates from the portal's
  /// `#assessment-portal` box — the same page fetch as courseSections/news, served
  /// from the 60 s GET cache.
  Future<List<Activity>> activities() async {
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
  }

  /// Opens a class page (portal command link → JSF POST).
  Future<Document> openCourseSection(String courseSectionId) async {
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
      return await _post(form, validateCourseSection: true);
    } catch (error, stackTrace) {
      if (error is ClassicNeedsRelinkException) rethrow;
      try {
        final fallback = await _courseSectionFormFromListing(courseSectionId);
        return await _post(
          fallback.form,
          validateCourseSection: true,
          expectedCourseCode: fallback.courseCode,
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
  Future<List<LessonPlanEntry>> lessons(Document course) async {
    var page = await _submenu(course, 'Principal');
    if (lessonViewType(page) == 'paged') {
      final toggle = lessonListToggle(page, origin);
      if (toggle != null) {
        page = await _post(toggle, validateCourseSection: true);
      }
    }
    return parseLessons(page, origin);
  }

  /// "Participantes": teachers and classmates.
  Future<ParticipantsPage> participants(Document course) async {
    return parseParticipants(await _submenu(course, 'Participantes'), origin);
  }

  /// "Frequência": class absence totals and per-day attendance records.
  /// Some classes do not expose this submenu, which is distinct from a page
  /// format failure and is rendered as unavailable by the UI.
  Future<AbsenceList?> absences(Document course) async {
    try {
      return parseAbsences(await _submenu(course, 'Frequência'));
    } on ClassicSubmenuAbsentException {
      return null;
    }
  }

  /// "Notícias": class news rows (each carries its opener form).
  Future<List<CourseNews>> courseNews(Document course) async {
    return parseCourseNews(await _submenu(course, 'Notícias'), origin);
  }

  /// "Tarefas": the assignment list. A courseSection whose menu has no such
  /// section is empty; delivery happens only through [submitTask].
  Future<List<Task>> tasks(Document course) async {
    try {
      return parseTasks(await _submenu(course, 'Tarefas'), origin);
    } on ClassicSubmenuAbsentException {
      return const [];
    }
  }

  /// Opens the read-only view of a task that has already been submitted.
  /// The task's delivery/open form is deliberately never used here.
  Future<TaskSubmissionDetails> taskSubmission(Task task) async {
    final form = task.viewSubmissionForm;
    if (!task.submitted || form == null) {
      throw const ClassicFormatException('task has no submitted-work view');
    }
    return parseTaskSubmission(await _post(form), origin);
  }

  /// Downloads a file from an existing submission using its read-only link.
  Future<Uint8List> downloadTaskSubmissionFile(TaskSubmissionFile file) async {
    if (file.uri.origin != origin.origin) {
      throw const ClassicFormatException('submission file is not same-origin');
    }
    final bytes = await source.getBytes(file.uri);
    _guardBytes(bytes);
    return bytes;
  }

  /// Submits the pending task only when explicitly invoked by the delivery UI.
  Future<void> submitTask(
    Task task, {
    required String fileName,
    required Uint8List fileBytes,
    required String comments,
  }) async {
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
    if (response.contains('idEnviar') &&
        response.contains('multipart/form-data')) {
      throw const ClassicException('SIGAA did not confirm the task submission');
    }
  }

  /// "Questionários": the quiz list — **view-only** (plan M6; nothing is
  /// ever answered). A courseSection whose menu has no such section is empty.
  Future<List<Quiz>> quizzes(Document course) async {
    try {
      return parseQuizzes(await _submenu(course, 'Questionários'), origin);
    } on ClassicSubmenuAbsentException {
      return const [];
    }
  }

  /// Opens one class-news detail via its stored command-link form.
  Future<CourseNewsDetail> newsDetail(CourseNews newsItem) async {
    final form = newsItem.openForm;
    if (form == null) {
      throw const ClassicFormatException('news item has no open form');
    }
    return parseCourseNewsDetail(await _post(form));
  }

  /// Downloads a lesson attachment: replays its `jsfcljs` command and
  /// returns the streamed bytes (a dead session answers with the login
  /// HTML instead — [_guardBytes] turns that into the re-link prompt).
  Future<Uint8List> downloadAttachment(Attachment attachment) async {
    final command = attachment.command;
    if (command == null) {
      throw const ClassicFormatException('attachment has no download command');
    }
    final bytes = await source.postBytes(command.action, command.fields);
    _guardBytes(bytes);
    return bytes;
  }

  // ---------------------------------------------------------------- internals

  Future<String> _get(String path) async {
    final html = await source.get(path);
    _guard(html);
    return html;
  }

  Future<Document> _submenu(Document course, String label) async {
    return _post(
      parseSubmenu(course, label, origin),
      validateCourseSection: true,
    );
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

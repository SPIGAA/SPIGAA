/// Models parsed from the classic SIGAA (JSF) website HTML.
///
/// Pure data (no Flutter imports — see docs/architecture.md). Navigation
/// metadata ([JsfForm]) travels with the objects that need a follow-up POST,
/// so screens never touch raw HTML.
library;

/// A JSF command-link form: POST target plus the merged hidden-input and
/// `jsfcljs(...)` parameters (mirrors sigaa-api's `parseJSFCLJS`).
class JsfForm {
  const JsfForm({required this.action, required this.fields});

  final Uri action;
  final Map<String, String> fields;
}

/// One enrolled class from the portal's "Componente Curricular" table.
class CourseSection {
  const CourseSection({
    required this.courseSectionId,
    required this.name,
    this.location,
    this.scheduleText,
  });

  final String courseSectionId;
  final String name;

  /// "Sala C104" — the Local column, when present.
  final String? location;

  /// Raw schedule cell ("6T12 *"), straight from the portal.
  final String? scheduleText;
}

/// One date on a class's SIGAA attendance list.
class AbsenceDay {
  const AbsenceDay({
    required this.dateText,
    required this.numOfAbsences,
    this.date,
  });

  /// Date as displayed by SIGAA, kept verbatim for dates it cannot parse.
  final String dateText;
  final DateTime? date;
  final int numOfAbsences;
}

/// Attendance totals and per-day absence records from the class's
/// "Frequência" page.
class AbsenceList {
  const AbsenceList({
    required this.list,
    required this.totalAbsences,
    required this.maxAbsences,
  });

  final List<AbsenceDay> list;
  final int totalAbsences;
  final int maxAbsences;

  int get remainingAbsences =>
      (maxAbsences - totalAbsences).clamp(0, maxAbsences);

  double get absenceRatio =>
      maxAbsences <= 0 ? 0 : (totalAbsences / maxAbsences).clamp(0.0, 1.0);
}

/// Attendance for one enrolled class on the app-wide Attendance summary.
///
/// A class without a "Frequência" submenu has neither [absences] nor [error]
/// (see [unavailable]); a class whose page could not be read carries the
/// failure in [error] so the summary can isolate it and still show the others.
class SubjectAttendance {
  const SubjectAttendance({
    required this.courseSection,
    this.absences,
    this.error,
  });

  final CourseSection courseSection;
  final AbsenceList? absences;
  final Object? error;

  /// The class exposes no attendance page at all.
  bool get unavailable => absences == null && error == null;

  /// The absence limit was reached (or the page reports zero allowed).
  bool get isAtLimit =>
      absences != null && absences!.totalAbsences >= absences!.maxAbsences;
}

/// Progress of a whole-subject attendance load, so the screen can show which
/// subject is currently being read instead of an indefinite spinner.
class AttendanceLoadProgress {
  const AttendanceLoadProgress({
    required this.completed,
    required this.total,
    this.currentSubject,
  });

  /// Subjects processed in this load.
  final int completed;

  /// Subjects this load will process.
  final int total;

  /// Subject whose page is currently being opened, or null between subjects.
  final String? currentSubject;

  /// Display fraction in `0..1`; the subject being read counts as the current
  /// step. Null while [total] is still unknown.
  double? get fraction {
    if (total == 0) return null;
    final step = currentSubject == null ? completed : completed + 1;
    return (step / total).clamp(0.0, 1.0).toDouble();
  }
}

/// One academic index shown in the classic portal (MC, IRA, IECH, IEPL, IEA,
/// or CAA). The title is SIGAA's expanded acronym description.
class AcademicIndex {
  const AcademicIndex({
    required this.acronym,
    required this.title,
    required this.value,
  });

  final String acronym;
  final String title;
  final String value;
}

/// The student's degree-progress figures from the portal's
/// "Integralizações" section.
class CourseIntegralization {
  const CourseIntegralization({
    this.pendingRequiredHours,
    this.pendingElectiveHours,
    this.totalCurriculumHours,
    this.percentComplete,
    this.percentText,
  });

  /// Raw values are kept as shown by SIGAA (usually hours).
  final String? pendingRequiredHours;
  final String? pendingElectiveHours;
  final String? totalCurriculumHours;

  /// Numeric 0–100 value used to draw the progress indicator.
  final double? percentComplete;

  /// Original percentage label, e.g. "40% Integralizado".
  final String? percentText;
}

/// Academic indices and curricular progress extracted from the student portal.
class AcademicSummary {
  const AcademicSummary({
    required this.indices,
    this.integralization,
    this.indicesDetailForm,
  });

  final List<AcademicIndex> indices;
  final CourseIntegralization? integralization;

  /// The classic site's "Detalhar" JSF command, retained for a future
  /// detail view without exposing raw HTML to the UI.
  final JsfForm? indicesDetailForm;
}

/// Portal (home) news item — title and a **truncated** preview are embedded
/// in the page's `fcontent` JS arrays; the full story lives behind the
/// `viewNoticia.jsf` endpoint (see `PortalNewsDetail`).
class PortalNews {
  const PortalNews({
    required this.id,
    required this.title,
    required this.description,
    this.link,
    this.coordination = false,
  });

  final String id;
  final String title;
  final String description;

  /// External "Saiba mais" target when the snippet itself links out (the
  /// portal normally uses `#`; the real target is on the detail page).
  final Uri? link;

  /// True when the item came from the coordination box (`fcontentCur`).
  final bool coordination;
}

/// Full story behind one portal-news preview row (`viewNoticia.jsf?id=…`).
class PortalNewsDetail {
  const PortalNewsDetail({
    required this.content,
    this.dateText,
    this.date,
    this.link,
  });

  /// Body text without the repeated heading or the registration date.
  final String content;

  /// Raw "Notícia cadastrada em …" line, kept verbatim.
  final String? dateText;

  final DateTime? date;

  /// The detail page's "Saiba mais" / inline external link.
  final Uri? link;
}

/// One attachment row from a lesson topic (`div.item` with an icon).
///
/// Files carry a `jsfcljs` command (replay it to stream the bytes — see
/// `ClassicApi.downloadAttachment`); videos/external links carry an `href`;
/// tasks/quizzes/... open internal provider pages the app doesn't
/// render, so they travel by name only.
class Attachment {
  const Attachment({required this.name, this.command, this.link});

  /// Label as shown on the site (usually the uploaded file name).
  final String name;

  /// JSF command that streams the file (downloadable attachments).
  final JsfForm? command;

  /// Direct target for link-style attachments (videos, external pages).
  final Uri? link;

  /// True when [command] or [link] gives the chip something to do.
  bool get actionable => command != null || link != null;
}

/// A lesson entry from the class "Principal" tab (`.topico-aula`).
class LessonPlanEntry {
  const LessonPlanEntry({
    required this.title,
    required this.content,
    this.dateText,
    this.start,
    this.end,
    this.attachments = const [],
  });

  /// Title with the parenthetical dates stripped (when they parsed).
  final String title;

  /// Lesson body as plain text with line breaks (text-style attachments
  /// included; binary attachments listed separately in [attachments]).
  final String content;

  /// The raw parenthetical date range ("02/10/2026 - 03/10/2026"), kept so
  /// nothing is lost when SIGAA writes a format the parser can't date.
  final String? dateText;

  final DateTime? start;
  final DateTime? end;

  /// Attachment rows (files to download, links to open, internal-page
  /// shortcuts shown by name only).
  final List<Attachment> attachments;
}

/// Role of a class participant.
enum ParticipantRole { teacher, student }

/// A class participant (teacher/student), with the cookie-less `verFoto`
/// photo URL when the person has one.
class Participant {
  const Participant({
    required this.name,
    required this.role,
    this.photo,
    this.education,
  });

  final String name;
  final ParticipantRole role;
  final Uri? photo;
  final String? education;
}

/// A class-news row from the "Notícias" submenu (`.listing`).
class CourseNews {
  const CourseNews({
    required this.id,
    required this.title,
    this.dateText,
    this.openForm,
  });

  final String id;
  final String title;

  /// Raw date text from the list row, when it looks like a date.
  final String? dateText;

  /// Form that fetches the content (the list only carries titles).
  final JsfForm? openForm;
}

/// Opened class-news content (`ul.form` detail page).
class CourseNewsDetail {
  const CourseNewsDetail({required this.content, this.date, this.dateText});

  final String content;
  final DateTime? date;
  final String? dateText;
}

/// The "Participantes" tab result, split by role.
class ParticipantsPage {
  const ParticipantsPage({required this.teachers, required this.students});

  final List<Participant> teachers;
  final List<Participant> students;
}

/// Chip shown for a task row — source buttons are authoritative (plan M6):
/// `submitted` first, then whether the submit button exists; `scheduled` means
/// the task has not opened yet.
enum TaskStatus { delivered, scheduled, pending, unavailable }

/// Chip shown for a "Questionários" row — same button signals, plus the
/// scheduled window (`scheduled` before `start`).
enum QuizStatus { answered, scheduled, available, unavailable }

/// One row of a course section's "Tarefas" listing — **view-only**: the app never
/// delivers anything (plan M6 mandate). The stored forms are read
/// navigation for M6b: `openSubmissionForm` renders the delivery page,
/// `viewSubmissionForm` shows what was already sent.
class Task {
  const Task({
    required this.title,
    required this.description,
    required this.dateText,
    this.start,
    this.end,
    required this.hasGrade,
    required this.isGroupTask,
    required this.submitted,
    required this.canSubmit,
    required this.isPastDeadline,
    required this.status,
    this.viewSubmissionForm,
    this.openSubmissionForm,
  });

  final String title;

  /// The description row that follows the date row (may span lines).
  final String description;

  /// Raw date cell, verbatim ("01/10/2026 08:00 ~ 09/10/2026 23:59") —
  /// the same keep-raw policy as the lesson dates.
  final String dateText;

  final DateTime? start;
  final DateTime? end;

  /// The "Nota" column contains something other than "Não" — the task is graded.
  final bool hasGrade;

  /// The task came from the "Tarefas Em Grupo" table.
  final bool isGroupTask;

  /// "Visualizar entrega" button present — the site's truth that something
  /// was already delivered.
  final bool submitted;

  /// "Entregar" button present — the site still offers delivery.
  final bool canSubmit;

  /// Deadline passed while nothing was delivered (parse-time clock); the
  /// date line renders in the error colour.
  final bool isPastDeadline;

  /// Chip computed at parse time (see `parseTasks`).
  final TaskStatus status;

  /// Read-only navigation to the "what was sent" page (never a send).
  final JsfForm? viewSubmissionForm;

  /// Read-only navigation to the delivery page (instructions/attachment;
  /// its submit form is a do-not-parse zone — plan M6).
  final JsfForm? openSubmissionForm;
}

/// Read-only content from a task's "Visualizar Tarefa Enviada/Corrigida"
/// page. It contains no form or delivery control.
class TaskSubmissionDetails {
  const TaskSubmissionDetails({
    required this.submittedFiles,
    required this.submissionComments,
    required this.gradeText,
    required this.correctionComments,
    required this.correctionFiles,
  });

  final List<TaskSubmissionFile> submittedFiles;
  final String submissionComments;
  final String gradeText;
  final String correctionComments;
  final List<TaskSubmissionFile> correctionFiles;
}

/// Existing file attached to a submission or its correction. [uri] is for
/// read/download navigation only; there is intentionally no upload metadata.
class TaskSubmissionFile {
  const TaskSubmissionFile({required this.name, required this.uri});

  final String name;
  final Uri uri;
}

/// One row of a course section's "Questionários" listing. Tapping a row is a
/// user action that opens the instructions or the submitted summary; nothing
/// is sent until the user confirms.
class Quiz {
  const Quiz({
    required this.title,
    required this.startText,
    required this.endText,
    this.start,
    this.end,
    required this.submitted,
    required this.canRespond,
    required this.isPastDeadline,
    required this.status,
    this.viewAnswersForm,
    this.openAnswersForm,
  });

  final String title;

  /// Raw start/end cells, verbatim (each may be empty).
  final String startText;
  final String endText;

  final DateTime? start;
  final DateTime? end;

  /// "Visualizar respostas" button present — answers were already sent.
  final bool submitted;

  /// "Responder" button present — the site still offers answering.
  final bool canRespond;

  /// Window closed while nothing was sent (parse-time clock).
  final bool isPastDeadline;

  /// Chip computed at parse time (see `parseQuizzes`).
  final QuizStatus status;

  /// Read-only navigation to the submitted-answers page (never a send).
  final JsfForm? viewAnswersForm;

  /// Opens SIGAA's instructions page for this quiz. It does not count an
  /// attempt; that happens only after the user accepts the risk notice.
  final JsfForm? openAnswersForm;
}

/// One portal activity row (`#avaliacao-portal`): an
/// evaluation, quiz or assignment date the professor registered in the
/// class's virtual environment.
class Activity {
  const Activity({
    required this.courseName,
    required this.type,
    required this.title,
    required this.dateText,
    this.date,
    this.completed = false,
  });

  /// Course the activity belongs to.
  final String courseName;

  /// Activity type; empty when the row has no `Tipo:` prefix.
  final String type;

  /// Activity title as displayed by the source portal.
  final String title;

  /// Raw date cell, verbatim ("02/10/2026", with a time when the cell has
  /// one) — the same keep-raw policy as the lesson dates.
  final String dateText;

  /// Parsed deadline; null when the cell held no recognizable date.
  final DateTime? date;

  /// `check.png` in the row, or the deadline passed (a date-only cell
  /// counts as passed once its day is over — see `parseActivities`).
  final bool completed;
}

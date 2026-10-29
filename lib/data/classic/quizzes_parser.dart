/// Parses the course section "Questionários" listing — **view-only** (plan
/// M6: the app never answers a quiz; forms are recorded for reads only).
///
/// Evidence: sigaa-api's `getQuizzes()` (`sigaa-course-student.ts:684-760`)
/// — `.listing` rows: title `td[0]`, start `td[1]`, end `td[2]`, send
/// button `td[3]`, view button `td[4]` (each an `a[onclick]` jsfcljs).
///
/// [now] decides the clock-dependent fields (`status`, `isPastDeadline`);
/// buttons are the ground truth for what the site still offers.
library;

import 'package:html/dom.dart';

import '../../core/models/classic.dart';
import 'classic_errors.dart';
import 'html_text.dart';
import 'jsf.dart';
import 'brazilian_date.dart';

List<Quiz> parseQuizzes(
  Document doc,
  Uri origin, {
  DateTime? now,
}) {
  final referenceTime = now ?? DateTime.now();
  final quizzes = <Quiz>[];

  for (final row in doc.querySelectorAll('.listing tr[class]')) {
    final cells = row.querySelectorAll('td');
    if (cells.length < 5) continue;
    final title = cellText(cells[0]);
    if (title.isEmpty) continue;

    final startText = cellText(cells[1]);
    final endText = cellText(cells[2]);
    final start = parseBrazilianDate(startText);
    final end = parseBrazilianDate(endText);
    final canRespond = cells[3].querySelector('a[onclick]') != null;
    final submitted = cells[4].querySelector('a[onclick]') != null;

    quizzes.add(
      Quiz(
        title: title,
        startText: startText,
        endText: endText,
        start: start,
        end: end,
        submitted: submitted,
        canRespond: canRespond,
        isPastDeadline:
            !submitted && end != null && !referenceTime.isBefore(end),
        status: _status(
          submitted: submitted,
          canRespond: canRespond,
          start: start,
          now: referenceTime,
        ),
        viewAnswersForm: _formOrNull(doc, row, 4, origin),
        openAnswersForm: _formOrNull(doc, row, 3, origin),
      ),
    );
  }
  return quizzes;
}

/// Buttons first, window second: `answered` when the view button exists,
/// `scheduled` before the start date, `available` while answering is
/// offered, `unavailable` otherwise.
QuizStatus _status({
  required bool submitted,
  required bool canRespond,
  required DateTime? start,
  required DateTime now,
}) {
  if (submitted) return QuizStatus.answered;
  final isFuture = start != null && now.isBefore(start);
  if (canRespond) {
    return isFuture ? QuizStatus.scheduled : QuizStatus.available;
  }
  return isFuture ? QuizStatus.scheduled : QuizStatus.unavailable;
}

/// Best-effort extraction of the row's command link (see tasks_parser).
JsfForm? _formOrNull(Document doc, Element row, int celula, Uri origin) {
  final cells = row.querySelectorAll('td');
  if (cells.length <= celula) return null;
  final onclick = cells[celula]
      .querySelector('a[onclick]')
      ?.attributes['onclick'];
  if (onclick == null) return null;
  try {
    return parseCommandLink(doc, onclick, origin);
  } on ClassicFormatException {
    return null;
  }
}

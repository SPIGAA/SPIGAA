/// Parses the course section "Questionários" listing.
///
/// The "Responder" command opens SIGAA's instructions page; the app only
/// posts it when the user taps a row, then asks for a risk acknowledgement
/// before starting the counted attempt.
///
/// Evidence: sigaa-api's `getQuizzes()` (`sigaa-course-student.ts:684-760`)
/// — `.listing` rows: title `td[0]`, start `td[1]`, end `td[2]`, send
/// button `td[3]`, view button `td[4]` (each an `a[onclick]` jsfcljs).
///
/// [now] decides the clock-dependent fields (`status`, `isPastDeadline`);
/// buttons are the ground truth for what the site still offers.
library;

import 'package:html/dom.dart';

import 'package:spigaa/core/models/classic.dart';
import 'package:spigaa/data/classic/classic_errors.dart';
import 'package:spigaa/data/classic/html_text.dart';
import 'package:spigaa/data/classic/jsf.dart';
import 'package:spigaa/data/classic/brazilian_date.dart';

List<Quiz> parseQuizzes(Document doc, Uri origin, {DateTime? now}) {
  final referenceTime = now ?? DateTime.now();
  final quizzes = <Quiz>[];

  for (final row in doc.querySelectorAll('.listing tr[class]')) {
    final cells = row.querySelectorAll('td');
    if (cells.length < 3) continue;
    final title = cellText(cells[0]);
    if (title.isEmpty) continue;

    final startText = cellText(cells[1]);
    final endText = cellText(cells[2]);
    final start = parseBrazilianDate(startText);
    final end = parseBrazilianDate(endText);

    // SIGAA usually keeps five columns, but once no attempt remains it may
    // drop the empty "Responder" cell entirely. Detect the remaining command
    // by position and, for shortened rows, by its onclick text.
    final thirdAction = _linkAt(cells, 3);
    final Element? respondLink;
    final Element? viewLink;
    if (cells.length >= 5) {
      respondLink = thirdAction;
      viewLink = _linkAt(cells, 4);
    } else if (thirdAction != null && _isSendCommand(thirdAction)) {
      respondLink = thirdAction;
      viewLink = null;
    } else {
      respondLink = null;
      viewLink = thirdAction;
    }
    final canRespond = respondLink != null;
    final submitted = viewLink != null;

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
        viewAnswersForm: _formFromLink(doc, viewLink, origin),
        openAnswersForm: _formFromLink(doc, respondLink, origin),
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

Element? _linkAt(List<Element> cells, int index) =>
    cells.length > index ? cells[index].querySelector('a[onclick]') : null;

/// A command that sends/starts work, as opposed to a read-only view link.
bool _isSendCommand(Element link) {
  final value = '${link.attributes['onclick'] ?? ''} ${cellText(link)}'
      .toLowerCase();
  // SIGAA's view commands commonly contain "QuestionarioRespostas" or
  // "Visualizar" in their generated component id, so classify send first by
  // an explicit send command id and fall back to localized button text.
  final id = link.attributes['id']?.toLowerCase() ?? '';
  if (id.contains('enviar')) return true;
  if (id.contains('visualizar') || id.contains('respostas')) return false;
  return value.contains('responder') ||
      value.contains('enviar') ||
      value.contains('entregar');
}

/// Best-effort extraction of a row command. A parse hiccup only costs the
/// affordance, never the row itself.
JsfForm? _formFromLink(Document doc, Element? link, Uri origin) {
  final onclick = link?.attributes['onclick'];
  if (onclick == null) return null;
  try {
    return parseCommandLink(doc, onclick, origin);
  } on ClassicFormatException {
    return null;
  }
}

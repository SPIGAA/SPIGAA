/// Parses the course section "Tarefas" listing — **view-only** (plan M6:
/// the app never delivers anything; buttons drive status, forms are
/// recorded for reads only).
///
/// Evidence: sigaa-api's `getHomeworks()` (`sigaa-course-student.ts:815-905`)
/// — `.listing` tables where each task occupies **two rows**: the date row
/// (title `td[1]`, date cell `td[2]` with two dates, graded flag `td[3]`,
/// send button `td[5]`, view button `td[6]`) and the description row after
/// it. Group tasks live in a table whose `legend` says "Tarefas Em Grupo".
///
/// [now] decides the clock-dependent fields (`status`, `isPastDeadline`).
/// Buttons — not dates — are the ground truth for delivery state, so the
/// chips don't drift with the real clock in widget tests.
library;

import 'package:html/dom.dart';

import 'package:spigaa/core/models/classic.dart';
import 'package:spigaa/data/classic/classic_errors.dart';
import 'package:spigaa/data/classic/html_text.dart';
import 'package:spigaa/data/classic/jsf.dart';
import 'package:spigaa/data/classic/brazilian_date.dart';

List<Task> parseTasks(Document doc, Uri origin, {DateTime? now}) {
  final referenceTime = now ?? DateTime.now();
  final tasks = <Task>[];

  for (final table in doc.querySelectorAll('.listing')) {
    final isGroupTask = _isGroupTask(table);
    final rows = table.querySelectorAll('tr[class]');
    // Rows come in pairs (date, description) — a trailing odd row and any
    // malformed pair are skipped instead of failing the whole box.
    for (var i = 0; i + 1 < rows.length; i += 2) {
      final cells = rows[i].querySelectorAll('td');
      if (cells.length < 5) continue;
      final title = cellText(cells[1]);
      if (title.isEmpty) continue;

      final dateText = cellText(cells[2]);
      final dates = parseBrazilianDates(dateText, max: 2);
      final gradeText = cellText(cells[3]);

      // The full layout has send at cell 5 and view at cell 6. Delivered
      // tasks may arrive without the empty send cell, so fall back to the
      // last command and classify it by its onclick text.
      final fifthAction = _linkAt(cells, 5);
      final Element? deliverLink;
      final Element? viewLink;
      if (cells.length >= 7) {
        deliverLink = fifthAction;
        viewLink = _linkAt(cells, 6);
      } else if (fifthAction != null && _isSendCommand(fifthAction)) {
        deliverLink = fifthAction;
        viewLink = null;
      } else {
        deliverLink = null;
        viewLink = fifthAction ?? _linkAt(cells, 4);
      }
      final submitted = viewLink != null;
      final canSubmit = deliverLink != null;
      final start = dates.isNotEmpty ? dates.first : null;
      final end = dates.length > 1 ? dates[1] : null;

      final descCells = rows[i + 1].querySelectorAll('td');
      final description = descCells.isEmpty ? '' : blockText(descCells.first);

      tasks.add(
        Task(
          title: title,
          description: description,
          dateText: dateText,
          start: start,
          end: end,
          // An empty cell is not a "Não" — conservative false until a real
          // capture shows the column's exact wording.
          hasGrade: gradeText.isNotEmpty && gradeText != 'Não',
          isGroupTask: isGroupTask,
          submitted: submitted,
          canSubmit: canSubmit,
          isPastDeadline:
              !submitted && end != null && !referenceTime.isBefore(end),
          status: _status(
            submitted: submitted,
            canSubmit: canSubmit,
            start: start,
            now: referenceTime,
          ),
          viewSubmissionForm: _formFromLink(doc, viewLink, origin),
          openSubmissionForm: _formFromLink(doc, deliverLink, origin),
        ),
      );
    }
  }
  return tasks;
}

/// Buttons first, dates second: `delivered` when the view button exists and
/// `pending` while the site still offers delivery (plan M6: buttons are
/// the ground truth); `scheduled` only when nothing is offered yet and the
/// opening date is still ahead, `unavailable` otherwise.
TaskStatus _status({
  required bool submitted,
  required bool canSubmit,
  required DateTime? start,
  required DateTime now,
}) {
  if (submitted) return TaskStatus.delivered;
  if (canSubmit) return TaskStatus.pending;
  final isFuture = start != null && now.isBefore(start);
  return isFuture ? TaskStatus.scheduled : TaskStatus.unavailable;
}

/// The table sits inside the fieldset whose legend names the group kind.
bool _isGroupTask(Element table) {
  final parent = table.parent;
  if (parent == null) return false;
  return parent.children.any(
    (c) => c.localName == 'legend' && cellText(c).contains('Tarefas Em Grupo'),
  );
}

Element? _linkAt(List<Element> cells, int index) =>
    cells.length > index ? cells[index].querySelector('a[onclick]') : null;

/// A command that sends work, as opposed to a read-only view link.
bool _isSendCommand(Element link) {
  final value = '${link.attributes['onclick'] ?? ''} ${cellText(link)}'
      .toLowerCase();
  final id = link.attributes['id']?.toLowerCase() ?? '';
  if (id.contains('enviar') || id.contains('entregar')) return true;
  if (id.contains('visualizar') || id.contains('submissao')) return false;
  return value.contains('entregar') ||
      value.contains('enviar') ||
      value.contains('responder');
}

/// Best-effort extraction of a row command. A parse hiccup only costs the
/// affordance, never the row.
JsfForm? _formFromLink(Document doc, Element? link, Uri origin) {
  final onclick = link?.attributes['onclick'];
  if (onclick == null) return null;
  try {
    return parseCommandLink(doc, onclick, origin);
  } on ClassicFormatException {
    return null;
  }
}

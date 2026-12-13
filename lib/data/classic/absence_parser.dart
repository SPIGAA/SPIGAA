/// Parses the SIGAA course "Frequência" page.
///
/// The page uses a `.listing` table with date/absence rows and a
/// `.botoes-show` summary containing total and maximum allowed absences.
library;

import 'package:html/dom.dart';

import '../../core/models/classic.dart';
import 'brazilian_date.dart';
import 'classic_errors.dart';
import 'html_text.dart';

AbsenceList parseAbsences(Document doc) {
  final table = doc.querySelector('.listing');
  if (table == null) {
    // `.listing` is the attendance scaffold. Without it an empty result is not
    // authoritative, so keep the previous cache and count it as incomplete.
    throw const ClassicIncompleteException(
      'attendance page has no absence list',
    );
  }

  final summary = cellText(doc.querySelector('.botoes-show'));
  final totalAbsences = _summaryCount(
    summary,
    RegExp(r'Total\s+de\s+Faltas\s*:?\s*(\d+)', caseSensitive: false),
  );
  final maxAbsences = _summaryCount(
    summary,
    RegExp(
      r'Máximo\s+de\s+Faltas\s+Permitido\s*:?\s*(\d+)',
      caseSensitive: false,
    ),
  );
  if (totalAbsences == null || maxAbsences == null) {
    throw const ClassicFormatException('attendance totals were not found');
  }

  final absences = <AbsenceDay>[];
  for (final row in table.querySelectorAll('tr[class]')) {
    final cells = row.querySelectorAll('td');
    if (cells.length < 2) continue;

    final dateText = cellText(cells[0]);
    final absenceText = cellText(cells[1]);
    if (absenceText.isEmpty || absenceText.toLowerCase() == 'não informada') {
      continue;
    }

    final count = absenceText.toLowerCase() == 'presente'
        ? 0
        : int.tryParse(RegExp(r'\d+').firstMatch(absenceText)?.group(0) ?? '');
    if (count == null) {
      throw ClassicFormatException('unrecognized absence count: $absenceText');
    }

    absences.add(
      AbsenceDay(
        dateText: dateText,
        date: parseBrazilianDate(dateText),
        numOfAbsences: count,
      ),
    );
  }

  return AbsenceList(
    list: absences,
    totalAbsences: totalAbsences,
    maxAbsences: maxAbsences,
  );
}

int? _summaryCount(String summary, RegExp expression) {
  final match = expression.firstMatch(summary);
  return match == null ? null : int.tryParse(match.group(1)!);
}

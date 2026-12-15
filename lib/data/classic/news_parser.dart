/// Parses the class "Notícias" submenu: its row list (`.listing`) and each
/// detail page opened by a JSF command button.
///
/// Evidence: `sigaa-api`'s `getNews` (`sigaa-course-student.ts:564-593`) —
/// title in the first cell, open-button in the third — and `getFullNews`
/// (`sigaa-news-student.ts:85-113`) — `ul.form` with the date in the second
/// span and the content in the `div`.
library;

import 'package:html/dom.dart';

import 'package:spigaa/core/models/classic.dart';
import 'package:spigaa/data/classic/classic_errors.dart';
import 'package:spigaa/data/classic/html_text.dart';
import 'package:spigaa/data/classic/jsf.dart';
import 'package:spigaa/data/classic/brazilian_date.dart';

/// News rows with the form needed to open each detail.
List<CourseNews> parseCourseNews(Document doc, Uri origin) {
  final items = <CourseNews>[];
  var index = 0;
  for (final row in doc.querySelectorAll('.listing tr')) {
    final cells = row.querySelectorAll('td');
    if (cells.length < 2) continue;
    final title = cellText(cells[0]);
    if (title.isEmpty) continue;

    String? dateText;
    if (cells.length > 2) {
      final candidate = cellText(cells[1]);
      if (parseBrazilianDate(candidate) != null) dateText = candidate;
    }

    final buttonCell = cells.length > 2 ? cells[2] : cells.last;
    final onclick =
        buttonCell.querySelector('[onclick]')?.attributes['onclick'] ??
        row.querySelector('[onclick]')?.attributes['onclick'];
    if (onclick == null) continue; // no opener → nothing to show

    final openForm = parseCommandLink(doc, onclick, origin);
    final id = openForm.fields['id'] ?? 'noticia-${index + 1}';
    items.add(
      CourseNews(id: id, title: title, dateText: dateText, openForm: openForm),
    );
    index++;
  }
  return items;
}

/// Detail page: date (second span) + content (`div`).
CourseNewsDetail parseCourseNewsDetail(Document doc) {
  final ul = doc.querySelector('ul.form');
  if (ul == null) {
    throw const ClassicFormatException('news detail has no ul.form');
  }
  String? dateText;
  DateTime? date;
  final spans = ul.querySelectorAll('span');
  if (spans.length > 1) {
    dateText = cellText(spans[1]);
    date = parseBrazilianDate(dateText);
  }
  var content = blockText(ul.querySelector('div'));
  if (content.isEmpty) content = blockText(ul);
  if (content.isEmpty) {
    throw const ClassicFormatException('news detail has no content');
  }
  return CourseNewsDetail(content: content, date: date, dateText: dateText);
}

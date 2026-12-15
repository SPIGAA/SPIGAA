/// Parses the student portal (`/sigaa/portais/student/student.jsf`):
/// the enrolled-classes table, the embedded news boxes and the "Minhas
/// activities" evaluation dates.
///
/// Evidence: `sigaa_classic/experiments/portal_replay.html` (real capture).
library;

import 'package:html/dom.dart';

import 'package:spigaa/core/models/classic.dart';
import 'package:spigaa/data/classic/classic_errors.dart';
import 'package:spigaa/data/classic/html_text.dart';
import 'package:spigaa/data/classic/jsf.dart';
import 'package:spigaa/data/classic/brazilian_date.dart';

/// Enrolled classes from the "Componente Curricular" table: each row carries
/// a `form_acessarTurmaVirtual` form with the `courseSectionId` hidden input, the
/// class name as the anchor text, and `td.info` cells for Local/Horário.
List<CourseSection> parseCourseSections(Document doc) {
  final courseSections = <CourseSection>[];
  final seen = <String>{};
  for (final form in doc.querySelectorAll('form')) {
    final id = form.querySelector('input[name="idTurma"]')?.attributes['value'];
    if (id == null || id.isEmpty || seen.contains(id)) continue;
    final anchor = form.querySelector('a[onclick]') ?? form.querySelector('a');
    final name = cellText(anchor);
    if (name.isEmpty) continue;
    final row = ancestorTag(form, 'tr');
    final infos = row?.querySelectorAll('td.info') ?? const <Element>[];
    seen.add(id);
    courseSections.add(
      CourseSection(
        courseSectionId: id,
        name: name,
        location: infos.isEmpty ? null : _cell(infos, 0),
        scheduleText: infos.length > 1 ? _cell(infos, 1) : null,
      ),
    );
  }
  return courseSections;
}

/// Student academic indices and curricular progress from the portal's
/// "Índices Acadêmicos" and "Integralizações" sections.
AcademicSummary parseAcademicSummary(Document doc, Uri origin) {
  const knownIndices = {'MC', 'IRA', 'IECH', 'IEPL', 'IEA', 'CAA'};
  final indices = <AcademicIndex>[];

  for (final acronym in doc.querySelectorAll('acronym[title]')) {
    final row = ancestorTag(acronym, 'tr');
    if (row == null) continue;
    final acronymText = cellText(acronym).replaceAll(':', '').trim();
    if (!knownIndices.contains(acronymText)) continue;

    final cells = row.children
        .where((element) => element.localName == 'td')
        .toList(growable: false);
    final acronymCell = ancestorTag(acronym, 'td');
    if (acronymCell == null) continue;
    final cellIndex = cells.indexOf(acronymCell);
    if (cellIndex < 0 || cellIndex + 1 >= cells.length) continue;
    final value = cellText(cells[cellIndex + 1]);
    if (value.isEmpty) continue;

    indices.add(
      AcademicIndex(
        acronym: acronymText,
        title: acronym.attributes['title'] ?? acronymText,
        value: value,
      ),
    );
  }

  String? pendingRequiredHours;
  String? pendingElectiveHours;
  String? totalCurriculumHours;
  double? percentComplete;
  String? percentText;

  for (final row in doc.querySelectorAll('tr')) {
    final rowText = cellText(row);
    final percentMatch = RegExp(
      r'(\d+(?:[.,]\d+)?)\s*%\s*Integralizado',
      caseSensitive: false,
    ).firstMatch(rowText);
    if (percentMatch != null) {
      percentText = rowText;
      percentComplete = double.tryParse(
        percentMatch.group(1)!.replaceAll(',', '.'),
      );
    }

    final cells = row.children
        .where((element) => element.localName == 'td')
        .toList(growable: false);
    if (cells.length < 2) continue;
    final label = cellText(cells.first)
        .replaceAll(':', '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim()
        .toLowerCase();
    final value = cellText(cells[1]);
    switch (label) {
      case 'ch. obrigatória pendente':
        pendingRequiredHours = value;
      case 'ch. optativa pendente':
        pendingElectiveHours = value;
      case 'ch. total currículo':
        totalCurriculumHours = value;
    }
  }

  JsfForm? detailForm;
  for (final link in doc.querySelectorAll('a[onclick]')) {
    if (cellText(link).toLowerCase() != 'detalhar') continue;
    final form = ancestorTag(link, 'form');
    final onclick = link.attributes['onclick'];
    if (form == null || onclick == null) continue;
    detailForm = jsfFormFromElement(form, onclick, origin);
    break;
  }

  final integralization =
      pendingRequiredHours != null ||
          pendingElectiveHours != null ||
          totalCurriculumHours != null ||
          percentComplete != null
      ? CourseIntegralization(
          pendingRequiredHours: pendingRequiredHours,
          pendingElectiveHours: pendingElectiveHours,
          totalCurriculumHours: totalCurriculumHours,
          percentComplete: percentComplete,
          percentText: percentText,
        )
      : null;

  if (indices.isEmpty && integralization == null) {
    throw const ClassicFormatException(
      'academic summary was not found on the portal',
    );
  }
  return AcademicSummary(
    indices: indices,
    integralization: integralization,
    indicesDetailForm: detailForm,
  );
}

/// The command-link form that opens class [courseSectionId]'s page from the portal.
JsfForm parseCourseSectionOpenForm(
  Document doc,
  String courseSectionId,
  Uri origin,
) {
  for (final form in doc.querySelectorAll('form')) {
    final id = form.querySelector('input[name="idTurma"]')?.attributes['value'];
    if (id != courseSectionId) continue;
    final onclick = form.querySelector('a[onclick]')?.attributes['onclick'];
    if (onclick == null) continue;
    // Element, not id lookup: every row repeats the same form id.
    return jsfFormFromElement(form, onclick, origin);
  }
  throw ClassicFormatException(
    'course section $courseSectionId is not on the portal',
  );
}

/// News items from the portal's JS arrays:
/// `fcontent[N]="<p class=\"newsItem destaque\">…"` (institutional) and
/// `fcontentCur[N]=…` (coordination box).
List<PortalNews> parsePortalNews(String rawHtml) {
  final re = RegExp(
    r'(fcontent(?:Cur)?)\[\d+\]="((?:[^"\\]|\\.)*)"',
    dotAll: true,
  );
  final items = <PortalNews>[];
  final seenIds = <String>{};
  for (final m in re.allMatches(rawHtml)) {
    final escaped = m.group(2)!;
    final html = escaped.replaceAll(r'\"', '"').replaceAll(r'\\', '\\');
    final fragment = parseFragment(html);

    final titleAnchor =
        fragment.querySelector('p.noticia a') ??
        fragment.querySelector('.destaque a') ??
        fragment.querySelector('a');
    final title = cellText(titleAnchor);
    if (title.isEmpty) continue;

    var id = titleAnchor?.attributes['id'] ?? '';
    if (id.startsWith('noticia_')) id = id.substring('noticia_'.length);
    if (id.isEmpty || seenIds.contains(id)) {
      id =
          '${m.group(1) == 'fcontentCur' ? 'c' : 'p'}'
          '${items.length}';
    }
    seenIds.add(id);

    final descP =
        fragment.querySelector('p.descricao') ??
        fragment.querySelector('.descricao');
    final description = blockText(descP);

    Uri? link;
    for (final a in descP?.querySelectorAll('a') ?? const <Element>[]) {
      final href = a.attributes['href'] ?? '';
      if (href.startsWith('http')) {
        link = Uri.tryParse(href);
        break;
      }
    }

    items.add(
      PortalNews(
        id: id,
        title: title,
        description: description,
        link: link,
        coordination: m.group(1) == 'fcontentCur',
      ),
    );
  }
  return items;
}

/// Full story behind a portal-news preview. SIGAA's news panel opens
/// `/sigaa/portais/docente/viewNoticia.jsf?id=<id>&ajaxRequest=true`; the
/// response's `div.noticia` repeats the heading, carries the whole body and
/// ends with a `p.data` registration line.
PortalNewsDetail parsePortalNewsDetail(Document doc) {
  final box = doc.querySelector('div.noticia');
  if (box == null) {
    throw const ClassicFormatException('news detail has no div.noticia');
  }

  final dateCell = box.querySelector('p.data');
  final dateText = dateCell == null ? null : cellText(dateCell);
  final date = dateText == null ? null : parseBrazilianDate(dateText);

  final anchors = box.querySelectorAll('a[href]');
  Uri? link;
  // Prefer the "Saiba mais" target over links quoted inside the story.
  for (final anchor in anchors) {
    if (!RegExp(
      r'saiba mais|clique',
      caseSensitive: false,
    ).hasMatch(cellText(anchor))) {
      continue;
    }
    final candidate = Uri.tryParse(anchor.attributes['href'] ?? '');
    if (candidate != null && candidate.hasScheme) {
      link = candidate;
      break;
    }
  }
  link ??= anchors
      .map((a) => Uri.tryParse(a.attributes['href'] ?? ''))
      .firstWhere((uri) => uri != null && uri.hasScheme, orElse: () => null);

  dateCell?.remove();
  for (final heading in box.querySelectorAll('h1')) {
    heading.remove();
  }
  final content = blockText(box);
  if (content.isEmpty) {
    throw const ClassicFormatException('news detail has no content');
  }
  return PortalNewsDetail(
    content: content,
    dateText: dateText,
    date: date,
    link: link,
  );
}

String? _cell(List<Element> cells, int index) {
  if (index >= cells.length) return null;
  final text = cellText(cells[index]);
  return text.isEmpty ? null : text;
}

/// "Minhas activities" rows from the portal's `#assessment-portal` table
/// (mirrors sigaa-api's `getActivities`, `sigaa-student-bond.ts:219`): the
/// date cell, an optional `check.png`, and the `<small>` block holding the
/// course plus "Tipo: Título". SIGAA writes an `Avaliação` title right after
/// the `Tipo:` label, but puts a `Tarefa`/`Questionário` title (normally an
/// `<a>`) on the following source line — so everything after the course line
/// is joined before splitting type from title.
///
/// [now] decides the done rule for rows without a check mark. A cell with
/// a time means exactly that instant; a date-only cell (SIGAA's usual
/// shape) stays pending until its day is over — sigaa-api's `date < now`
/// would grey a day-dated exam out from midnight of the exam day itself.
/// Rows that don't match the expected shape are skipped instead of failing
/// the whole box (sigaa-api throws; one odd row shouldn't cost the student
/// the rest of the list).
List<Activity> parseActivities(Document doc, {DateTime? now}) {
  final table = doc.querySelector('#avaliacao-portal > table');
  if (table == null) return const [];

  final referenceTime = now ?? DateTime.now();
  final activities = <Activity>[];
  for (final row in table.querySelectorAll('tbody tr')) {
    final cells = row.querySelectorAll('td');
    if (cells.length < 3) continue;

    final dateText = cellText(cells[1]);
    final date = parseBrazilianDate(dateText);
    final check =
        cells[0]
            .querySelector('img')
            ?.attributes['src']
            ?.contains('check.png') ==
        true;
    final completed =
        check || (date != null && !referenceTime.isBefore(_deadlineEnd(date)));

    final rows = blockText(cells[2].querySelector('small')).split('\n');
    if (rows.length < 2) continue;
    // rows[0] is the course; the rest is "Tipo: Título", whether the title
    // shares the label's line (Avaliações) or follows it (Tarefas/Questionários).
    final description = rows.skip(1).join(' ').trim();
    final separatorIndex = description.indexOf(':');
    final type = separatorIndex < 0
        ? ''
        : description.substring(0, separatorIndex).trim();
    final title = separatorIndex < 0
        ? description
        : description.substring(separatorIndex + 1).trim();

    activities.add(
      Activity(
        courseName: rows[0],
        type: type,
        title: title,
        dateText: dateText,
        date: date,
        completed: completed,
      ),
    );
  }
  return activities;
}

/// When a deadline cell counts as passed: the instant itself when it
/// carries a time, the end of its day when it only says the date.
DateTime _deadlineEnd(DateTime date) => (date.hour == 0 && date.minute == 0)
    ? DateTime(date.year, date.month, date.day).add(const Duration(days: 1))
    : date;

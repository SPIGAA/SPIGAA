/// Parses the class "Principal" tab: the lesson list (`.topico-aula`).
///
/// Evidence: `sigaa-api`'s `getLessonPageType`/`getLessons`
/// (`sigaa-course-student.ts:409-470`) and `sigaa-lesson-parser.ts` — each
/// topic has `.title` ("Title (dd/MM - dd/MM)") and `.conteudotopico`
/// (body + attachment rows). The paged view only exists to cross-check ids;
/// for display the list view (or whatever is rendered) is enough, so v1
/// toggles to the list view when the page comes up paginated.
library;

import 'package:html/dom.dart';

import 'package:spigaa/core/models/classic.dart';
import 'package:spigaa/data/classic/classic_errors.dart';
import 'package:spigaa/data/classic/html_text.dart';
import 'package:spigaa/data/classic/jsf.dart';
import 'package:spigaa/data/classic/brazilian_date.dart';

/// Icons whose row opens an internal SIGAA page (never a file): tasks,
/// quizzes, surveys, forums, and web content (source portal taxonomy).
const List<String> _paginaIcons = [
  'tarefa.png',
  'questionario.png',
  'pesquisa.png',
  'forumava.png',
  'conteudo.png',
];

/// Turns an attachment `href`/`src` into an absolute http(s) URL, dropping
/// placeholders (`#`, `javascript:`, empty).
Uri? resolveAttachmentLink(String? raw, Uri origin) {
  if (raw == null) return null;
  final value = raw.trim();
  if (value.isEmpty || value == '#') return null;
  if (value.startsWith('javascript:')) return null;
  return origin.resolve(value);
}

/// 'list' (all lessons), 'paged' (one page at a time) or 'unknown',
/// following sigaa-api's toggle-presence heuristic.
String lessonViewType(Document doc) {
  final emLista = doc.querySelector(
    '[id="formAcoesTurma:visualizarAulasEmLista"]',
  );
  final paginadas = doc.querySelector(
    '[id="formAcoesTurma:visualizarPaginadas"]',
  );
  if (emLista == null && paginadas != null) return 'list';
  if (emLista != null && paginadas == null) return 'paged';
  return 'unknown';
}

/// Form that switches a paginated Principal page to the full list view
/// (null when the toggle isn't there — parse whatever is rendered).
JsfForm? lessonListToggle(Document doc, Uri origin) {
  final onclick = doc
      .querySelector('[id="formAcoesTurma:linkExibirEmLista"]')
      ?.attributes['onclick'];
  if (onclick == null) return null;
  return parseCommandLink(doc, onclick, origin);
}

/// Lessons from a Principal page, in document order.
///
/// [origin] resolves attachment hrefs and JSF command links.
List<LessonPlanEntry> parseLessons(Document doc, Uri origin) {
  final lessons = <LessonPlanEntry>[];
  for (final el in doc.querySelectorAll('#conteudo .topico-aula')) {
    final rawTitle = cellText(el.querySelector('.titulo'));
    var title = rawTitle;
    String? dateText;
    DateTime? start;
    DateTime? end;

    final open = rawTitle.lastIndexOf('(');
    final close = rawTitle.lastIndexOf(')');
    if (open >= 0 && close > open) {
      final candidate = rawTitle.substring(open + 1, close).trim();
      final dates = parseBrazilianDates(candidate);
      if (dates.isNotEmpty) {
        dateText = candidate;
        start = dates.first;
        end = dates.length > 1 ? dates[1] : dates.first;
        title = rawTitle.substring(0, open).trim();
      }
    }

    final conteudoEl = el.querySelector('.conteudotopico');

    final attachments = <Attachment>[];
    for (final item
        in conteudoEl?.querySelectorAll('div.item') ?? const <Element>[]) {
      // Items WITH an icon are attachments (files/tasks/videos…); items
      // without one are plain text that belongs to the body (sigaa-api's
      // TextAttachment).
      final img = item.querySelector('img');
      if (img == null) continue;
      final anchor = item.querySelector('span > a') ?? item.querySelector('a');
      final name = cellText(anchor);
      if (name.isEmpty) continue;

      final src = img.attributes['src'] ?? '';
      final href =
          resolveAttachmentLink(anchor?.attributes['href'], origin) ??
          resolveAttachmentLink(
            item.querySelector('iframe')?.attributes['src'],
            origin,
          );

      if (src.contains('video.png') || src.contains('site_add.png')) {
        attachments.add(Attachment(name: name, link: href));
      } else if (_paginaIcons.any(src.contains)) {
        // Tasks, quizzes, surveys, forums, and content open internal
        // SIGAA pages we don't render — name only.
        attachments.add(Attachment(name: name));
      } else {
        // A file: its jsfcljs command streams the bytes when replayed.
        // A malformed onclick falls back to name-only instead of killing
        // the whole tab (SIGAA renders several click-handler shapes).
        JsfForm? command;
        final onclick = anchor?.attributes['onclick'];
        if (onclick != null) {
          try {
            command = parseCommandLink(doc, onclick, origin);
          } on ClassicFormatException {
            command = null;
          }
        }
        attachments.add(
          Attachment(
            name: name,
            command: command,
            link: command == null ? href : null,
          ),
        );
      }
    }

    final content = blockText(
      conteudoEl,
      skip: (e) => e.classes.contains('item') && e.querySelector('img') != null,
    );

    if (title.isEmpty && content.isEmpty && attachments.isEmpty) continue;
    lessons.add(
      LessonPlanEntry(
        title: title,
        content: content,
        dateText: dateText,
        start: start,
        end: end,
        attachments: attachments,
      ),
    );
  }
  return lessons;
}

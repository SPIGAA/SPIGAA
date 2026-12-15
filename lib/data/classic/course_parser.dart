/// Parses a class (courseSection) page: validation marker and the side menu that
/// drives the class tabs.
///
/// Evidence: `sigaa-api`'s `verifyIfCoursePageIsValid` + `getCourseSubMenu`
/// (`sigaa-course-student.ts:333-407`) — the menu entries are
/// `div.itemMenu` blocks whose parent carries the jsfcljs onclick.
library;

import 'package:html/dom.dart';

import 'package:spigaa/core/models/classic.dart';
import 'package:spigaa/data/classic/classic_errors.dart';
import 'package:spigaa/data/classic/html_text.dart';
import 'package:spigaa/data/classic/jsf.dart';

/// The `#linkCodigoTurma` marker every class page carries (SIGAA's own
/// guard against showing another class's page), or null when absent.
String? courseCodeLine(Document doc) {
  final text = cellText(doc.querySelector('[id="linkCodigoTurma"]'));
  return text.isEmpty ? null : text;
}

/// The side-menu command link for [label] — exactly one of the pt-BR
/// exact labels rendered by the source portal ("Principal", "Participantes", "Notícias", …).
JsfForm parseSubmenu(Document doc, String label, Uri origin) {
  for (final item in doc.querySelectorAll('.itemMenu')) {
    if (cellText(item) != label) continue;
    final onclick =
        item.parent?.attributes['onclick'] ??
        item.attributes['onclick'] ??
        item.querySelector('a[onclick]')?.attributes['onclick'];
    if (onclick == null) {
      throw ClassicFormatException('submenu "$label" has no onclick handler');
    }
    return parseCommandLink(doc, onclick, origin);
  }
  throw ClassicSubmenuAbsentException('submenu "$label" was not found');
}

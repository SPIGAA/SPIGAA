/// Parses the class "Participantes" tab.
///
/// Evidence: `sigaa-api`'s `getMembers` (`sigaa-course-student.ts:914-1081`):
/// paired `fieldset` labels ("Professores"/"Alunos") and
/// `table.participants` tables; teachers are one row each, students are one
/// `td[valign]` column each (with photos in parallel `td[width="47"]`
/// cells). The app keeps names, roles, photos, and teacher qualifications;
/// emails, usernames, and enrollment numbers remain on the source site.
library;

import 'package:html/dom.dart';

import 'package:spigaa/core/models/classic.dart';
import 'package:spigaa/data/classic/html_text.dart';

/// Parsed participants split by role; unknown fieldset groups are skipped
/// (tolerant — the page occasionally adds groups like "Monitores").
ParticipantsPage parseParticipants(Document doc, Uri origin) {
  final tables = doc.querySelectorAll('table.participantes');
  final fieldsets = doc.querySelectorAll('fieldset');
  final teachers = <Participant>[];
  final students = <Participant>[];

  for (var i = 0; i < tables.length; i++) {
    final label = i < fieldsets.length ? cellText(fieldsets[i]) : '';
    final isDocente = label.contains('Professor') || label.contains('Docente');
    final isStudent = label.contains('Aluno') || label.contains('Discent');
    if (isDocente) {
      _parseTeachers(tables[i], origin, teachers);
    } else if (isStudent) {
      _parseStudents(tables[i], origin, students);
    }
  }
  return ParticipantsPage(teachers: teachers, students: students);
}

void _parseTeachers(Element table, Uri origin, List<Participant> out) {
  for (final row in table.querySelectorAll('tr')) {
    final strong = row.querySelector('strong');
    final name = cellText(strong?.querySelector('a') ?? strong);
    if (name.isEmpty) continue;
    out.add(
      Participant(
        name: name,
        role: ParticipantRole.teacher,
        photo: _photoUri(row, origin),
        education: _labeled(row, 'Formação'),
      ),
    );
  }
}

void _parseStudents(Element table, Uri origin, List<Participant> out) {
  for (final row in table.querySelectorAll('tr')) {
    final infoCells = row.querySelectorAll('td[valign]');
    final photoCells = row.querySelectorAll('td[width="47"]');
    if (infoCells.isEmpty) continue;
    for (var c = 0; c < infoCells.length; c++) {
      final name = cellText(infoCells[c].querySelector('strong'));
      if (name.isEmpty) continue;
      out.add(
        Participant(
          name: name,
          role: ParticipantRole.student,
          photo: c < photoCells.length
              ? _photoUri(photoCells[c], origin)
              : null,
        ),
      );
    }
  }
}

/// Cookie-less `verFoto?fileId=…&key=…` URL, or null (missing photo or
/// the `no_picture.png` placeholder).
Uri? _photoUri(Element scope, Uri origin) {
  final src = scope.querySelector('img')?.attributes['src'];
  if (src == null || src.isEmpty || src.contains('no_picture')) return null;
  try {
    return origin.resolve(src);
  } on FormatException {
    return null;
  }
}

/// `Label: <em>value</em>` pairs inside a cell (extra teacher information).
String? _labeled(Element scope, String label) {
  final match = RegExp(
    '$label\\s*:\\s*<em>([^<]*)</em>',
    caseSensitive: false,
  ).firstMatch(scope.innerHtml);
  final value = match?.group(1)?.trim();
  return value == null || value.isEmpty ? null : value;
}

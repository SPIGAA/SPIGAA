// Conservative candidate-only association between REST grades and classic
// SIGAA sections. These tests must never be promoted into exact identity.

import 'package:flutter_test/flutter_test.dart';

import 'package:spigaa/core/models/grade_scrape_priority.dart';
import 'package:spigaa/core/models/rest_grades.dart';
import 'package:spigaa/domain/grade_provisional.dart';

Map<String, Object?> _json({
  required String description,
  Object? idMatriculaComponente = 501,
  String? explicitSectionId,
  Object? media = 8,
  int year = 2026,
  int term = 2,
  List<Map<String, Object?>> units = const [
    {'nota': 8, 'avaliacaoUnidades': <Map<String, Object?>>[]},
  ],
}) => {
  'idMatriculaComponente': idMatriculaComponente,
  'idTurma': ?explicitSectionId,
  'componenteDescricao': description,
  'media': media,
  'resultadoFinal': null,
  'ano': year,
  'periodo': term,
  'notasUnidade': units,
};

RestGradeRecord _record({
  required String description,
  Object? idMatriculaComponente = 501,
  String? explicitSectionId,
  Object? media = 8,
  int year = 2026,
  int term = 2,
  List<Map<String, Object?>> units = const [
    {'nota': 8, 'avaliacaoUnidades': <Map<String, Object?>>[]},
  ],
}) => RestGradeRecord.fromJson(
  _json(
    description: description,
    idMatriculaComponente: idMatriculaComponente,
    explicitSectionId: explicitSectionId,
    media: media,
    year: year,
    term: term,
    units: units,
  ),
);

GradeScrapeSection _section(
  String id,
  String description, {
  int? year = 2026,
  int? term = 2,
}) => GradeScrapeSection(
  courseSectionId: id,
  description: description,
  year: year,
  term: term,
);

void main() {
  test('matches one exact normalized subject name with explicit provenance', () {
    final record = _record(
      description: 'Synthetic Course',
      idMatriculaComponente: 9001,
    );
    final associations = matchRestGradesToProvisionalCandidates(
      records: [record],
      sections: [_section('classic-section', 'Synthetic Course')],
    );

    expect(associations, hasLength(1));
    final association = associations.single;
    expect(association.restRecordId, '9001');
    expect(association.candidateSectionId, 'classic-section');
    expect(association.restDescription, 'Synthetic Course');
    expect(association.candidateDescription, 'Synthetic Course');
    expect(association.year, 2026);
    expect(association.term, 2);
    expect(association.status, ProvisionalGradeStatus.apiUnverified);
    expect(association.record, same(record));
  });

  test('normalizes Unicode, case, accents, punctuation and whitespace', () {
    final records = [
      _record(description: '  FÍSICA  ', idMatriculaComponente: 1),
      _record(description: 'Programação-II', idMatriculaComponente: 2),
      _record(description: 'Fi\u0301sica', idMatriculaComponente: 3),
    ];
    final sections = [
      _section('section-a', 'Física I'),
      _section('section-b', 'Programacao II'),
    ];

    final associations = matchRestGradesToProvisionalCandidates(
      records: records,
      sections: sections,
    );

    // Two REST records normalize to the same name, so neither is unique.
    expect(associations, hasLength(1));
    expect(associations.single.candidateSectionId, 'section-b');
    expect(associations.single.restRecordId, '2');
  });

  test('normalizes compatibility forms and Unicode case pairs', () {
    final records = [
      _record(description: 'Straße', idMatriculaComponente: 1),
      _record(description: 'ΣΟΦΙΑ', idMatriculaComponente: 2),
      _record(description: 'ＦＵＬＬ　ＷＩＤＴＨ', idMatriculaComponente: 3),
    ];
    final sections = [
      _section('street', 'STRASSE'),
      _section('wisdom', 'σοφια'),
      _section('full', 'full width'),
    ];

    final associations = matchRestGradesToProvisionalCandidates(
      records: records,
      sections: sections,
    );

    expect(
      associations.map((association) => association.candidateSectionId),
      ['street', 'wisdom', 'full'],
    );
  });

  test('explicit section-id records never fall back to name candidates', () {
    final record = _record(
      description: 'Synthetic Course B',
      explicitSectionId: 'section-a',
      idMatriculaComponente: 1,
    );

    final associations = matchRestGradesToProvisionalCandidates(
      records: [record],
      sections: [
        _section('section-a', 'Synthetic Course A'),
        _section('section-b', 'Synthetic Course B'),
      ],
    );

    expect(associations, isEmpty);
  });

  test('a section claimed by explicit id rejects another record name candidate', () {
    final explicitEmpty = _record(
      description: 'Other Course',
      explicitSectionId: 'section-a',
      idMatriculaComponente: 1,
      media: null,
      units: const [
        {'nota': null, 'avaliacaoUnidades': <Map<String, Object?>>[]},
      ],
    );
    final nameOnly = _record(
      description: 'Synthetic Course A',
      idMatriculaComponente: 2,
    );

    final associations = matchRestGradesToProvisionalCandidates(
      records: [explicitEmpty, nameOnly],
      sections: [
        _section('section-a', 'Synthetic Course A'),
        _section('section-b', 'Synthetic Course B'),
      ],
    );

    expect(associations, isEmpty);
  });

  test('requires compatible academic year and period', () {
    final records = [
      _record(
        description: 'Same Period',
        idMatriculaComponente: 1,
        year: 2026,
        term: 2,
      ),
      _record(
        description: 'Other Year',
        idMatriculaComponente: 2,
        year: 2025,
        term: 2,
      ),
      _record(
        description: 'Other Term',
        idMatriculaComponente: 3,
        year: 2026,
        term: 1,
      ),
    ];
    final sections = [
      _section('same', 'Same Period', year: 2026, term: 2),
      _section('year', 'Other Year', year: 2026, term: 2),
      _section('term', 'Other Term', year: 2026, term: 2),
    ];

    final associations = matchRestGradesToProvisionalCandidates(
      records: records,
      sections: sections,
    );

    expect(associations.map((a) => a.candidateSectionId), ['same']);
  });

  test('missing period metadata does not exclude an otherwise unique match', () {
    final record = _record(
      description: 'Synthetic Course',
      idMatriculaComponente: 1,
      year: 0,
      term: 0,
    );
    final associations = matchRestGradesToProvisionalCandidates(
      records: [record],
      sections: [_section('section', 'Synthetic Course')],
    );

    expect(associations, hasLength(1));
  });

  test('duplicate REST descriptions remain unmatched', () {
    final records = [
      _record(description: 'Synthetic Course', idMatriculaComponente: 1),
      _record(description: 'synthetic course', idMatriculaComponente: 2),
    ];

    final associations = matchRestGradesToProvisionalCandidates(
      records: records,
      sections: [_section('section', 'Synthetic Course')],
    );

    expect(associations, isEmpty);
  });

  test('duplicate classic descriptions remain unmatched', () {
    final record = _record(description: 'Synthetic Course');

    final associations = matchRestGradesToProvisionalCandidates(
      records: [record],
      sections: [
        _section('section-a', 'Synthetic Course'),
        _section('section-b', 'Synthetic Course'),
      ],
    );

    expect(associations, isEmpty);
  });

  test('ambiguous and unmatched REST records remain unmatched', () {
    final ambiguous = _record(
      description: 'Ambiguous Course',
      idMatriculaComponente: 1,
    );
    final unmatched = _record(
      description: 'Unmatched Course',
      idMatriculaComponente: 2,
    );

    final associations = matchRestGradesToProvisionalCandidates(
      records: [ambiguous, unmatched],
      sections: [
        _section('section-a', 'Ambiguous Course'),
        _section('section-b', 'Ambiguous Course'),
        _section('other', 'Other Course'),
      ],
    );

    expect(associations, isEmpty);
  });

  test('enforces one-to-one matching across the complete lists', () {
    final first = _record(
      description: 'First Course',
      idMatriculaComponente: 1,
    );
    final second = _record(
      description: 'Second Course',
      idMatriculaComponente: 2,
    );

    final associations = matchRestGradesToProvisionalCandidates(
      records: [first, second],
      sections: [
        _section('first', 'First Course'),
        _section('second', 'Second Course'),
      ],
    );

    expect(associations, hasLength(2));
    expect(
      associations.map((a) => a.restRecordId).toSet(),
      {'1', '2'},
    );
    expect(
      associations.map((a) => a.candidateSectionId).toSet(),
      {'first', 'second'},
    );
    expect(
      associations.map((a) => a.candidateSectionId).toSet().length,
      associations.length,
    );
  });

  test('duplicate REST identifiers and duplicate classic ids remain unmatched', () {
    final duplicateRestId = [
      _record(
        description: 'First Course',
        idMatriculaComponente: 77,
      ),
      _record(
        description: 'Second Course',
        idMatriculaComponente: 77,
      ),
    ];
    final duplicateRestAssociations = matchRestGradesToProvisionalCandidates(
      records: duplicateRestId,
      sections: [
        _section('first', 'First Course'),
        _section('second', 'Second Course'),
      ],
    );
    expect(duplicateRestAssociations, isEmpty);

    final duplicateClassicId = matchRestGradesToProvisionalCandidates(
      records: [
        _record(description: 'First Course', idMatriculaComponente: 1),
      ],
      sections: [
        _section('same-id', 'First Course'),
        _section('same-id', 'Other Course'),
      ],
    );
    expect(duplicateClassicId, isEmpty);
  });

  test('grade values and record ordering never influence identity', () {
    final first = _record(
      description: 'First Course',
      idMatriculaComponente: 1,
      media: 3,
    );
    final second = _record(
      description: 'Second Course',
      idMatriculaComponente: 2,
      media: 9,
    );
    final sections = [
      _section('first', 'First Course'),
      _section('second', 'Second Course'),
    ];

    final forward = matchRestGradesToProvisionalCandidates(
      records: [first, second],
      sections: sections,
    );
    final reversed = matchRestGradesToProvisionalCandidates(
      records: [second, first],
      sections: sections,
    );

    expect(
      forward.map((a) => a.candidateSectionId),
      ['first', 'second'],
    );
    expect(
      reversed.map((a) => a.candidateSectionId),
      ['first', 'second'],
    );
    expect(
      forward.firstWhere((association) => association.candidateSectionId == 'first').restRecordId,
      '1',
    );
    expect(
      forward
          .firstWhere((association) => association.candidateSectionId == 'first')
          .record
          .component
          .officialAverage,
      3,
    );
  });

  test('identifier resemblance never resolves a mismatched name', () {
    final record = _record(
      description: 'Different Course',
      idMatriculaComponente: 9001,
    );

    final associations = matchRestGradesToProvisionalCandidates(
      records: [record],
      sections: [_section('9001', 'Synthetic Course')],
    );

    expect(associations, isEmpty);
  });

  test('empty REST records never become provisional associations', () {
    final record = _record(
      description: 'Synthetic Course',
      media: null,
      units: const [
        {'nota': null, 'avaliacaoUnidades': <Map<String, Object?>>[]},
      ],
    );

    final associations = matchRestGradesToProvisionalCandidates(
      records: [record],
      sections: [_section('section', 'Synthetic Course')],
    );

    expect(record.hasUsableGrades, isFalse);
    expect(associations, isEmpty);
  });
}

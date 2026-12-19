// Fail-closed exact REST->SIGAA section mapping and separate candidate-based
// scheduling hints for classic scraping.

import 'package:flutter_test/flutter_test.dart';

import 'package:spigaa/core/models/classic.dart';
import 'package:spigaa/core/models/grade_scrape_priority.dart';
import 'package:spigaa/core/models/rest_grades.dart';
import 'package:spigaa/domain/grade_identity.dart';
import 'package:spigaa/domain/grade_scrape_priority.dart';

Map<String, Object?> _json({
  String? idTurma,
  String? courseSectionId,
  Object? idMatriculaComponente,
  String description = 'Synthetic Course',
  Object? media,
  Object? finalResult,
  int? year = 2026,
  int? term = 2,
  List<Map<String, Object?>>? units,
}) => {
  'idMatriculaComponente': ?idMatriculaComponente,
  'idTurma': ?idTurma,
  'courseSectionId': ?courseSectionId,
  'componenteDescricao': description,
  'media': media,
  'resultadoFinal': finalResult,
  'ano': year,
  'periodo': term,
  'notasUnidade': units ?? const <Map<String, Object?>>[],
};

Map<String, Object?> _unit(Object? grade) => {
  'nota': grade,
  'avaliacaoUnidades': const <Map<String, Object?>>[],
};

Map<String, Object?> _assessmentUnit(Object? unitGrade, Object? assessment) =>
    {
      'nota': unitGrade,
      'avaliacaoUnidades': [
        {'nota': assessment},
      ],
    };

RestGradeRecord _record({
  String description = 'Synthetic Course',
  Object? media,
  Object? finalResult,
  int? year = 2026,
  int? term = 2,
  List<Map<String, Object?>> units = const [],
  String? idTurma,
  String? courseSectionId,
  Object? idMatriculaComponente,
}) => RestGradeRecord.fromJson(
  _json(
    description: description,
    media: media,
    finalResult: finalResult,
    year: year,
    term: term,
    units: units,
    idTurma: idTurma,
    courseSectionId: courseSectionId,
    idMatriculaComponente: idMatriculaComponente,
  ),
);

CourseSection _section(String id, {String name = 'Synthetic Course'}) =>
    CourseSection(courseSectionId: id, name: name);

GradeScrapeSection _scrapeSection(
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
  test('idMatriculaComponente is never treated as a section identity', () {
    // Even when the enrollment-component id happens to equal a section id, it
    // stays opaque and cannot authorize attaching the grade to that section.
    final record = _record(
      idMatriculaComponente: 'fixture-section-a',
      description: 'Synthetic Course',
      media: 9,
      units: [_unit(9)],
    );
    expect(record.enrollmentComponentId, 'fixture-section-a');
    expect(record.explicitSectionId, isNull);

    final mapped = mapRestGradesToSections(
      records: [record],
      sections: [_section('fixture-section-a')],
    );
    expect(mapped.bySectionId, isEmpty);
    expect(mapped.unmapped, [record]);
  });

  test('only explicit idTurma/courseSectionId maps to a known unique section', () {
    final byIdTurma = _record(idTurma: 's-a', media: 8);
    final byField = _record(courseSectionId: 's-b', media: 9);
    final mapped = mapRestGradesToSections(
      records: [byIdTurma, byField],
      sections: [_section('s-a'), _section('s-b')],
    );

    expect(mapped.bySectionId.keys, unorderedEquals(['s-a', 's-b']));
    expect(mapped.bySectionId['s-a'], same(byIdTurma));
    expect(mapped.bySectionId['s-b'], same(byField));
    expect(mapped.unmapped, isEmpty);
  });

  test('unknown section ids stay unmapped', () {
    final record = _record(idTurma: 'other', media: 8);
    final mapped = mapRestGradesToSections(
      records: [record],
      sections: [_section('s-a')],
    );
    expect(mapped.bySectionId, isEmpty);
    expect(mapped.unmapped, [record]);
  });

  test('ambiguous duplicate records or duplicate section ids stay unmapped', () {
    final first = _record(idTurma: 's-a', media: 8);
    final second = _record(idTurma: 's-a', media: 9);
    final mapped = mapRestGradesToSections(
      records: [first, second],
      sections: [_section('s-a')],
    );
    expect(mapped.bySectionId, isEmpty);
    expect(mapped.unmapped, [first, second]);

    final uniqueRecord = _record(idTurma: 's-a', media: 8);
    final duplicateSections = mapRestGradesToSections(
      records: [uniqueRecord],
      sections: [_section('s-a'), _section('s-a')],
    );
    expect(duplicateSections.bySectionId, isEmpty);
    expect(duplicateSections.unmapped, [uniqueRecord]);
  });

  test('classifies empty, partial, and apparently complete API grades', () {
    final empty = _record(media: null, units: [_unit(null)]);
    expect(empty.availability, RestGradeAvailability.none);
    expect(empty.hasUsableGrades, isFalse);
    expect(empty.needsClassicPriority, isTrue);

    final mediaOnly = _record(media: 8);
    expect(mediaOnly.availability, RestGradeAvailability.partial);
    expect(mediaOnly.hasUsableGrades, isTrue);
    expect(mediaOnly.needsClassicPriority, isTrue);

    // A null media with individual grade values is partial, not empty.
    final nullMediaWithUnitGrade = _record(media: null, units: [_unit(7)]);
    expect(nullMediaWithUnitGrade.availability, RestGradeAvailability.partial);
    expect(nullMediaWithUnitGrade.hasUsableGrades, isTrue);
    expect(nullMediaWithUnitGrade.needsClassicPriority, isTrue);

    final nullMediaWithAssessment = _record(
      media: null,
      units: [_assessmentUnit(null, 6)],
    );
    expect(nullMediaWithAssessment.availability, RestGradeAvailability.partial);
    expect(nullMediaWithAssessment.hasUsableGrades, isTrue);
    expect(nullMediaWithAssessment.needsClassicPriority, isTrue);

    final complete = _record(media: 8, units: [_unit(8)]);
    expect(complete.availability, RestGradeAvailability.apparentlyComplete);
    expect(complete.hasUsableGrades, isTrue);
    expect(complete.needsClassicPriority, isFalse);

    final completeByFinalResult = _record(
      media: null,
      finalResult: 9,
      units: [_unit(8)],
    );
    expect(
      completeByFinalResult.availability,
      RestGradeAvailability.apparentlyComplete,
    );
  });

  test(
    'exact-mapped incomplete records prioritize; no REST record is not missing',
    () {
      final complete = _record(
        idTurma: 'a',
        description: 'A',
        media: 8,
        units: [_unit(8)],
      );
      final nullMedia = _record(
        idTurma: 'c',
        description: 'C',
        media: null,
        units: [_unit(null)],
      );
      final empty = _record(
        idTurma: 'd',
        description: 'D',
        media: null,
      );
      final missingUnitGrade = _record(
        idTurma: 'e',
        description: 'E',
        media: 8,
        units: [_unit(null)],
      );
      final sections = [
        _scrapeSection('a', 'A'),
        _scrapeSection('b', 'B'), // no REST record at all
        _scrapeSection('c', 'C'),
        _scrapeSection('d', 'D'),
        _scrapeSection('e', 'E'),
      ];
      final records = [complete, nullMedia, empty, missingUnitGrade];
      final mapped = mapRestGradesToSections(
        records: records,
        sections: [
          for (final section in sections)
            _section(section.courseSectionId, name: section.description),
        ],
      );

      expect(complete.hasUsableGrades, isTrue);
      expect(complete.needsClassicPriority, isFalse);
      expect(nullMedia.needsClassicPriority, isTrue);
      expect(empty.needsClassicPriority, isTrue);
      expect(missingUnitGrade.needsClassicPriority, isTrue);

      expect(
        prioritizeClassicSections(
          sections: sections,
          mapped: mapped,
          hints: const [],
        ),
        ['c', 'd', 'e', 'a', 'b'],
      );
    },
  );

  test('candidate hints use normalized description and period, never identity', () {
    final records = [
      _record(description: '  synthetic   course B ', media: null),
      _record(description: 'Synthetic Course A', media: 8, units: [_unit(8)]),
      _record(description: 'Unmatched', media: null),
      _record(
        description: 'Synthetic Course C',
        year: 2024,
        term: 1,
        media: null,
      ),
    ];
    final sections = [
      _scrapeSection('a', 'Synthetic Course A'),
      _scrapeSection('b', 'Synthetic Course B'),
      _scrapeSection('c', 'Synthetic Course C'),
      _scrapeSection('d', 'Synthetic Course D'),
    ];

    final hints = matchRestGradesToScrapeCandidates(
      records: records,
      sections: sections,
    );
    expect(hints[0].candidateSectionIds, ['b']);
    expect(hints[0].needsPriority, isTrue);
    expect(hints[1].candidateSectionIds, ['a']);
    expect(hints[1].needsPriority, isFalse);
    expect(hints[2].candidateSectionIds, isEmpty);
    expect(hints[3].candidateSectionIds, isEmpty);

    // Production-shaped records have no explicit section id. Candidate hints
    // must never turn them into verified display mappings.
    final mapped = mapRestGradesToSections(
      records: records,
      sections: [
        for (final section in sections)
          _section(section.courseSectionId, name: section.description),
      ],
    );
    expect(mapped.bySectionId, isEmpty);
    expect(mapped.unmapped, hasLength(records.length));

    expect(
      prioritizeClassicSections(
        sections: sections,
        mapped: mapped,
        hints: hints,
      ),
      ['b', 'a', 'c', 'd'],
    );
  });

  test('ambiguous candidates prioritize every candidate without attaching data', () {
    final record = _record(description: 'Synthetic Course A', media: null);
    final sections = [
      _scrapeSection('other', 'Other Course'),
      _scrapeSection('a', 'Synthetic Course A'),
      _scrapeSection('b', 'Synthetic Course A'),
    ];

    final hints = matchRestGradesToScrapeCandidates(
      records: [record],
      sections: sections,
    );
    expect(hints.single.candidateSectionIds, unorderedEquals(['a', 'b']));

    final mapped = mapRestGradesToSections(
      records: [record],
      sections: [
        for (final section in sections)
          _section(section.courseSectionId, name: section.description),
      ],
    );
    expect(mapped.bySectionId, isEmpty);

    expect(
      prioritizeClassicSections(
        sections: sections,
        mapped: mapped,
        hints: hints,
      ),
      ['a', 'b', 'other'],
    );
  });

  test('period mismatch excludes a description candidate', () {
    final records = [
      _record(
        description: 'Synthetic Course A',
        year: 2024,
        term: 1,
        media: null,
      ),
    ];
    final sections = [_scrapeSection('a', 'Synthetic Course A')];
    final hints = matchRestGradesToScrapeCandidates(
      records: records,
      sections: sections,
    );
    expect(hints.single.candidateSectionIds, isEmpty);
    expect(hints.single.needsPriority, isTrue);
    expect(
      prioritizeClassicSections(
        sections: sections,
        mapped: mapRestGradesToSections(
          records: records,
          sections: [_section('a', name: 'Synthetic Course A')],
        ),
        hints: hints,
      ),
      ['a'],
    );
  });

  test('missing period metadata on either side does not hide a candidate', () {
    final records = [
      _record(
        description: 'Synthetic Course A',
        year: 0,
        term: 0,
        media: null,
      ),
    ];
    final sections = [_scrapeSection('a', 'Synthetic Course A')];

    final hints = matchRestGradesToScrapeCandidates(
      records: records,
      sections: sections,
    );
    expect(hints.single.candidateSectionIds, ['a']);
  });
}

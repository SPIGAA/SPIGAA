/// Parses the student's grades from a class's "Ver Notas" report.
///
/// The table groups evaluation columns by unit. Its hidden fields identify
/// each evaluation and whether a unit uses a weighted, arithmetic, or summed
/// calculation; the report's values remain authoritative when present.
///
/// Beyond units and the official average, a report can carry two columns that
/// are not units: "Resultado Final" (kept as [GradeComponent.finalResult] and
/// never listed) and "Recuperação" (listed but marked
/// [GradeUnit.isRecovery] so nothing counts it).
library;

import 'package:html/dom.dart';

import 'package:spigaa/core/models/grades.dart';
import 'package:spigaa/data/classic/classic_errors.dart';
import 'package:spigaa/data/classic/html_text.dart';

/// Builds the app's grade model from SIGAA's `table.tabelaRelatorio`.
GradeComponent parseCourseGrades(
  Document doc, {
  required String description,
  required String courseHeader,
  required String periodText,
}) {
  final fromListing = parsePeriodText(periodText);
  final fromCourseHeader = parsePeriodText(courseHeader);
  final year = fromListing.$1 == 0 ? fromCourseHeader.$1 : fromListing.$1;
  final term = fromListing.$2 == 0 ? fromCourseHeader.$2 : fromListing.$2;
  final table = doc.querySelector('table.tabelaRelatorio');
  if (table == null) {
    throw const ClassicFormatException('grade report has no grade table');
  }

  final headerRows = table.querySelectorAll('thead tr');
  final valueRow = table.querySelector('tbody tr');
  if (headerRows.isEmpty || valueRow == null) {
    throw const ClassicFormatException('grade report table is incomplete');
  }

  final groupHeaders = headerRows.first.querySelectorAll('th');
  final subHeaders = headerRows.length > 1
      ? headerRows[1].querySelectorAll('th')
      : const <Element>[];
  final valueCells = valueRow.children;
  if (groupHeaders.isEmpty || valueCells.isEmpty) {
    throw const ClassicFormatException('grade report has no grade values');
  }

  const ignoredHeaders = {'', 'matrícula', 'nome', 'sit.', 'faltas'};
  final units = <GradeUnit>[];
  num? officialAverage;
  num? finalResult;
  var column = 0;

  for (var headerIndex = 0; headerIndex < groupHeaders.length; headerIndex++) {
    final header = groupHeaders[headerIndex];
    final name = cellText(header);
    final span = _columnSpan(header);
    final start = column;
    column += span;

    if (ignoredHeaders.contains(name.toLowerCase())) continue;

    if (_isOfficialAverage(name)) {
      _requireScalarColumn(span);
      officialAverage = _numberAt(valueCells, start);
      continue;
    }
    if (_isFinalResult(name)) {
      _requireScalarColumn(span);
      finalResult = _numberAt(valueCells, start);
      continue;
    }

    if (span == 1) {
      _validateScalarSubHeader(subHeaders, start);
      final grade = _numberAt(valueCells, start);
      units.add(
        GradeUnit(
          grade: grade,
          assessments: const [],
          isRecovery: _isRecovery(name),
        ),
      );
      continue;
    }

    final type = _unitType(doc, headerIndex);
    final parsed = _parseGroupedUnit(
      doc,
      valueCells: valueCells,
      subHeaders: subHeaders,
      start: start,
      span: span,
      type: type,
    );
    units.add(
      GradeUnit(
        grade: parsed.grade,
        assessments: parsed.assessments,
        isRecovery: _isRecovery(name),
      ),
    );
  }

  return GradeComponent(
    description: description,
    officialAverage: officialAverage,
    finalResult: finalResult,
    year: year,
    term: term,
    units: units,
  );
}

enum _UnitType { unknown, weightedAverage, arithmeticAverage, sumOfGrades }

_UnitType _unitType(Document doc, int index) {
  final value = _fieldValue(doc, 'tipoUnid$index')?.trim();
  return switch (value) {
    'P' => _UnitType.weightedAverage,
    'A' => _UnitType.arithmeticAverage,
    'S' => _UnitType.sumOfGrades,
    _ => _UnitType.unknown,
  };
}

int _columnSpan(Element header) {
  final raw = header.attributes['colspan']?.trim();
  if (raw == null || raw.isEmpty) return 1;
  final span = int.tryParse(raw);
  if (span == null || span < 1) {
    throw const ClassicFormatException('grade report has an invalid column span');
  }
  return span;
}

void _requireScalarColumn(int span) {
  if (span != 1) {
    throw const ClassicFormatException(
      'grade report summary column spans multiple columns',
    );
  }
}

/// A single-column group is either a unit with no individual evaluations or
/// one of the report's scalar columns. It must not be an evaluation column,
/// because that would silently turn an evaluation into a unit grade.
void _validateScalarSubHeader(List<Element> subHeaders, int index) {
  if (index >= subHeaders.length) return;
  final id = subHeaders[index].attributes['id']?.trim() ?? '';
  if (id.startsWith('aval_') || id.startsWith('nota_')) {
    throw const ClassicFormatException(
      'grade report summary column is marked as an evaluation',
    );
  }
}

class _ParsedUnit {
  const _ParsedUnit({required this.grade, required this.assessments});

  final num? grade;
  final List<Assessment> assessments;
}

/// Reads a multi-column unit by the role of each subheader, independently of
/// whether SIGAA supplied a recognized `tipoUnid` value. The unit aggregate
/// column is kept separate from the evaluation columns so the first
/// evaluation's grade can never be mistaken for the unit grade.
_ParsedUnit _parseGroupedUnit(
  Document doc, {
  required List<Element> valueCells,
  required List<Element> subHeaders,
  required int start,
  required int span,
  required _UnitType type,
}) {
  if (subHeaders.length < start + span) {
    throw const ClassicFormatException(
      'grade report unit has no matching evaluation headers',
    );
  }

  final assessments = <Assessment>[];
  num? unitGrade;
  var unitGradeColumns = 0;

  for (var index = start; index < start + span; index++) {
    final subHeader = subHeaders[index];
    final id = subHeader.attributes['id']?.trim();
    if (id == null || id.isEmpty) {
      throw const ClassicFormatException(
        'grade report evaluation header has no grade id',
      );
    }

    final gradeId = _assessmentId(id);
    final grade = _numberAt(valueCells, index);
    if (gradeId == null) {
      unitGradeColumns++;
      if (unitGradeColumns > 1) {
        throw const ClassicFormatException(
          'grade report unit has more than one aggregate column',
        );
      }
      unitGrade = grade;
      continue;
    }

    final fallbackName = cellText(subHeader);
    final evaluationName = _fieldValue(doc, 'denAval_$gradeId');
    final abbreviation = _fieldValue(doc, 'abrevAval_$gradeId');
    final weight = switch (type) {
      _UnitType.weightedAverage || _UnitType.unknown => _fieldNumber(
        doc,
        'pesoAval_$gradeId',
      ),
      _UnitType.arithmeticAverage || _UnitType.sumOfGrades => null,
    };
    assessments.add(
      Assessment(
        abbreviation: abbreviation ?? '',
        name: (evaluationName == null || evaluationName.isEmpty) ? fallbackName : evaluationName,
        grade: grade,
        weight: weight,
      ),
    );
  }

  if (unitGradeColumns == 0) {
    throw const ClassicFormatException(
      'grade report unit has no aggregate column',
    );
  }
  if (assessments.isEmpty) {
    throw const ClassicFormatException(
      'grade report unit has no evaluation columns',
    );
  }

  return _ParsedUnit(grade: unitGrade, assessments: assessments);
}

/// Returns the evaluation id for `aval_<id>` / `nota_<id>` headers, or null
/// for the unit aggregate header (`unid`).
String? _assessmentId(String id) {
  if (id.startsWith('aval_') || id.startsWith('nota_')) {
    final gradeId = id.substring(5);
    if (gradeId.isEmpty) {
      throw const ClassicFormatException(
        'grade report evaluation header has an empty grade id',
      );
    }
    return gradeId;
  }
  // SIGAA's real grade report uses `unid` (four characters) for the unit
  // aggregate. Keep short aggregate ids accepted for other deployments.
  if (id.length <= 5) return null;
  throw const ClassicFormatException(
    'grade report evaluation header has an unknown id',
  );
}

String? _fieldValue(Document doc, String id) {
  final field = doc.querySelector('[id="$id"]');
  if (field == null) return null;
  if (field.localName == 'select') {
    return field.querySelector('option[selected]')?.attributes['value'] ??
        field.querySelector('option')?.attributes['value'] ??
        field.attributes['value'];
  }
  return field.attributes['value'] ?? cellText(field);
}

num? _fieldNumber(Document doc, String id) =>
    _parseNumber(_fieldValue(doc, id));

num? _numberAt(List<Element> cells, int index) {
  if (index < 0 || index >= cells.length) {
    throw const ClassicFormatException(
      'grade report row has fewer cells than headers',
    );
  }
  return _parseNumber(cellText(cells[index]));
}

num? _parseNumber(String? value) {
  final text = value?.trim() ?? '';
  if (text.isEmpty || text == '—' || text == '-') return null;
  return num.tryParse(text.replaceAll(',', '.'));
}

/// Lowercases a header and strips Portuguese accents so column names such as
/// "Média Final" and "Recuperação" compare without their diacritics.
String _normalize(String name) => name
    .toLowerCase()
    .replaceAll('á', 'a')
    .replaceAll('à', 'a')
    .replaceAll('â', 'a')
    .replaceAll('ã', 'a')
    .replaceAll('é', 'e')
    .replaceAll('ê', 'e')
    .replaceAll('í', 'i')
    .replaceAll('ó', 'o')
    .replaceAll('ô', 'o')
    .replaceAll('õ', 'o')
    .replaceAll('ú', 'u')
    .replaceAll('ç', 'c')
    .trim();

bool _isOfficialAverage(String name) {
  final normalized = _normalize(name);
  return normalized == 'media' || normalized.contains('media final');
}

/// The "Resultado Final" column: SIGAA's definitive final result, which
/// replaces the average the app would calculate and gets no unit of its own.
bool _isFinalResult(String name) =>
    _normalize(name).contains('resultado final');

/// The "Recuperação" column: listed for reference, but excluded from the unit
/// count and from every average.
bool _isRecovery(String name) => _normalize(name).contains('recuperacao');

/// Parses a SIGAA period label such as `2026.2` or `2026/2`.
/// Returns `(0, 0)` when no academic period is present.
(int, int) parsePeriodText(String header) {
  final match = RegExp(r'(\d{4})\s*[./]\s*(\d+)').firstMatch(header);
  if (match == null) return (0, 0);
  return (int.parse(match.group(1)!), int.parse(match.group(2)!));
}

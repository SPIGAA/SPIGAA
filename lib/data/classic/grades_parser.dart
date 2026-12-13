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

import '../../core/models/grades.dart';
import 'classic_errors.dart';
import 'html_text.dart';

/// Builds the app's grade model from SIGAA's `table.tabelaRelatorio`.
GradeComponent parseCourseGrades(
  Document doc, {
  required String description,
  required String courseHeader,
  required String periodText,
}) {
  final fromListing = _periodFrom(periodText);
  final fromCourseHeader = _periodFrom(courseHeader);
  final year = fromListing.$1 == 0 ? fromCourseHeader.$1 : fromListing.$1;
  final term = fromListing.$2 == 0 ? fromCourseHeader.$2 : fromListing.$2;
  final table = doc.querySelector('table.tabelaRelatorio');
  if (table == null) {
    // The report scaffold is the grade table itself. Without it an empty
    // result is not authoritative, so this is incomplete rather than a
    // generic format error.
    throw const ClassicIncompleteException('grade report has no grade table');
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
    final span = int.tryParse(header.attributes['colspan'] ?? '1') ?? 1;
    final start = column;
    column += span;

    if (ignoredHeaders.contains(name.toLowerCase())) continue;

    final type = _unitType(doc, headerIndex);
    if (type == _UnitType.onlyAverage || span == 1) {
      final grade = _numberAt(valueCells, start);
      if (_isOfficialAverage(name)) {
        officialAverage = grade;
      } else if (_isFinalResult(name)) {
        finalResult = grade;
      } else {
        units.add(
          GradeUnit(
            grade: grade,
            assessments: const [],
            isRecovery: _isRecovery(name),
          ),
        );
      }
      continue;
    }

    final assessments = <Assessment>[];
    num? unitGrade;
    for (var index = start; index < start + span; index++) {
      final subHeader = index < subHeaders.length ? subHeaders[index] : null;
      final id = subHeader?.attributes['id'];
      if (id == null) {
        throw const ClassicFormatException(
          'grade report evaluation header has no grade id',
        );
      }
      // SIGAA's real grade report uses `aval_<id>` for an evaluation and
      // `unid` (four characters) for the unit aggregate. Keep `nota_<id>` as
      // an accepted spelling for other SIGAA deployments.
      final gradeId = id.length <= 5
          ? ''
          : (id.startsWith('aval_') || id.startsWith('nota_'))
          ? id.substring(5)
          : throw const ClassicFormatException(
              'grade report evaluation header has an unknown id',
            );
      final grade = _numberAt(valueCells, index);
      if (gradeId.isEmpty) {
        unitGrade = grade;
        continue;
      }

      final fallbackName = cellText(subHeader);
      final evaluationName = _fieldValue(doc, 'denAval_$gradeId');
      final abbreviation = _fieldValue(doc, 'abrevAval_$gradeId');
      assessments.add(
        Assessment(
          abbreviation: abbreviation ?? '',
          name: (evaluationName == null || evaluationName.isEmpty)
              ? fallbackName
              : evaluationName,
          grade: grade,
          weight: type == _UnitType.weightedAverage
              ? _fieldNumber(doc, 'pesoAval_$gradeId')
              : null,
        ),
      );
    }

    if (_isOfficialAverage(name)) {
      officialAverage = unitGrade;
    } else if (_isFinalResult(name)) {
      finalResult = unitGrade;
    } else {
      units.add(
        GradeUnit(
          grade: unitGrade,
          assessments: assessments,
          isRecovery: _isRecovery(name),
        ),
      );
    }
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

enum _UnitType { onlyAverage, weightedAverage, arithmeticAverage, sumOfGrades }

_UnitType _unitType(Document doc, int index) {
  final value = _fieldValue(doc, 'tipoUnid$index');
  return switch (value) {
    'P' => _UnitType.weightedAverage,
    'A' => _UnitType.arithmeticAverage,
    'S' => _UnitType.sumOfGrades,
    _ => _UnitType.onlyAverage,
  };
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
  if (index < 0 || index >= cells.length) return null;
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

(int, int) _periodFrom(String header) {
  final match = RegExp(r'(\d{4})\s*[./]\s*(\d+)').firstMatch(header);
  if (match == null) return (0, 0);
  return (int.parse(match.group(1)!), int.parse(match.group(2)!));
}

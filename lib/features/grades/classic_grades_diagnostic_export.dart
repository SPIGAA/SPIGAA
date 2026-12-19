/// Temporary local-only export of classic SIGAA grades held in [AppState].
///
/// This exists only to compare the real classic scraper output with the REST
/// `/v1/notas` diagnostic. It must never include credentials, tokens, cookies,
/// session records, student identifiers, or raw HTML.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_saver/file_saver.dart';
import 'package:path_provider/path_provider.dart';

import 'package:spigaa/core/contracts/classic_exceptions.dart';
import 'package:spigaa/core/models/grade_subjects.dart';
import 'package:spigaa/core/models/grades.dart';
import 'package:spigaa/data/logging.dart';
import 'package:spigaa/state/app_state.dart';

class ClassicGradesDiagnosticExport {
  const ClassicGradesDiagnosticExport._();

  /// Test seam; production writes the file and returns its location.
  static Future<String> Function(String name, Uint8List bytes) save = _save;

  static Future<String> export(AppState state) async {
    final generatedAt = DateTime.now().toUtc();
    final payload = buildClassicGradesDiagnosticPayload(
      state,
      generatedAt: generatedAt,
    );
    final stamp = generatedAt
        .toIso8601String()
        .replaceAll(RegExp(r'[^0-9A-Za-z]+'), '-');
    final name = 'spigaa-classic-grades-diagnostic-$stamp.json';
    final bytes = Uint8List.fromList(
      utf8.encode(const JsonEncoder.withIndent('  ').convert(payload)),
    );
    final location = await save(name, bytes);
    appLog('diagnostic export: saved classic grade diagnostics');
    return location;
  }

  static Future<String> _save(String name, Uint8List bytes) async {
    if (Platform.isIOS) {
      final docs = await getApplicationDocumentsDirectory();
      final file = File('${docs.path}/$name');
      await file.writeAsBytes(bytes, flush: true);
      return file.path;
    }
    final extension = name.toLowerCase().endsWith('.json') ? 'json' : '';
    final base = extension.isEmpty
        ? name
        : name.substring(0, name.length - extension.length - 1);
    final location = await FileSaver.instance.saveToDownloads(
      name: base,
      bytes: bytes,
      fileExtension: extension,
      mimeType: MimeType.json,
    );
    if (location == null || location.isEmpty) {
      throw StateError('Could not save classic grade diagnostic export.');
    }
    return location;
  }
}

/// Builds the sanitized diagnostic payload from in-memory [AppState].
Map<String, Object?> buildClassicGradesDiagnosticPayload(
  AppState state, {
  required DateTime generatedAt,
}) {
  final rows = <Map<String, Object?>>[];
  final seenComponents = <GradeComponent>{};
  for (final subject in state.gradeSubjects) {
    if (subject.component != null) seenComponents.add(subject.component!);
    rows.add(_subjectRow(subject));
  }
  // Defensive fallback for a state where grades were populated directly.
  for (final grade in state.grades) {
    if (seenComponents.contains(grade)) continue;
    rows.add({
      'courseSectionId': null,
      'description': grade.description,
      'source': null,
      'isProvisional': false,
      'retrying': false,
      'retryAttempt': 0,
      'status': 'success',
      'hasGrade': true,
      'hasError': false,
      'error': null,
      'component': _componentJson(grade),
    });
  }

  final sections = state.classicContent.courses;
  return {
    'generatedAt': generatedAt.toUtc().toIso8601String(),
    'source': 'SPIGAA classic SIGAA in-memory AppState',
    'readOnly': true,
    'classicLinked': state.classicLinked,
    'gradesLoading': state.gradesLoading,
    'gradesError': _errorJson(state.gradesError),
    'enrolledSections': sections == null
        ? null
        : [
            for (final section in sections)
              {
                'courseSectionId': section.courseSectionId,
                'name': section.name,
              },
          ],
    'subjects': rows,
  };
}

Map<String, Object?> _subjectRow(GradeSubjectState subject) {
  final component = subject.component;
  final error = subject.error;
  final String status;
  if (component != null && error == null) {
    status = 'success';
  } else if (component != null) {
    status = 'successWithError';
  } else if (error != null) {
    status = 'failure';
  } else {
    status = 'pending';
  }
  return {
    'courseSectionId': subject.courseSectionId,
    'description': subject.description,
    'source': subject.source?.name,
    'isProvisional': subject.isProvisional,
    'retrying': subject.retrying,
    'retryAttempt': subject.retryAttempt,
    'status': status,
    'hasGrade': subject.hasGrade,
    'hasError': subject.hasError,
    'error': _errorJson(error),
    'component': component == null ? null : _componentJson(component),
  };
}

Map<String, Object?> _componentJson(GradeComponent component) => {
  'description': component.description,
  'officialAverage': component.officialAverage,
  'finalResult': component.finalResult,
  'year': component.year,
  'term': component.term,
  'units': [for (final unit in component.units) _unitJson(unit)],
};

Map<String, Object?> _unitJson(GradeUnit unit) => {
  'grade': unit.grade,
  'isRecovery': unit.isRecovery,
  'assessments': [
    for (final assessment in unit.assessments) _assessmentJson(assessment),
  ],
};

Map<String, Object?> _assessmentJson(Assessment assessment) => {
  'abbreviation': assessment.abbreviation,
  'name': assessment.name,
  'grade': assessment.grade,
  'weight': assessment.weight,
};

Map<String, Object?>? _errorJson(Object? error) {
  if (error == null) return null;
  return {
    'runtimeType': error.runtimeType.toString(),
    'isClassicNeedsRelink': error is ClassicNeedsRelinkException,
  };
}

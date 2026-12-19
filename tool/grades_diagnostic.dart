/// Read-only diagnostic for the live Meu IFSC REST grades response.
///
/// Run from the SPIGAA repository root:
///   dart run tool/grades_diagnostic.dart
///
/// Credentials are read by tool/tool_credentials.dart from environment
/// variables. The companion run_grades_diagnostic.sh prompts for them safely.
/// No request/response bodies, credentials, tokens, cookies, or student IDs
/// are printed or persisted. The report contains only selected grade fields.
library;

import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:spigaa/data/services.dart';
import 'package:spigaa/data/tls_policy.dart';
import 'package:spigaa/models.dart';

import 'tool_credentials.dart';

const _requestTimeout = Duration(seconds: 25);

/// Logs only request method, HTTPS host, redacted path, status and duration.
/// Request headers, query strings, bodies and response bodies are never logged.
class _TracingClient extends http.BaseClient {
  _TracingClient(this._inner);

  final http.Client _inner;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final safePath = redactLogPath(request.url.path);
    final label = '${request.method} ${request.url.host}$safePath';
    final stopwatch = Stopwatch()..start();
    stdout.writeln('[http] -> $label');

    try {
      final response = await _inner.send(request).timeout(_requestTimeout);
      stdout.writeln(
        '[http] <- $label: HTTP ${response.statusCode} '
        '(${stopwatch.elapsedMilliseconds} ms)',
      );
      return response;
    } catch (error) {
      stdout.writeln(
        '[http] <- $label: FAILED (${error.runtimeType}, '
        '${stopwatch.elapsedMilliseconds} ms)',
      );
      rethrow;
    }
  }

  @override
  void close() => _inner.close();
}

class _EndpointStatus {
  const _EndpointStatus({
    required this.endpoint,
    required this.success,
    this.recordCount,
    this.errorKind,
    this.errorHop,
    this.errorCause,
    this.errorType,
  });

  final String endpoint;
  final bool success;
  final int? recordCount;
  final String? errorKind;
  final String? errorHop;
  final String? errorCause;
  final String? errorType;

  Map<String, Object?> toJson() => {
    'endpoint': endpoint,
    'success': success,
    'recordCount': recordCount,
    'errorKind': errorKind,
    'errorHop': errorHop,
    'errorCause': errorCause,
    'errorType': errorType,
  };
}

Map<String, dynamic>? _asJsonMap(Object? value) {
  if (value is Map<String, dynamic>) return value;
  if (value is Map) {
    return value.map((key, value) => MapEntry(key.toString(), value));
  }
  return null;
}

Map<String, Object?> _field(
  Map<String, dynamic> source,
  String key, {
  Object? Function(Object?)? transform,
}) {
  if (!source.containsKey(key)) return {'present': false};
  final value = source[key];
  return {
    'present': true,
    'value': transform == null ? value : transform(value),
  };
}

Object? _sanitizeAssessments(Object? value) {
  if (value == null) return null;
  if (value is! List) return {'unexpectedType': value.runtimeType.toString()};

  return value.map((entry) {
    final assessment = _asJsonMap(entry);
    if (assessment == null) {
      return {'entryType': entry.runtimeType.toString()};
    }
    return {
      'abreviacao': _field(assessment, 'abreviacao'),
      'denominacao': _field(assessment, 'denominacao'),
      'nota': _field(assessment, 'nota'),
      'peso': _field(assessment, 'peso'),
    };
  }).toList();
}

Object? _sanitizeUnits(Object? value) {
  if (value == null) return null;
  if (value is! List) return {'unexpectedType': value.runtimeType.toString()};

  return value.map((entry) {
    final unit = _asJsonMap(entry);
    if (unit == null) return {'entryType': entry.runtimeType.toString()};
    return {
      'nota': _field(unit, 'nota'),
      'avaliacaoUnidades': _field(
        unit,
        'avaliacaoUnidades',
        transform: _sanitizeAssessments,
      ),
    };
  }).toList();
}

bool _hasGradeValue(Object? value) {
  if (value == null) return false;
  if (value is String) return value.trim().isNotEmpty;
  return value is num;
}

bool _hasDetailedGradeValue(Map<String, dynamic> record) {
  final units = record['notasUnidade'];
  if (units is List) {
    for (final entry in units) {
      final unit = _asJsonMap(entry);
      if (unit == null) continue;
      if (_hasGradeValue(unit['nota'])) return true;
      final assessments = unit['avaliacaoUnidades'];
      if (assessments is List) {
        for (final assessmentEntry in assessments) {
          final assessment = _asJsonMap(assessmentEntry);
          if (assessment != null && _hasGradeValue(assessment['nota'])) {
            return true;
          }
        }
      }
    }
  }

  final topLevelAssessments = record['avaliacaoUnidades'];
  if (topLevelAssessments is List) {
    for (final entry in topLevelAssessments) {
      final assessment = _asJsonMap(entry);
      if (assessment != null && _hasGradeValue(assessment['nota'])) return true;
    }
  }
  return false;
}

String _gradePresence(Map<String, dynamic> record) {
  if (_hasGradeValue(record['media']) ||
      _hasGradeValue(record['resultadoFinal'])) {
    // This means a summary value exists; it does not claim the record is
    // complete or equivalent to the classic SIGAA report.
    return 'summaryValuePresent';
  }
  if (_hasDetailedGradeValue(record)) return 'detailedValuesWithoutSummary';
  return 'noNonNullGradeValues';
}

String _idAlias(Object? value, Map<String, String> aliases) {
  final key = value.toString();
  return aliases.putIfAbsent(
    key,
    () => 'rest_component_${(aliases.length + 1).toString().padLeft(3, '0')}',
  );
}

String _normalizeDescription(String value) =>
    value.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');

Map<String, Object?> _buildGradesReport(List<dynamic> decoded) {
  final records = <Map<String, dynamic>>[];
  var malformedEntries = 0;
  for (final entry in decoded) {
    final record = _asJsonMap(entry);
    if (record == null) {
      malformedEntries++;
    } else {
      records.add(record);
    }
  }

  final idAliases = <String, String>{};
  final idCounts = <String, int>{};
  final descriptionCounts = <String, int>{};
  final outputRecords = <Map<String, Object?>>[];

  var withMedia = 0;
  var mediaNull = 0;
  var mediaEmpty = 0;
  var mediaMissing = 0;
  var withFinalResult = 0;
  var finalResultNull = 0;
  var finalResultEmpty = 0;
  var finalResultMissing = 0;
  var unitsMissing = 0;
  var unitsNull = 0;
  var unitsEmpty = 0;
  var unitsPopulated = 0;
  var unitsWrongType = 0;
  var withPopulatedAssessments = 0;
  var withDetailedGrades = 0;
  var withAnyGradeValue = 0;
  var hasExplicitSectionId = 0;
  var summaryValuePresent = 0;
  var detailedValuesWithoutSummary = 0;
  var noNonNullGradeValues = 0;

  for (var index = 0; index < records.length; index++) {
    final record = records[index];
    final rawId = record['idMatriculaComponente'];
    final alias = rawId == null ? null : _idAlias(rawId, idAliases);
    if (alias != null) idCounts[alias] = (idCounts[alias] ?? 0) + 1;

    final description = record['componenteDescricao'];
    if (description is String && description.trim().isNotEmpty) {
      final normalized = _normalizeDescription(description);
      descriptionCounts[normalized] = (descriptionCounts[normalized] ?? 0) + 1;
    }

    if (!record.containsKey('media')) {
      mediaMissing++;
    } else if (record['media'] == null) {
      mediaNull++;
    } else if (record['media'] is String &&
        (record['media'] as String).trim().isEmpty) {
      mediaEmpty++;
    } else {
      withMedia++;
    }

    if (!record.containsKey('resultadoFinal')) {
      finalResultMissing++;
    } else if (record['resultadoFinal'] == null) {
      finalResultNull++;
    } else if (record['resultadoFinal'] is String &&
        (record['resultadoFinal'] as String).trim().isEmpty) {
      finalResultEmpty++;
    } else {
      withFinalResult++;
    }

    final units = record['notasUnidade'];
    if (!record.containsKey('notasUnidade')) {
      unitsMissing++;
    } else if (units == null) {
      unitsNull++;
    } else if (units is! List) {
      unitsWrongType++;
    } else if (units.isEmpty) {
      unitsEmpty++;
    } else {
      unitsPopulated++;
    }

    // Assessments may be nested inside each unit or published at the record
    // level. Count a record once, regardless of how many assessment lists it
    // contains, and do not require notasUnidade to be populated.
    final nestedAssessments = units is List && units.any((entry) {
      final unit = _asJsonMap(entry);
      final assessments = unit?['avaliacaoUnidades'];
      return assessments is List && assessments.isNotEmpty;
    });
    final topLevelAssessments = record['avaliacaoUnidades'];
    final hasTopLevelAssessments =
        topLevelAssessments is List && topLevelAssessments.isNotEmpty;
    if (nestedAssessments || hasTopLevelAssessments) {
      withPopulatedAssessments++;
    }

    final hasSummaryValue = _hasGradeValue(record['media']) ||
        _hasGradeValue(record['resultadoFinal']);
    final hasDetailedValues = _hasDetailedGradeValue(record);
    final presence = _gradePresence(record);
    if (hasDetailedValues) withDetailedGrades++;
    if (hasSummaryValue || hasDetailedValues) withAnyGradeValue++;
    switch (presence) {
      case 'summaryValuePresent':
        summaryValuePresent++;
        break;
      case 'detailedValuesWithoutSummary':
        detailedValuesWithoutSummary++;
        break;
      default:
        noNonNullGradeValues++;
        break;
    }

    if (record['idTurma'] != null || record['courseSectionId'] != null) {
      hasExplicitSectionId++;
    }

    outputRecords.add({
      'recordIndex': index + 1,
      'restComponentId': {
        'present': record.containsKey('idMatriculaComponente'),
        'isNull': rawId == null,
        'pseudonym': alias,
      },
      'hasExplicitSectionIdentifier':
          record['idTurma'] != null || record['courseSectionId'] != null,
      'componenteDescricao': _field(record, 'componenteDescricao'),
      'ano': _field(record, 'ano'),
      'periodo': _field(record, 'periodo'),
      'media': _field(record, 'media'),
      'resultadoFinal': _field(record, 'resultadoFinal'),
      'notasUnidade': _field(
        record,
        'notasUnidade',
        transform: _sanitizeUnits,
      ),
      'avaliacaoUnidades': _field(
        record,
        'avaliacaoUnidades',
        transform: _sanitizeAssessments,
      ),
      'gradeDataPresence': presence,
    });
  }

  final duplicateIds = idCounts.entries.where((entry) => entry.value > 1).toList();
  final duplicateDescriptions = descriptionCounts.entries
      .where((entry) => entry.value > 1)
      .toList();

  return {
    'totalRecords': decoded.length,
    'validObjectRecords': records.length,
    'malformedEntries': malformedEntries,
    'withMedia': withMedia,
    'mediaNull': mediaNull,
    'mediaEmptyString': mediaEmpty,
    'mediaMissing': mediaMissing,
    'withFinalResult': withFinalResult,
    'finalResultNull': finalResultNull,
    'finalResultEmptyString': finalResultEmpty,
    'finalResultMissing': finalResultMissing,
    'notasUnidade': {
      'missing': unitsMissing,
      'null': unitsNull,
      'empty': unitsEmpty,
      'populated': unitsPopulated,
      'unexpectedType': unitsWrongType,
    },
    'recordsWithPopulatedUnitAssessments': withPopulatedAssessments,
    'recordsWithDetailedGradeValues': withDetailedGrades,
    'recordsWithAnyNonNullGradeValue': withAnyGradeValue,
    'gradeDataPresence': {
      'summaryValuePresent': summaryValuePresent,
      'detailedValuesWithoutSummary': detailedValuesWithoutSummary,
      'noNonNullGradeValues': noNonNullGradeValues,
    },
    'recordsWithExplicitSectionIdentifier': hasExplicitSectionId,
    'duplicateRestComponentIds': duplicateIds
        .map((entry) => {'pseudonym': entry.key, 'count': entry.value})
        .toList(),
    'duplicateDescriptions': duplicateDescriptions
        .map((entry) => {'normalizedDescription': entry.key, 'count': entry.value})
        .toList(),
    'records': outputRecords,
  };
}

void _printAuthException(AuthException error) {
  stderr.writeln('Authentication failed.');
  stderr.writeln('  classification: ${error.kind.name}');
  if (error.hop != null) stderr.writeln('  failed step: ${error.hop}');
  if (error.cause != null) stderr.writeln('  technical cause: ${error.cause}');
  stderr.writeln('  message: ${error.message}');
}

void _printUnexpectedFailure(Object error, StackTrace stackTrace) {
  stderr.writeln('Unexpected failure: ${error.runtimeType}');
  final frames = stackTrace.toString().split('\n').take(10);
  for (final frame in frames) {
    if (frame.trim().isNotEmpty) stderr.writeln('  $frame');
  }
}

Future<void> main() async {
  stdout.writeln('SPIGAA — Meu IFSC REST grades diagnostic');
  stdout.writeln('Read-only; no academic data is uploaded anywhere.');
  stdout.writeln('Request trace shows only method, host, redacted path, status and time.\n');

  // Match lib/main.dart: install the app's verified TLS trust policy before
  // creating any package:http client. No trust-all or certificate bypass.
  installPinnedRootTlsPolicy();

  final client = _TracingClient(http.Client());
  try {
    final auth = AuthService(client: client);
    stdout.writeln('Checking local credential variables...');

    Session session;
    try {
      session = await loginUsingEnvironmentCredentials(auth);
      stdout.writeln('\nOAuth login: successful');
      stdout.writeln(
        'Session lifetime remaining: '
        '${session.expiresAt.difference(DateTime.now()).inMinutes} minute(s).\n',
      );
    } on AuthException catch (error) {
      _printAuthException(error);
      exitCode = 1;
      return;
    } catch (error, stackTrace) {
      _printUnexpectedFailure(error, stackTrace);
      exitCode = 1;
      return;
    }

    // Reuse the same HTTP client for AuthService and ApiClient, matching the
    // AppState constructor in production (one client shared by both services).
    final api = ApiClient(auth: auth, session: session, client: client);
    final endpointResults = <_EndpointStatus>[];

    stdout.writeln('Querying GET /v1/matriculas...');
    List<Enrollment> enrollments;
    try {
      enrollments = await api.getEnrollments();
      endpointResults.add(
        _EndpointStatus(
          endpoint: '/v1/matriculas',
          success: true,
          recordCount: enrollments.length,
        ),
      );
      stdout.writeln('  OK: ${enrollments.length} enrollment record(s).');
    } on AuthException catch (error) {
      endpointResults.add(
        _EndpointStatus(
          endpoint: '/v1/matriculas',
          success: false,
          errorKind: error.kind.name,
          errorHop: error.hop,
          errorCause: error.cause,
          errorType: error.runtimeType.toString(),
        ),
      );
      _printAuthException(error);
      exitCode = 1;
      return;
    } catch (error, stackTrace) {
      endpointResults.add(
        _EndpointStatus(
          endpoint: '/v1/matriculas',
          success: false,
          errorType: error.runtimeType.toString(),
        ),
      );
      _printUnexpectedFailure(error, stackTrace);
      exitCode = 1;
      return;
    }

    if (enrollments.isEmpty || enrollments.first.studentId <= 0) {
      stderr.writeln(
        'No usable enrollment/idDiscente was returned. Student identifiers are hidden.',
      );
      exitCode = 1;
      return;
    }

    // SPIGAA currently uses the first enrollment returned by /v1/matriculas.
    final enrollment = enrollments.first;
    final studentId = enrollment.studentId;
    stdout.writeln(
      'Selected the first enrollment: period '
      '${enrollment.year > 0 ? enrollment.year : 'unknown'}/'
      '${enrollment.term > 0 ? enrollment.term : 'unknown'}.',
    );
    stdout.writeln('Student identifiers and enrollment numbers are hidden.\n');

    Map<String, Object?>? gradesReport;
    stdout.writeln('Querying GET /v1/notas/{idDiscente}...');
    try {
      final raw = await api.getRaw('/v1/notas/$studentId');
      final decoded = jsonDecode(raw);
      if (decoded is! List) {
        throw const FormatException('Grades response is not a JSON array.');
      }
      gradesReport = _buildGradesReport(decoded);
      endpointResults.add(
        _EndpointStatus(
          endpoint: '/v1/notas/{idDiscente}',
          success: true,
          recordCount: decoded.length,
        ),
      );
      stdout.writeln('  OK: ${decoded.length} grade record(s).');
    } on AuthException catch (error) {
      endpointResults.add(
        _EndpointStatus(
          endpoint: '/v1/notas/{idDiscente}',
          success: false,
          errorKind: error.kind.name,
          errorHop: error.hop,
          errorCause: error.cause,
          errorType: error.runtimeType.toString(),
        ),
      );
      _printAuthException(error);
    } on FormatException catch (error) {
      endpointResults.add(
        _EndpointStatus(
          endpoint: '/v1/notas/{idDiscente}',
          success: false,
          errorType: error.runtimeType.toString(),
        ),
      );
      stderr.writeln('  Invalid response shape: ${error.message}');
    } catch (error, stackTrace) {
      endpointResults.add(
        _EndpointStatus(
          endpoint: '/v1/notas/{idDiscente}',
          success: false,
          errorType: error.runtimeType.toString(),
        ),
      );
      _printUnexpectedFailure(error, stackTrace);
    }

    stdout.writeln('\nQuerying GET /v1/horarios/{idDiscente}...');
    try {
      final schedule = await api.getSchedule(studentId);
      final classCount = schedule.fold<int>(
        0,
        (sum, day) => sum + day.classes.length,
      );
      endpointResults.add(
        _EndpointStatus(
          endpoint: '/v1/horarios/{idDiscente}',
          success: true,
          recordCount: schedule.length,
        ),
      );
      stdout.writeln(
        '  OK: ${schedule.length} day record(s), $classCount class session(s).',
      );
    } on AuthException catch (error) {
      endpointResults.add(
        _EndpointStatus(
          endpoint: '/v1/horarios/{idDiscente}',
          success: false,
          errorKind: error.kind.name,
          errorHop: error.hop,
          errorCause: error.cause,
          errorType: error.runtimeType.toString(),
        ),
      );
      _printAuthException(error);
    } catch (error, stackTrace) {
      endpointResults.add(
        _EndpointStatus(
          endpoint: '/v1/horarios/{idDiscente}',
          success: false,
          errorType: error.runtimeType.toString(),
        ),
      );
      _printUnexpectedFailure(error, stackTrace);
    }

    final report = <String, Object?>{
      'generatedAt': DateTime.now().toIso8601String(),
      'source': 'Meu IFSC REST API',
      'readOnly': true,
      'selectedEnrollment': {
        'year': enrollment.year,
        'term': enrollment.term,
      },
      'endpoints': endpointResults.map((result) => result.toJson()).toList(),
      'grades': gradesReport,
      'redaction': {
        'studentId': 'not included',
        'enrollmentNumber': 'not included',
        'studentNameAndEmail': 'not requested',
        'restComponentIds': 'replaced with stable per-report pseudonyms',
        'tokensCookiesAndCredentials': 'not included',
      },
    };

    final outputDirectory = await Directory.systemTemp.createTemp(
      'spigaa-grades-diagnostic-',
    );
    final timestamp = DateTime.now()
        .toIso8601String()
        .replaceAll(':', '-')
        .replaceAll('.', '-');
    final outputFile = File('${outputDirectory.path}/grades-$timestamp.json');
    await outputFile.writeAsString(
      const JsonEncoder.withIndent('  ').convert(report),
      flush: true,
    );

    stdout.writeln('\n=== Grade response summary ===');
    if (gradesReport == null) {
      stdout.writeln('Grades response could not be analyzed.');
    } else {
      stdout.writeln('Total records: ${gradesReport['totalRecords']}');
      stdout.writeln('With media: ${gradesReport['withMedia']}');
      stdout.writeln('media null: ${gradesReport['mediaNull']}');
      stdout.writeln('media empty string: ${gradesReport['mediaEmptyString']}');
      stdout.writeln('media missing: ${gradesReport['mediaMissing']}');
      stdout.writeln('With resultadoFinal: ${gradesReport['withFinalResult']}');
      stdout.writeln('With populated notasUnidade: '
          '${(gradesReport['notasUnidade'] as Map)['populated']}');
      stdout.writeln('With detailed grade values: '
          '${gradesReport['recordsWithDetailedGradeValues']}');
      stdout.writeln('With explicit section identifier: '
          '${gradesReport['recordsWithExplicitSectionIdentifier']}');
    }

    stdout.writeln('\nSanitized JSON report saved locally:');
    stdout.writeln(outputFile.path);
    stdout.writeln('It is outside the repository and contains no student ID or secrets.');
  } finally {
    client.close();
  }
}

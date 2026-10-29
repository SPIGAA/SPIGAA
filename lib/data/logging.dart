/// Sanitized development diagnostics (disabled when assertions are off).
///
/// Deliberately `print` rather than `debugPrint`: this file is pure Dart (no
/// Flutter import) so the scripts in `tool/` can `dart run` it. Flutter still
/// routes debug stdout to logcat under the `flutter` tag.
library;

const _studentScopedEndpoints = {
  'alunos',
  'discentes',
  'enrollments',
  'horarios',
  'matriculas',
  'notas',
  'students',
};

/// Returns a path suitable for diagnostics: query values are discarded and
/// student-scoped endpoint IDs are replaced with a marker.
String redactLogPath(String value) {
  final uri = Uri.tryParse(value);
  final path = uri?.path ?? value.split('?').first;
  final segments = path.split('/');
  for (var index = 1; index < segments.length; index++) {
    if (_studentScopedEndpoints.contains(segments[index - 1].toLowerCase()) &&
        segments[index].isNotEmpty) {
      segments[index] = '[redacted]';
    }
  }
  return segments.join('/');
}

bool get _debugLoggingEnabled {
  var enabled = false;
  assert(() {
    enabled = true;
    return true;
  }());
  return enabled;
}

void authLog(String message) => _debugLog('student_portal/auth', message);

void appLog(String message) => _debugLog('student_portal/app', message);

void _debugLog(String tag, String message) {
  if (!_debugLoggingEnabled) return;
  // ignore: avoid_print
  print('[$tag] $message');
}

/// Structural guard against persisting JSF navigation state.
///
/// Plan §5.2 narrows the check to shapes: a form is identified by its magic
/// view-state keys or by the exact serialised `JsfForm` shape `{action,
/// fields}`. String contents are never inspected, because academic content may
/// legitimately mention `jsfcljs` or `user.login`.
library;

/// Thrown when an encoded payload still contains JSF navigation state.
class CacheFormLeakException implements Exception {
  /// Creates an exception for the offending JSON-path-ish [path].
  const CacheFormLeakException(this.path);

  /// Location of the leak, e.g. `data.units[0].form`.
  final String path;

  @override
  String toString() => 'CacheFormLeakException at $path';
}

/// Keys that mark a map as a serialised JSF form.
const Set<String> _formStateKeys = <String>{
  'javax.faces.ViewState',
  'javax.faces.ClientWindow',
};

/// Returns true when [encoded] contains a JSF form shape anywhere.
bool containsFormFields(Object? encoded) => _findLeak(encoded, '') != null;

/// Throws [CacheFormLeakException] for the first offending location.
///
/// An offending map is reported before its children, so the shallowest and
/// earliest-in-iteration location wins. The root itself is reported as
/// `<root>` when it is a form.
void assertNoFormFields(Object? encoded) {
  final path = _findLeak(encoded, '');
  if (path != null) {
    throw CacheFormLeakException(path);
  }
}

/// Walks [value] and returns the first offending path, or `null`.
String? _findLeak(Object? value, String path) {
  if (value is Map) {
    if (_isFormMap(value)) {
      return path.isEmpty ? '<root>' : path;
    }
    for (final entry in value.entries) {
      final key = entry.key;
      final childPath = path.isEmpty ? '$key' : '$path.$key';
      final leak = _findLeak(entry.value, childPath);
      if (leak != null) {
        return leak;
      }
    }
    return null;
  }
  if (value is List) {
    for (var i = 0; i < value.length; i++) {
      final leak = _findLeak(value[i], '$path[$i]');
      if (leak != null) {
        return leak;
      }
    }
  }
  return null;
}

/// Returns true when [map] has a JSF form shape.
///
/// Rule 1: it carries a JSF view-state key. Rule 2: its key set is exactly
/// `{action, fields}`, `action` is a string, and every `fields` key is a
/// string. Nothing else is treated as a form.
bool _isFormMap(Map<Object?, Object?> map) {
  for (final key in map.keys) {
    if (key is String && _formStateKeys.contains(key)) {
      return true;
    }
  }

  if (map.length != 2 ||
      !map.containsKey('action') ||
      !map.containsKey('fields')) {
    return false;
  }
  if (map['action'] is! String) {
    return false;
  }
  final fields = map['fields'];
  if (fields is! Map) {
    return false;
  }
  for (final key in fields.keys) {
    if (key is! String) {
      return false;
    }
  }
  return true;
}

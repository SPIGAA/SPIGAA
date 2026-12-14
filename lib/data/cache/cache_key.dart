/// Identifies one cached document: an account, a resource, and an optional
/// scope (e.g. a course section id).
library;

/// Valid characters for key components: alphanumeric, dot, underscore, hyphen.
/// Must not start with a dot (so `.tmp`/`.bak` can never be addressed).
/// Must not contain path separators, `..`, or control characters.
/// This is the first line of defence against path traversal.
const String _keyPattern = r'^[A-Za-z0-9][A-Za-z0-9._-]*$';
final RegExp _keyRegex = RegExp(_keyPattern);

/// Thrown when a [CacheKey] component fails validation.
class CacheKeyValidationError extends ArgumentError {
  CacheKeyValidationError(super.message);
}

/// Identifies one cached document: an account, a resource, and an optional
/// scope (e.g. a course section id).
class CacheKey {
  /// Creates a cache key with the given components.
  ///
  /// All components must be non-empty and match `^[A-Za-z0-9][A-Za-z0-9._-]*$`.
  /// They must not contain path separators, `..`, or control characters.
  /// Leading `.` is rejected so `.tmp`/`.bak` can never be addressed.
  ///
  /// Validation runs at runtime in all build modes (not `assert`).
  CacheKey({required this.accountKey, required this.resource, this.scopeId}) {
    _validateComponent(accountKey, 'accountKey');
    _validateComponent(resource, 'resource');
    if (scopeId != null) {
      _validateComponent(scopeId!, 'scopeId');
    }
  }

  /// The account this key belongs to (hashed, never the raw username).
  final String accountKey;

  /// The resource name (e.g. `grades`, `courses`, `schedule`).
  final String resource;

  /// Optional scope identifier (e.g. a `courseSectionId` for per-course data).
  final String? scopeId;

  /// The relative path under the account directory.
  ///
  /// - When [scopeId] is null: `'$resource.json'` (e.g. `grades.json`).
  /// - When [scopeId] is set: `'$resource/$scopeId.json'` (e.g. `course/abc123.json`).
  String get relativePath {
    if (scopeId == null) {
      return '$resource.json';
    }
    return '$resource/$scopeId.json';
  }

  /// Validates a key component.
  static void _validateComponent(String value, String name) {
    if (value.isEmpty) {
      throw CacheKeyValidationError('$name must not be empty');
    }
    if (value.startsWith('.')) {
      throw CacheKeyValidationError('$name must not start with "."');
    }
    if (value.contains('/') || value.contains('\\')) {
      throw CacheKeyValidationError('$name must not contain path separators');
    }
    if (value.contains('..')) {
      throw CacheKeyValidationError('$name must not contain ".."');
    }
    // Control characters (ASCII 0-31 and 127)
    if (value.codeUnits.any((c) => c < 32 || c == 127)) {
      throw CacheKeyValidationError(
        '$name must not contain control characters',
      );
    }
    if (!_keyRegex.hasMatch(value)) {
      throw CacheKeyValidationError(
        '$name must match $_keyPattern (alphanumeric, dot, underscore, hyphen; no leading dot)',
      );
    }
  }

  /// Returns true if [value] is a valid key component.
  ///
  /// Use this for validating account keys before passing them to store methods.
  static bool isComponent(String value) {
    if (value.isEmpty) return false;
    if (value.startsWith('.')) return false;
    if (value.contains('/') || value.contains('\\')) return false;
    if (value.contains('..')) return false;
    if (value.codeUnits.any((c) => c < 32 || c == 127)) return false;
    return _keyRegex.hasMatch(value);
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is CacheKey &&
          runtimeType == other.runtimeType &&
          accountKey == other.accountKey &&
          resource == other.resource &&
          scopeId == other.scopeId;

  @override
  int get hashCode => Object.hash(accountKey, resource, scopeId);

  /// Returns a string representation that omits account and scope identifiers.
  ///
  /// NEVER includes [accountKey] in strings/logs.
  @override
  String toString() => 'CacheKey($resource${scopeId == null ? '' : ', scoped'})';
}

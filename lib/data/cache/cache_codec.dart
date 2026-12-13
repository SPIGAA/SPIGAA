/// Codec contract and shared JSON helpers for cached resources.
///
/// Every cached resource has exactly one [CacheCodec] implementation. Codecs
/// encode models into JSON-safe maps, decode them with precise error reporting,
/// and produce a stable content digest used for change detection.
library;

import 'dart:convert';

import 'package:crypto/crypto.dart';

/// Thrown when a cached payload cannot be encoded or decoded.
class CacheCodecException implements Exception {
  /// Creates an exception with a human-readable [message].
  const CacheCodecException(this.message);

  /// Description of the failure.
  final String message;

  @override
  String toString() => 'CacheCodecException: $message';
}

/// Converts one cached model to and from JSON, and computes its digest.
abstract interface class CacheCodec<T> {
  /// Resource name, matching the `ResourceSpec` registry (e.g. `'grades'`).
  String get resource;

  /// Encodes [value] into a JSON-safe map. Must never include a `JsfForm`.
  Map<String, Object?> encode(T value);

  /// Decodes [json]. Must throw [CacheCodecException], never a raw
  /// `TypeError`/`CastError`, for malformed input.
  T decode(Map<String, Object?> json);

  /// Stable content digest. Defaults to SHA-256 over the canonical JSON of
  /// [encode]. Codecs override this only to sort lists whose order is not
  /// semantic.
  String digest(T value) => digestOf(encode(value));
}

/// Encodes a [num] as its shortest round-trip string form.
///
/// This is the plan §5.3 lossless rule: `value.toString()` for both `int` and
/// `double`, never fixed-point scaling.
String encodeNum(num value) => value.toString();

/// Decodes a required number from native JSON numbers or a numeric string.
///
/// Integers stay integers and doubles stay doubles (`'10'` → `int`,
/// `'10.0'` → `double`). Throws [CacheCodecException] naming [field] otherwise.
num decodeNum(Object? value, String field) {
  if (value is num) {
    return value;
  }
  if (value is String) {
    final parsed = num.tryParse(value);
    if (parsed != null) {
      return parsed;
    }
  }
  throw CacheCodecException('$field is not a number');
}

/// Decodes an optional number; `null` passes through.
///
/// Throws [CacheCodecException] naming [field] for a non-null non-number.
num? decodeNumOrNull(Object? value, String field) {
  if (value == null) {
    return null;
  }
  return decodeNum(value, field);
}

/// Decodes a required integer from a native `int` or an integer string.
///
/// A `double` is rejected even when integral (`1.0` is not an `int`). Throws
/// [CacheCodecException] naming [field] otherwise.
int decodeInt(Object? value, String field) {
  if (value is int) {
    return value;
  }
  if (value is String) {
    final parsed = int.tryParse(value);
    if (parsed != null) {
      return parsed;
    }
  }
  throw CacheCodecException('$field is not an integer');
}

/// Decodes an optional integer; `null` passes through.
///
/// Throws [CacheCodecException] naming [field] for a non-null non-integer.
int? decodeIntOrNull(Object? value, String field) {
  if (value == null) {
    return null;
  }
  return decodeInt(value, field);
}

/// Decodes a required string.
///
/// Throws [CacheCodecException] naming [field] for anything else.
String decodeString(Object? value, String field) {
  if (value is String) {
    return value;
  }
  throw CacheCodecException('$field is not a string');
}

/// Decodes an optional string; `null` passes through.
///
/// Throws [CacheCodecException] naming [field] for a non-null non-string.
String? decodeStringOrNull(Object? value, String field) {
  if (value == null) {
    return null;
  }
  return decodeString(value, field);
}

/// Decodes a required boolean.
///
/// Throws [CacheCodecException] naming [field] for anything else.
bool decodeBool(Object? value, String field) {
  if (value is bool) {
    return value;
  }
  throw CacheCodecException('$field is not a boolean');
}

/// Decodes an optional boolean; `null` passes through.
///
/// Throws [CacheCodecException] naming [field] for a non-null non-boolean.
bool? decodeBoolOrNull(Object? value, String field) {
  if (value == null) {
    return null;
  }
  return decodeBool(value, field);
}

/// Encodes a date as UTC epoch milliseconds, or `null`.
Object? encodeDate(DateTime? value) => value?.toUtc().millisecondsSinceEpoch;

/// Decodes a date from epoch milliseconds (stored as UTC), or `null`.
///
/// Throws [CacheCodecException] naming [field] unless the value is an `int`.
DateTime? decodeDate(Object? value, String field) {
  if (value == null) {
    return null;
  }
  if (value is int) {
    return DateTime.fromMillisecondsSinceEpoch(value, isUtc: true);
  }
  throw CacheCodecException('$field is not an epoch-milliseconds integer');
}

/// Decodes a required map with string keys.
///
/// Converts the result to `Map<String, Object?>` explicitly so no `TypeError`
/// escapes. Throws [CacheCodecException] naming [field] otherwise.
Map<String, Object?> decodeMap(Object? value, String field) {
  if (value is! Map) {
    throw CacheCodecException('$field is not a map');
  }
  final result = <String, Object?>{};
  for (final entry in value.entries) {
    final key = entry.key;
    if (key is! String) {
      throw CacheCodecException('$field has a non-string key');
    }
    result[key] = entry.value;
  }
  return result;
}

/// Decodes a required list.
///
/// The values are returned unvalidated; codecs decode each element. Throws
/// [CacheCodecException] naming [field] when the value is not a `List`.
List<Object?> decodeList(Object? value, String field) {
  if (value is! List) {
    throw CacheCodecException('$field is not a list');
  }
  return List<Object?>.from(value);
}

/// Serialises [value] as canonical JSON: sorted map keys, no whitespace.
///
/// Lists keep their order and numbers use `num.toString()`. The output is
/// deterministic, so equal values always produce equal digests. Throws
/// [CacheCodecException] for any value that JSON cannot represent (including
/// `DateTime`, non-string map keys, and non-finite doubles).
String canonicalJson(Object? value) {
  final buffer = StringBuffer();
  _writeCanonical(value, buffer, r'$');
  return buffer.toString();
}

/// Returns the lowercase-hex SHA-256 digest of the canonical JSON of [value].
String digestOf(Object? value) =>
    sha256.convert(utf8.encode(canonicalJson(value))).toString();

/// Writes the canonical form of [value] into [buffer].
///
/// [path] is only used to build clear error messages.
void _writeCanonical(Object? value, StringBuffer buffer, String path) {
  if (value == null) {
    buffer.write('null');
    return;
  }
  if (value is bool) {
    buffer.write(value ? 'true' : 'false');
    return;
  }
  if (value is num) {
    if (value is double && !value.isFinite) {
      throw CacheCodecException('non-finite number at $path');
    }
    buffer.write(value.toString());
    return;
  }
  if (value is String) {
    buffer.write(jsonEncode(value));
    return;
  }
  if (value is List) {
    buffer.write('[');
    for (var i = 0; i < value.length; i++) {
      if (i > 0) {
        buffer.write(',');
      }
      _writeCanonical(value[i], buffer, '$path[$i]');
    }
    buffer.write(']');
    return;
  }
  if (value is Map) {
    final keys = <String>[];
    for (final key in value.keys) {
      if (key is! String) {
        throw CacheCodecException('non-string map key at $path');
      }
      keys.add(key);
    }
    keys.sort();
    buffer.write('{');
    for (var i = 0; i < keys.length; i++) {
      if (i > 0) {
        buffer.write(',');
      }
      final key = keys[i];
      buffer.write(jsonEncode(key));
      buffer.write(':');
      _writeCanonical(value[key], buffer, '$path.$key');
    }
    buffer.write('}');
    return;
  }
  throw CacheCodecException(
    'unsupported value of type ${value.runtimeType} at $path',
  );
}

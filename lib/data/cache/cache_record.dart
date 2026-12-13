/// Self-describing envelope and decoded record for cached resources.
library;

/// Thrown when a stored payload cannot be decoded into a [CacheEnvelope].
class CacheDecodeException implements Exception {
  const CacheDecodeException(this.message);

  final String message;

  @override
  String toString() => 'CacheDecodeException: $message';
}

/// The self-describing wrapper stored for every resource (plan §3).
///
/// Every cached document is an envelope containing metadata and the payload.
/// This allows schema evolution, corruption detection, and account isolation
/// without a central manifest.
class CacheEnvelope {
  /// Current schema version. A future schema behaves as a cache miss
  /// (plan §3.3) — it is never accepted silently.
  static const int currentSchema = 1;

  /// Creates an envelope with the given fields.
  ///
  /// [schema] defaults to 1. [complete] defaults to true.
  const CacheEnvelope({
    this.schema = 1,
    required this.account,
    required this.resource,
    this.scope,
    required this.storedAt,
    required this.validatedAt,
    required this.digest,
    this.complete = true,
    required this.data,
  });

  /// Schema version of the envelope format.
  final int schema;

  /// Account key this envelope belongs to (matches the directory name).
  final String account;

  /// Resource name (e.g. `grades`, `courses`).
  final String resource;

  /// Optional scope identifier (e.g. `courseSectionId`).
  final String? scope;

  /// When the envelope was written to disk (UTC).
  final DateTime storedAt;

  /// When the data was last validated against the server (UTC).
  final DateTime validatedAt;

  /// SHA-256 digest of the canonical projection of [data].
  final String digest;

  /// Whether the resource is complete (authoritative empty vs incomplete).
  final bool complete;

  /// The decoded payload.
  final Map<String, Object?> data;

  /// Converts the envelope to a JSON-serializable map.
  ///
  /// Dates are encoded as UTC epoch milliseconds (int).
  Map<String, Object?> toJson() {
    return <String, Object?>{
      'schema': schema,
      'account': account,
      'resource': resource,
      'scope': scope,
      'storedAt': storedAt.millisecondsSinceEpoch,
      'validatedAt': validatedAt.millisecondsSinceEpoch,
      'digest': digest,
      'complete': complete,
      'data': data,
    };
  }

  /// Creates an envelope from a JSON value.
  ///
  /// The argument is the raw result of `jsonDecode` ([Object?]), so this
  /// method can be called directly on parsed input. Throws
  /// [CacheDecodeException] with a specific message for each validation
  /// failure. Never throws a raw [TypeError] or [CastError].
  factory CacheEnvelope.fromJson(Object? json) {
    // Must be a non-null Map
    if (json is! Map) {
      throw const CacheDecodeException('Envelope JSON is not a map');
    }
    final map = json as Map<Object?, Object?>;
    if (map.isEmpty) {
      throw const CacheDecodeException('Envelope JSON is empty');
    }

    // schema: int == currentSchema
    final schemaRaw = map['schema'];
    int schema;
    if (schemaRaw is int) {
      if (schemaRaw != currentSchema) {
        throw CacheDecodeException('unsupported schema $schemaRaw');
      }
      schema = schemaRaw;
    } else {
      throw const CacheDecodeException('Missing or non-integer "schema"');
    }

    // account: required String
    final account = map['account'];
    if (account is! String || account.isEmpty) {
      throw const CacheDecodeException('Missing or empty "account"');
    }

    // resource: required String
    final resource = map['resource'];
    if (resource is! String || resource.isEmpty) {
      throw const CacheDecodeException('Missing or empty "resource"');
    }

    // scope: optional String
    final scopeRaw = map['scope'];
    String? scope;
    if (scopeRaw != null) {
      if (scopeRaw is! String) {
        throw const CacheDecodeException(
          '"scope" must be a string when present',
        );
      }
      scope = scopeRaw.isEmpty ? null : scopeRaw;
    }

    // storedAt: required int (epoch ms)
    final storedAtRaw = map['storedAt'];
    DateTime storedAt;
    if (storedAtRaw is int) {
      if (storedAtRaw < 0) {
        throw CacheDecodeException(
          'Invalid "storedAt": $storedAtRaw (must be >= 0)',
        );
      }
      storedAt = DateTime.fromMillisecondsSinceEpoch(storedAtRaw, isUtc: true);
    } else {
      throw const CacheDecodeException('Missing or non-integer "storedAt"');
    }

    // validatedAt: required int (epoch ms)
    final validatedAtRaw = map['validatedAt'];
    DateTime validatedAt;
    if (validatedAtRaw is int) {
      if (validatedAtRaw < 0) {
        throw CacheDecodeException(
          'Invalid "validatedAt": $validatedAtRaw (must be >= 0)',
        );
      }
      validatedAt = DateTime.fromMillisecondsSinceEpoch(
        validatedAtRaw,
        isUtc: true,
      );
    } else {
      throw const CacheDecodeException('Missing or non-integer "validatedAt"');
    }

    // digest: required String
    final digest = map['digest'];
    if (digest is! String || digest.isEmpty) {
      throw const CacheDecodeException('Missing or empty "digest"');
    }

    // complete: bool (defaults to true only when key is absent)
    final completeRaw = map['complete'];
    bool complete = true;
    if (completeRaw != null) {
      if (completeRaw is! bool) {
        throw const CacheDecodeException(
          '"complete" must be a boolean when present',
        );
      }
      complete = completeRaw;
    }

    // data: required Map
    final dataRaw = map['data'];
    Map<String, Object?> data;
    if (dataRaw is Map) {
      // Ensure string keys
      data = <String, Object?>{};
      for (final entry in dataRaw.entries) {
        if (entry.key is String) {
          data[entry.key as String] = entry.value;
        } else {
          throw const CacheDecodeException('"data" keys must be strings');
        }
      }
    } else {
      throw const CacheDecodeException('Missing or non-map "data"');
    }

    return CacheEnvelope(
      schema: schema,
      account: account,
      resource: resource,
      scope: scope,
      storedAt: storedAt,
      validatedAt: validatedAt,
      digest: digest,
      complete: complete,
      data: data,
    );
  }

  /// Returns a copy with the given fields replaced.
  ///
  /// Only the fields a writer legitimately changes are exposed.
  CacheEnvelope copyWith({
    int? schema,
    String? account,
    String? resource,
    String? scope,
    DateTime? storedAt,
    DateTime? validatedAt,
    String? digest,
    bool? complete,
    Map<String, Object?>? data,
  }) {
    return CacheEnvelope(
      schema: schema ?? this.schema,
      account: account ?? this.account,
      resource: resource ?? this.resource,
      scope: scope ?? this.scope,
      storedAt: storedAt ?? this.storedAt,
      validatedAt: validatedAt ?? this.validatedAt,
      digest: digest ?? this.digest,
      complete: complete ?? this.complete,
      data: data ?? this.data,
    );
  }
}

/// A decoded value together with its envelope metadata.
class CacheRecord<T> {
  const CacheRecord({required this.value, required this.envelope});

  /// The decoded value.
  final T value;

  /// The envelope containing metadata.
  final CacheEnvelope envelope;

  /// When the envelope was written to disk.
  DateTime get storedAt => envelope.storedAt;

  /// When the data was last validated against the server.
  DateTime get validatedAt => envelope.validatedAt;

  /// Age of the validated data from [now] (freshness clock for soft TTL).
  Duration ageFrom(DateTime now) => now.difference(validatedAt);
}

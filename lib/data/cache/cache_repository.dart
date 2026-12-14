/// Account-scoped typed access to the persisted envelope store (plan §2, §6).
///
/// The repository is the only place that turns a model into a persisted
/// envelope and back. It enforces the account binding, validates the envelope
/// shape, applies the structural form guard before writing and treats any
/// decode failure as a cache miss instead of crashing a screen.
library;

import '../logging.dart';
import 'cache_codec.dart';
import 'cache_form_guard.dart';
import 'cache_key.dart';
import 'cache_record.dart';
import 'cache_store.dart';

/// A decoded cache entry plus the envelope metadata that produced it.
class CacheRecord<T> {
  /// Creates a record from a decoded [value] and its [envelope].
  const CacheRecord({required this.value, required this.envelope});

  /// The decoded model.
  final T value;

  /// The persisted metadata.
  final CacheEnvelope envelope;

  /// Resource id that owns the record.
  String get resource => envelope.resource;

  /// Optional scope (e.g. `courseSectionId`).
  String? get scope => envelope.scope;

  /// When the payload was written.
  DateTime get storedAt => envelope.storedAt;

  /// When the payload was last validated against the source.
  DateTime get validatedAt => envelope.validatedAt;

  /// Digest of the canonical projection.
  String get digest => envelope.digest;

  /// Whether the producer declared the payload complete.
  bool get complete => envelope.complete;

  /// Age of the payload at [now].
  Duration age(DateTime now) => now.difference(validatedAt);

  /// Whether the payload is older than [ttl] at [now].
  bool isOlderThan(Duration ttl, DateTime now) => age(now) > ttl;
}

/// Result of a successful repository write.
class CacheWriteResult<T> {
  /// Creates a write result.
  const CacheWriteResult({
    required this.record,
    required this.previousDigest,
    required this.changedInValue,
  });

  /// The newly persisted record.
  final CacheRecord<T> record;

  /// The digest that was stored before this write, or null on a first write.
  final String? previousDigest;

  /// Whether a previous value existed and its digest differed.
  final bool changedInValue;

  /// Whether this is the first write for the key.
  bool get isFirstWrite => previousDigest == null;
}

/// Typed, account-scoped access over a [CacheStore].
class CacheRepository {
  /// Creates a repository bound to [accountKey] through [accountKey].
  ///
  /// [accountKey] is read on every call: it stays null until the canonical
  /// account binding succeeds, so no read can happen before the account is
  /// known, and it changes with the session.
  CacheRepository({
    required CacheStore store,
    required String? Function() accountKey,
    DateTime Function()? clock,
  }) : _store = store, // ignore: prefer_initializing_formals
       _accountKey = accountKey, // ignore: prefer_initializing_formals
       _clock = clock ?? DateTime.now;

  final CacheStore _store;
  final String? Function() _accountKey;
  final DateTime Function() _clock;

  /// The account the repository currently answers for, or null when unbound.
  String? get accountKey => _accountKey();

  /// Reads and decodes [resource] for [scope], or returns null on a miss.
  ///
  /// A record belonging to another account, a different resource/scope, an
  /// incomplete envelope or a payload that fails validation is treated as a
  /// miss. Corrupt data is never surfaced to a screen.
  Future<CacheRecord<T>?> read<T>({
    required String resource,
    required CacheCodec<T> codec,
    String? scope,
    bool requireComplete = true,
  }) async {
    final key = _key(resource, scope);
    if (key == null) return null;
    final envelope = await _safeRead(key);
    if (envelope == null) return null;
    if (envelope.account != key.accountKey ||
        envelope.resource != resource ||
        envelope.scope != scope ||
        (requireComplete && !envelope.complete)) {
      _logMiss(resource, 'binding/shape mismatch');
      return null;
    }
    try {
      final value = codec.decode(envelope.data);
      return CacheRecord<T>(value: value, envelope: envelope);
    } on Object catch (error) {
      _logMiss(resource, 'decode ${error.runtimeType}');
      return null;
    }
  }

  /// Reads every scoped record of [resource] for the current account.
  ///
  /// Used by per-subject resources (grades, attendance), whose key set is the
  /// stored scopes. The returned list is sorted by scope for determinism.
  Future<List<CacheRecord<T>>> readAll<T>({
    required String resource,
    required CacheCodec<T> codec,
    bool requireComplete = true,
  }) async {
    final account = _accountKey();
    if (account == null) return const [];
    late final List<CacheKey> keys;
    try {
      keys = await _store.list(account);
    } on Object catch (error) {
      appLog('cache: list $resource failed (${error.runtimeType})');
      return const [];
    }
    final records = <CacheRecord<T>>[];
    for (final key in keys) {
      if (key.resource != resource || key.accountKey != account) continue;
      final record = await read<T>(
        resource: resource,
        codec: codec,
        scope: key.scopeId,
        requireComplete: requireComplete,
      );
      if (record != null) records.add(record);
    }
    records.sort((a, b) => (a.scope ?? '').compareTo(b.scope ?? ''));
    return records;
  }

  /// Encodes, validates and atomically persists [value].
  ///
  /// Returns null when no account is bound or [scope] cannot form a valid key.
  /// Encoding, form-guard and store failures propagate; callers (the sync
  /// engine) translate them into a `formatError` or `persistenceError` and
  /// never publish a value that was not persisted.
  Future<CacheWriteResult<T>?> write<T>({
    required String resource,
    required CacheCodec<T> codec,
    required T value,
    String? scope,
    bool complete = true,
    bool Function()? mayWrite,
    void Function()? onWriteStarted,
    void Function()? onWriteCompleted,
  }) async {
    final key = _key(resource, scope);
    if (key == null) return null;
    final encoded = codec.encode(value);
    assertNoFormFields(encoded);
    final digest = codec.digest(value);
    final previous = await _safeRead(key);
    if (mayWrite != null && !mayWrite()) return null;
    final now = _clock().toUtc();
    final envelope = CacheEnvelope(
      account: key.accountKey,
      resource: resource,
      scope: scope,
      storedAt: now,
      validatedAt: now,
      digest: digest,
      complete: complete,
      data: encoded,
    );
    onWriteStarted?.call();
    try {
      if (mayWrite != null && !mayWrite()) return null;
      await _store.write(key, envelope, mayWrite: mayWrite);
      // A store may spend time in its platform preflight or serialization
      // queue. Do not publish a successful result if the caller was
      // invalidated while that work was pending.
      if (mayWrite != null && !mayWrite()) return null;
    } finally {
      onWriteCompleted?.call();
    }
    return CacheWriteResult<T>(
      record: CacheRecord<T>(value: value, envelope: envelope),
      previousDigest: previous?.digest,
      changedInValue: previous != null && previous.digest != digest,
    );
  }

  /// Deletes one cached resource/scope, if bound.
  Future<void> delete({required String resource, String? scope}) async {
    final key = _key(resource, scope);
    if (key == null) return;
    await _store.delete(key);
  }

  CacheKey? _key(String resource, String? scope) {
    final account = _accountKey();
    if (account == null) return null;
    try {
      return CacheKey(accountKey: account, resource: resource, scopeId: scope);
    } on ArgumentError catch (_) {
      return null;
    }
  }

  Future<CacheEnvelope?> _safeRead(CacheKey key) async {
    try {
      return await _store.read(key);
    } on Object catch (error) {
      appLog('cache: read ${key.resource} failed (${error.runtimeType})');
      return null;
    }
  }

  void _logMiss(String resource, String reason) {
    appLog('cache: $resource miss ($reason)');
  }
}

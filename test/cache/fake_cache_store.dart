// In-memory CacheStore implementation for contract and sync tests.
//
// Mirrors the style of FakeClassicSource: public inspectable state,
// operation log using key.toString() (never the account key), and
// controllable failure injection.

import 'dart:async';

import 'package:student_portal/data/cache/cache_key.dart';
import 'package:student_portal/data/cache/cache_record.dart';
import 'package:student_portal/data/cache/cache_store.dart';

/// A fake [CacheStore] that keeps everything in memory.
///
/// - [entries] holds the current envelopes, keyed by [CacheKey].
/// - [log] records every operation as a string like `'read <key>'`,
///   `'write <key>'`, `'delete <key>'`, `'list <account>'`,
///   `'purge <account>'`, `'sweep'`.
/// - [failNextWrite] and [failNextRead] inject a single [StateError]
///   on the next corresponding call, then reset automatically.
/// - [seed] and [corrupt] let tests set up initial state or simulate
///   a lost file.
/// - [writeCount] tracks successful writes; [readDelay] can hold a
///   read open for concurrency tests.
class FakeCacheStore implements CacheStore {
  FakeCacheStore();

  /// Current stored envelopes. Public for inspection in tests.
  final Map<CacheKey, CacheEnvelope> entries = {};

  /// Ordered log of operations. Each entry uses `key.toString()` only.
  final List<String> log = [];

  /// If true, the next [write] throws a [StateError] once, then resets.
  bool failNextWrite = false;

  /// If true, the next [read] throws a [StateError] once, then resets.
  bool failNextRead = false;

  /// If true, the next [purgeAccount] throws a [StateError] once, then
  /// resets. The entries are kept, so the test can observe that the records
  /// of the purged account survived.
  bool failNextPurge = false;

  /// Number of successful [write] calls.
  int writeCount = 0;

  /// Optional delay applied in [read] before returning. Useful for
  /// holding a read open in concurrency tests.
  Duration? readDelay;

  /// Optional hook for holding a write before its persistence boundary.
  Future<void> Function()? beforeWrite;

  /// Pre-populates the store with an envelope for [key].
  void seed(CacheKey key, CacheEnvelope envelope) {
    entries[key] = envelope;
  }

  /// Removes [key] so the next [read] misses, simulating a lost file.
  void corrupt(CacheKey key) {
    entries.remove(key);
  }

  @override
  Future<CacheEnvelope?> read(CacheKey key) async {
    log.add('read ${key.toString()}');
    if (failNextRead) {
      failNextRead = false;
      throw StateError('injected read failure');
    }
    if (readDelay != null) {
      await Future.delayed(readDelay!);
    }
    return entries[key];
  }

  @override
  Future<void> write(
    CacheKey key,
    CacheEnvelope envelope, {
    bool Function()? mayWrite,
  }) async {
    log.add('write ${key.toString()}');
    await beforeWrite?.call();
    if (mayWrite != null && !mayWrite()) return;
    if (failNextWrite) {
      failNextWrite = false;
      throw StateError('injected write failure');
    }
    // Account mismatch guard: the envelope's account must match the key's.
    if (envelope.account != key.accountKey) {
      throw ArgumentError('envelope account does not match key account');
    }
    entries[key] = envelope;
    writeCount++;
  }

  @override
  Future<void> delete(CacheKey key) async {
    log.add('delete ${key.toString()}');
    entries.remove(key);
  }

  @override
  Future<List<CacheKey>> list(String accountKey) async {
    log.add('list $accountKey');
    final result =
        entries.keys.where((k) => k.accountKey == accountKey).toList()
          ..sort((a, b) => a.toString().compareTo(b.toString()));
    return result;
  }

  @override
  Future<void> purgeAccount(String accountKey) async {
    log.add('purge $accountKey');
    if (failNextPurge) {
      failNextPurge = false;
      throw StateError('injected purge failure');
    }
    entries.removeWhere((k, _) => k.accountKey == accountKey);
  }

  @override
  Future<bool> hasAnyData() async => entries.isNotEmpty;

  @override
  Future<void> sweep() async {
    log.add('sweep');
    // No-op for the fake store.
  }
}

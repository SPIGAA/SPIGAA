/// Coordinates multi-resource synchronization with single-flight, notices, and
/// freshness tracking (plan §6).
// ignore_for_file: prefer_initializing_formals
library;

import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart';

import '../cache/cache_repository.dart';
import '../logging.dart';
import 'resource_spec.dart' show ResourceSpec;
import 'sync_engine.dart';
import 'sync_notice.dart';
import 'sync_state.dart' show Freshness, SyncActivity, SyncOutcome, SyncState;

/// Result of one [SyncCoordinator.sync] call.
class SyncResult<T> {
  /// Creates a sync result.
  const SyncResult({
    required this.outcome,
    this.value,
    this.changed = false,
    this.firstWrite = false,
    this.error,
    this.consecutiveIncomplete = 0,
  });

  /// The last completed outcome.
  final SyncOutcome outcome;

  /// The freshly fetched value, published only when it was persisted (or when
  /// the source confirmed the value already stored). Null on failures.
  final T? value;

  /// Whether the persisted digest differs from the previous one.
  final bool changed;

  /// Whether this was the first write for the key.
  final bool firstWrite;

  /// The original failure, for callers that must surface it.
  final Object? error;

  /// How many incomplete results arrived in a row.
  final int consecutiveIncomplete;

  /// Whether the attempt counts as a successful validation.
  bool get succeeded =>
      outcome == SyncOutcome.success ||
      outcome == SyncOutcome.unchanged ||
      outcome == SyncOutcome.authoritativeEmpty;

  /// Whether the attempt counts as a failure that should be surfaced.
  bool get failed =>
      outcome == SyncOutcome.offline ||
      outcome == SyncOutcome.sessionExpired ||
      outcome == SyncOutcome.formatError ||
      outcome == SyncOutcome.persistenceError;
}

/// Coordinates synchronization for multiple resources and scopes.
///
/// Manages single-flight deduplication, freshness state, change notices, and
/// the cached value lifecycle on top of [SyncEngine].
///
/// Extends [ChangeNotifier] to notify when notices or state changes occur.
class SyncCoordinator extends ChangeNotifier {
  /// Creates a coordinator.
  ///
  /// [engine] executes individual resource syncs.
  /// [repository] provides cached reads and writes.
  /// [clock] supplies the current time (defaults to [DateTime.now]).
  /// [noticeCoalescing] window within which duplicate `changed`/`succeeded`
  /// notices for the same key are suppressed (default 60 seconds).
  SyncCoordinator({
    required SyncEngine engine,
    required CacheRepository repository,
    DateTime Function()? clock,
    Duration noticeCoalescing = const Duration(seconds: 60),
  }) : _engine = engine,
       _repository = repository,
       _clock = clock ?? DateTime.now,
       _noticeCoalescing = noticeCoalescing;

  final SyncEngine _engine;
  final CacheRepository _repository;
  final DateTime Function() _clock;
  final Duration _noticeCoalescing;

  // State by composite key: resource when scope is null, else resource#scope.
  final Map<String, SyncState> _states = {};

  // In-flight sync operations, keyed by composite key.
  final Map<String, Future<SyncRunResult<Object?>>> _inFlight = {};

  // Notices feed, newest last.
  final List<SyncNotice> _notices = [];

  // Last notice emission time per key for coalescing.
  final Map<String, DateTime> _lastNoticeAt = {};

  // Tracks the last known freshness before a sync started, used for incomplete
  // handling when no cached record existed.

  /// The account key the repository is currently bound to.
  String? get accountKey => _repository.accountKey;

  /// Returns the current [SyncState] for [resource] and [scope].
  ///
  /// Returns a default [SyncState] (unknown, idle, none) for unknown keys.
  SyncState stateFor(String resource, {String? scope}) {
    final key = _makeKey(resource, scope);
    return _states[key] ?? const SyncState();
  }

  /// Unmodifiable snapshot of all notices, newest last.
  List<SyncNotice> get notices => UnmodifiableListView(_notices);

  /// Unmodifiable notices for a specific [resource], newest last.
  List<SyncNotice> noticesFor(String resource) {
    return UnmodifiableListView(_notices.where((n) => n.resource == resource));
  }

  /// Clears all notices.
  void clearNotices() {
    _notices.clear();
    _lastNoticeAt.clear();
    notifyListeners();
  }

  /// Test helper: emits a notice directly without coalescing or sync logic.
  ///
  /// Only available in test environments. Use [emitNoticeForTest] in tests
  /// to simulate notice production without going through the full sync pipeline.
  void emitNoticeForTest(SyncNotice notice) {
    _notices.add(notice);
    if (_notices.length > 50) {
      _notices.removeRange(0, _notices.length - 50);
    }
    notifyListeners();
  }

  /// Test helper: sets state for a resource directly.
  ///
  /// Only available in test environments. Use [setStateForTest] in tests
  /// to simulate state changes without going through the full sync pipeline.
  void setStateForTest(String resource, {String? scope, SyncState? state}) {
    final key = _makeKey(resource, scope);
    _states[key] = state ?? const SyncState();
    notifyListeners();
  }

  /// Resets all coordinator state.
  ///
  /// Clears states, notices, coalescing timestamps, and in-flight entries.
  /// Does not cancel in-flight work.
  void reset() {
    _states.clear();
    _notices.clear();
    _lastNoticeAt.clear();
    _inFlight.clear();
    notifyListeners();
  }

  /// Reads a cached record for [spec] and [scope], updating freshness state.
  ///
  /// Does not change activity or lastOutcome.
  Future<CacheRecord<T>?> readCached<T>(
    ResourceSpec<T> spec, {
    String? scope,
  }) async {
    final key = _makeKey(spec.id, scope);
    final record = await _repository.read<T>(
      resource: spec.id,
      codec: spec.codec,
      scope: scope,
    );
    if (record != null) {
      final freshness = _computeFreshness(record, spec);
      final current = _states[key] ?? const SyncState();
      _states[key] = current.copyWith(
        freshness: freshness,
        lastSuccessAt: record.validatedAt,
      );
      notifyListeners();
    }
    return record;
  }

  /// Reads all cached records for [spec] without updating state.
  Future<List<CacheRecord<T>>> readAllCached<T>(ResourceSpec<T> spec) {
    return _repository.readAll<T>(resource: spec.id, codec: spec.codec);
  }

  /// Whether a refresh is needed for [spec] given [record].
  ///
  /// Returns true when [record] is null, incomplete, or older than softTtl.
  bool needsRefresh<T>(ResourceSpec<T> spec, CacheRecord<T>? record) {
    if (record == null) return true;
    if (!record.complete) return true;
    final now = _clock();
    return record.age(now) > spec.softTtl;
  }

  /// Synchronizes [spec] for [scope], fetching via [fetch].
  ///
  /// Single-flight: concurrent non-forced calls for the same key join one
  /// engine run. A forced call starts a new run even if one is in flight.
  Future<SyncResult<T>> sync<T>({
    required ResourceSpec<T> spec,
    String? scope,
    required Future<T> Function() fetch,
    bool force = false,
    bool Function()? isStale,
  }) async {
    final key = _makeKey(spec.id, scope);
    final scopeTag = scopeTagFor(scope);

    // Check for existing in-flight operation
    final existingFuture = _inFlight[key];
    if (existingFuture != null && !force) {
      // Join the existing run
      final result = await existingFuture;
      return _mapEngineResult<T>(spec, scope, scopeTag, result);
    }

    // Start a new run (or replace if forced)
    final completer = Completer<SyncRunResult<Object?>>();
    final newFuture = completer.future;
    _inFlight[key] = newFuture;

    // Capture pre-run state BEFORE any state mutation (to avoid a cache read
    // on the very first sync for a resource, which is expected to miss).
    final preRunState = _states[key];

    // Update activity to queued; the started notice is emitted from the
    // fetch wrapper so a run cancelled before fetching stays silent.
    _setActivity(key, SyncActivity.queued);

    final preRunRecord = preRunState != null
        ? await _readRawRecord<T>(spec, scope)
        : null;

    var fetchStarted = false;
    Future<T> trackedFetch() {
      if (!fetchStarted) {
        fetchStarted = true;
        _emitNotice(
          SyncNotice(
            kind: SyncNoticeKind.started,
            resource: spec.id,
            at: _clock(),
            scopeTag: scopeTag.isEmpty ? null : scopeTag,
          ),
        );
      }
      return fetch();
    }

    try {
      // Update to syncing before calling engine
      _setActivity(key, SyncActivity.syncing);
      appLog('sync: ${spec.id} calling engine.run');

      final result = await _engine.run<T>(
        spec: spec,
        scope: scope,
        fetch: trackedFetch,
        isStale: isStale,
      );

      // Remove our entry only if it's still ours (identity check)
      if (identical(_inFlight[key], newFuture)) {
        _inFlight.remove(key);
      }
      if (!completer.isCompleted) completer.complete(result);

      return _finalizeRun(spec, scope, scopeTag, result, preRunRecord);
    } catch (error) {
      // Remove our entry only if it's still ours
      if (identical(_inFlight[key], newFuture)) {
        _inFlight.remove(key);
      }
      final failed = SyncRunResult<T>(
        outcome: SyncOutcome.offline,
        error: error,
      );
      if (!completer.isCompleted) completer.complete(failed);
      // Should not happen: engine.run catches all errors, but be defensive
      appLog('sync: ${spec.id} unexpected error (${error.runtimeType})');
      return _finalizeRun(spec, scope, scopeTag, failed, preRunRecord);
    }
  }

  /// Persists a value produced outside a single-resource fetch.
  ///
  /// On success, updates state freshness to fresh, sets lastSuccessAt to the
  /// record's validatedAt, records the successful outcome (`success` for a
  /// first or changed write, `unchanged` when the stored digest is the same),
  /// and clears the scope's incomplete streak: a persisted value is a
  /// successful validation, so it ends any run of incomplete results.
  /// Emits a changed notice if the value differs from the stored digest, else
  /// a succeeded notice if not first write and notifyOnChange. Returns the
  /// write result. Catches all errors, logs them, and returns null. Never
  /// throws.
  ///
  /// A rejected or failed persistence leaves the state untouched: the streak,
  /// the last outcome and the last success keep their previous values.
  Future<CacheWriteResult<T>?> record<T>({
    required ResourceSpec<T> spec,
    required T value,
    String? scope,
  }) async {
    final key = _makeKey(spec.id, scope);
    final scopeTag = scopeTagFor(scope);

    if (!spec.isValueComplete(value)) {
      appLog('sync: ${spec.id} record rejected an incomplete value');
      recordIncomplete(spec: spec, scope: scope);
      return null;
    }

    try {
      final writeResult = await _engine.record<T>(
        spec: spec,
        value: value,
        scope: scope,
      );

      if (writeResult != null) {
        final record = writeResult.record;
        // A persisted value is a successful validation for this scope: it ends
        // the incomplete streak and becomes the last completed outcome.
        final outcome = writeResult.isFirstWrite || writeResult.changedInValue
            ? SyncOutcome.success
            : SyncOutcome.unchanged;
        _states[key] = (_states[key] ?? const SyncState()).copyWith(
          freshness: Freshness.fresh,
          lastOutcome: outcome,
          lastSuccessAt: record.validatedAt,
          consecutiveIncomplete: 0,
        );

        // Emit notice if appropriate
        if (writeResult.changedInValue && spec.notifyOnChange) {
          _emitNotice(
            SyncNotice(
              kind: SyncNoticeKind.changed,
              resource: spec.id,
              at: _clock(),
              scopeTag: scopeTag.isEmpty ? null : scopeTag,
            ),
          );
        } else if (!writeResult.isFirstWrite && spec.notifyOnChange) {
          _emitNotice(
            SyncNotice(
              kind: SyncNoticeKind.succeeded,
              resource: spec.id,
              at: _clock(),
              scopeTag: scopeTag.isEmpty ? null : scopeTag,
            ),
          );
        }

        return writeResult;
      }
      return null;
    } on Object catch (error) {
      appLog('sync: ${spec.id} record failed (${error.runtimeType})');
      return null;
    }
  }

  // ────────────────────────────────────────────────────────────────────────
  // Private helpers

  /// Records an incomplete read for a resource (or one scope).
  ///
  /// Never writes the cache. Marks the last outcome `incomplete`, keeps
  /// `lastSuccessAt`, and after three consecutive incompletes emits a visible
  /// `failed` notice so silent staleness cannot persist.
  void recordIncomplete<T>({required ResourceSpec<T> spec, String? scope}) {
    final key = _makeKey(spec.id, scope);
    final scopeTag = scopeTagFor(scope);
    final current = _states[key] ?? const SyncState();
    final count = current.consecutiveIncomplete + 1;
    _states[key] = current.copyWith(
      freshness: current.lastSuccessAt == null
          ? Freshness.unknown
          : Freshness.stale,
      activity: SyncActivity.idle,
      lastOutcome: SyncOutcome.incomplete,
      consecutiveIncomplete: count,
    );
    notifyListeners();
    if (count >= 3) {
      _emitNotice(
        SyncNotice(
          kind: SyncNoticeKind.failed,
          resource: spec.id,
          at: _clock(),
          scopeTag: scopeTag.isEmpty ? null : scopeTag,
        ),
      );
    }
  }

  /// Builds the composite key: resource when scope is null, else resource#scope.
  String _makeKey(String resource, String? scope) {
    if (scope == null || scope.isEmpty) return resource;
    return '$resource#$scope';
  }

  /// Updates activity for a key.
  void _setActivity(String key, SyncActivity activity) {
    final current = _states[key] ?? const SyncState();
    _states[key] = current.copyWith(activity: activity);
    notifyListeners();
  }

  /// Emits a notice with coalescing for changed/succeeded.
  void _emitNotice(SyncNotice notice) {
    // Coalesce changed and succeeded per key within noticeCoalescing window
    if (notice.kind == SyncNoticeKind.changed ||
        notice.kind == SyncNoticeKind.succeeded) {
      final noticeKey = '${notice.resource}#${notice.scopeTag ?? ''}';
      final lastAt = _lastNoticeAt[noticeKey];
      if (lastAt != null) {
        final now = _clock();
        if (now.difference(lastAt) < _noticeCoalescing) {
          return; // Skip this notice
        }
      }
      _lastNoticeAt[noticeKey] = _clock();
    }

    _notices.add(notice);
    // Keep at most 50 notices
    if (_notices.length > 50) {
      _notices.removeRange(0, _notices.length - 50);
    }
    notifyListeners();
  }

  /// Reads the raw cached record for a key without mutating state.
  Future<CacheRecord<T>?> _readRawRecord<T>(
    ResourceSpec<T> spec,
    String? scope,
  ) async {
    try {
      return await _repository.read<T>(
        resource: spec.id,
        codec: spec.codec,
        scope: scope,
        requireComplete: false,
      );
    } catch (_) {
      return null;
    }
  }

  /// Computes freshness from a record and spec.
  Freshness _computeFreshness<T>(CacheRecord<T> record, ResourceSpec<T> spec) {
    final now = _clock();
    final age = record.age(now);
    if (age > spec.maxTrustedAge) return Freshness.unverified;
    if (age > spec.softTtl) return Freshness.stale;
    return Freshness.fresh;
  }

  /// Maps an engine SyncRunResult to a public SyncResult.
  SyncResult<T> _mapEngineResult<T>(
    ResourceSpec<T> spec,
    String? scope,
    String scopeTag,
    SyncRunResult<Object?> result,
  ) {
    return SyncResult<T>(
      outcome: result.outcome,
      value: result.value as T?,
      changed: result.changed,
      firstWrite: result.firstWrite,
      error: result.error,
      consecutiveIncomplete:
          _states[_makeKey(spec.id, scope)]?.consecutiveIncomplete ?? 0,
    );
  }

  /// Finalizes a run: updates state, emits notices, returns public result.
  SyncResult<T> _finalizeRun<T>(
    ResourceSpec<T> spec,
    String? scope,
    String scopeTag,
    SyncRunResult<Object?> result,
    CacheRecord<T>? preRunRecord,
  ) {
    final key = _makeKey(spec.id, scope);
    final current = _states[key] ?? const SyncState();

    // Determine freshness after run
    Freshness newFreshness;
    if (result.succeeded) {
      newFreshness = Freshness.fresh;
    } else if (result.outcome == SyncOutcome.incomplete) {
      // An incomplete result never refreshes the cache: the retained value is
      // kept, but it must not keep claiming to be fresh (plan §6.3). With no
      // cached record there is nothing usable, so the scope stays unknown.
      newFreshness = preRunRecord != null ? Freshness.stale : Freshness.unknown;
    } else {
      // Any failure: never claim freshness that was not validated now. If the
      // retained cache aged past its soft TTL, report it as stale.
      final aged = preRunRecord != null
          ? _computeFreshness(preRunRecord, spec)
          : current.freshness;
      newFreshness = aged == Freshness.fresh ? current.freshness : aged;
    }

    // Determine lastSuccessAt
    DateTime? newLastSuccessAt = current.lastSuccessAt;
    if (result.succeeded && result.validatedAt != null) {
      newLastSuccessAt = result.validatedAt;
    }

    // Determine consecutiveIncomplete
    int newConsecutiveIncomplete = current.consecutiveIncomplete;
    if (result.outcome == SyncOutcome.incomplete) {
      newConsecutiveIncomplete = current.consecutiveIncomplete + 1;
    } else if (result.succeeded) {
      newConsecutiveIncomplete = 0;
    }
    // Other outcomes: keep current count

    // Update state
    _states[key] = current.copyWith(
      freshness: newFreshness,
      activity: SyncActivity.idle,
      lastOutcome: result.outcome,
      lastSuccessAt: newLastSuccessAt,
      consecutiveIncomplete: newConsecutiveIncomplete,
    );
    notifyListeners();

    // Emit notices after completion
    if (result.outcome == SyncOutcome.cancelled) {
      // No notice for cancelled
    } else if (result.changed && spec.notifyOnChange) {
      if (!result.firstWrite) {
        _emitNotice(
          SyncNotice(
            kind: SyncNoticeKind.changed,
            resource: spec.id,
            at: _clock(),
            scopeTag: scopeTag.isEmpty ? null : scopeTag,
          ),
        );
      }
      // First write: suppress changed notice
    } else if (result.succeeded &&
        !result.changed &&
        !result.firstWrite &&
        spec.notifyOnChange) {
      _emitNotice(
        SyncNotice(
          kind: SyncNoticeKind.succeeded,
          resource: spec.id,
          at: _clock(),
          scopeTag: scopeTag.isEmpty ? null : scopeTag,
        ),
      );
    } else if (result.outcome == SyncOutcome.incomplete) {
      if (newConsecutiveIncomplete >= 3) {
        _emitNotice(
          SyncNotice(
            kind: SyncNoticeKind.failed,
            resource: spec.id,
            at: _clock(),
            scopeTag: scopeTag.isEmpty ? null : scopeTag,
          ),
        );
      }
      // Otherwise no notice until 3 consecutive incomplete
    } else if (result.outcome == SyncOutcome.offline ||
        result.outcome == SyncOutcome.sessionExpired ||
        result.outcome == SyncOutcome.formatError ||
        result.outcome == SyncOutcome.persistenceError) {
      // Failure: check if we have a usable cached value
      if (current.hasUsableValue) {
        _emitNotice(
          SyncNotice(
            kind: SyncNoticeKind.staleOffline,
            resource: spec.id,
            at: _clock(),
            scopeTag: scopeTag.isEmpty ? null : scopeTag,
          ),
        );
      } else {
        _emitNotice(
          SyncNotice(
            kind: SyncNoticeKind.failed,
            resource: spec.id,
            at: _clock(),
            scopeTag: scopeTag.isEmpty ? null : scopeTag,
          ),
        );
      }
    }

    return SyncResult<T>(
      outcome: result.outcome,
      value: result.value as T?,
      changed: result.changed,
      firstWrite: result.firstWrite,
      error: result.error,
      consecutiveIncomplete: newConsecutiveIncomplete,
    );
  }
}

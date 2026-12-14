/// One resource synchronization: fetch → guard → validate → compare → persist.
///
/// The engine is fetch-free: the caller supplies the closure that talks to the
/// right transport (HTTP API or the queued SIGAA operation). This keeps the
/// coordinator from becoming a second transport queue (plan §6.2).
library;

import 'dart:async';

import 'package:http/http.dart' as http;

import '../auth_failures.dart';
import '../cache/cache_codec.dart';
import '../cache/cache_form_guard.dart';
import '../cache/cache_record.dart';
import '../cache/cache_repository.dart';
import '../classic/classic.dart';
import '../logging.dart';
import 'classic_operation_queue.dart';
import 'resource_spec.dart';
import 'sync_state.dart';

/// Result of one engine run.
class SyncRunResult<T> {
  /// Creates a run result. Exactly one of [value] and [error] is usually set.
  const SyncRunResult({
    required this.outcome,
    this.value,
    this.digest,
    this.validatedAt,
    this.changed = false,
    this.firstWrite = false,
    this.error,
  });

  /// The last completed outcome.
  final SyncOutcome outcome;

  /// The freshly fetched value, published only when it was persisted (or when
  /// the source confirmed the value already stored). Null on failures.
  final T? value;

  /// Digest of the persisted value.
  final String? digest;

  /// When the source validated the value.
  final DateTime? validatedAt;

  /// Whether the persisted digest differs from the previous one.
  final bool changed;

  /// Whether this was the first write for the key.
  final bool firstWrite;

  /// The original failure, for callers that must surface it.
  final Object? error;

  /// Whether a value can be published.
  bool get hasValue => value != null;

  /// Whether the attempt counts as a successful validation.
  bool get succeeded =>
      outcome == SyncOutcome.success ||
      outcome == SyncOutcome.unchanged ||
      outcome == SyncOutcome.authoritativeEmpty;
}

/// Executes a single resource sync against a [CacheRepository].
class SyncEngine {
  /// Creates an engine over [repository].
  SyncEngine({required this.repository});

  final CacheRepository repository;

  /// Fetches [spec] via [fetch], validates it and persists it atomically.
  ///
  /// [isStale] is the cooperative cancellation probe used by the operation
  /// queue. It is checked before the fetch and again before publishing, so a
  /// superseded operation can never write or be published.
  Future<SyncRunResult<T>> run<T>({
    required ResourceSpec<T> spec,
    String? scope,
    required Future<T> Function() fetch,
    bool Function()? isStale,
    bool Function()? mayWrite,
    void Function()? onWriteStarted,
    void Function()? onWriteCompleted,
  }) async {
    final accountAtStart = repository.accountKey;
    if (accountAtStart == null) {
      return const SyncRunResult(outcome: SyncOutcome.cancelled);
    }
    if (isStale?.call() ?? false) {
      return const SyncRunResult(outcome: SyncOutcome.cancelled);
    }

    final T value;
    try {
      value = await fetch();
    } on Object catch (error) {
      appLog('sync: ${spec.id} fetch failed (${error.runtimeType})');
      return SyncRunResult<T>(outcome: classifySyncError(error), error: error);
    }

    // Account changes and supersession both invalidate the result before it
    // can touch the store or the screen.
    if (repository.accountKey != accountAtStart) {
      return const SyncRunResult(outcome: SyncOutcome.cancelled);
    }
    if (isStale?.call() ?? false) {
      return const SyncRunResult(outcome: SyncOutcome.cancelled);
    }

    if (!spec.isValueComplete(value)) {
      appLog('sync: ${spec.id} incomplete; keeping the previous value');
      return SyncRunResult<T>(
        outcome: SyncOutcome.incomplete,
        error: const _IncompleteResult(),
      );
    }

    final CacheWriteResult<T>? written;
    try {
      written = await repository.write<T>(
        resource: spec.id,
        codec: spec.codec,
        value: value,
        scope: scope,
        complete: true,
        mayWrite: mayWrite,
        onWriteStarted: onWriteStarted,
        onWriteCompleted: onWriteCompleted,
      );
    } on CacheCodecException catch (error) {
      appLog('sync: ${spec.id} codec rejected the value');
      return SyncRunResult<T>(outcome: SyncOutcome.formatError, error: error);
    } on CacheFormLeakException catch (error) {
      appLog('sync: ${spec.id} payload contained a JSF form');
      return SyncRunResult<T>(outcome: SyncOutcome.formatError, error: error);
    } on CacheDecodeException catch (error) {
      appLog('sync: ${spec.id} stored payload could not be decoded');
      return SyncRunResult<T>(outcome: SyncOutcome.formatError, error: error);
    } on Object catch (error) {
      appLog('sync: ${spec.id} persist failed (${error.runtimeType})');
      return SyncRunResult<T>(
        outcome: SyncOutcome.persistenceError,
        error: error,
      );
    }

    if (written == null) {
      // No account is bound (or the scope was invalid); nothing was written.
      return const SyncRunResult(outcome: SyncOutcome.cancelled);
    }

    final empty = _isEmpty(value);
    final outcome = written.isFirstWrite
        ? (empty ? SyncOutcome.authoritativeEmpty : SyncOutcome.success)
        : (written.changedInValue
              ? (empty ? SyncOutcome.authoritativeEmpty : SyncOutcome.success)
              : SyncOutcome.unchanged);
    return SyncRunResult<T>(
      outcome: outcome,
      value: value,
      digest: written.record.digest,
      validatedAt: written.record.validatedAt,
      changed: written.changedInValue,
      firstWrite: written.isFirstWrite,
    );
  }

  /// Persists a value that was produced outside a single-resource fetch (the
  /// per-subject grades and attendance batches).
  Future<CacheWriteResult<T>?> record<T>({
    required ResourceSpec<T> spec,
    required T value,
    String? scope,
    bool Function()? mayWrite,
    void Function()? onWriteStarted,
    void Function()? onWriteCompleted,
  }) {
    if (!spec.isValueComplete(value)) {
      appLog('sync: ${spec.id} record rejected an incomplete value');
      return Future<CacheWriteResult<T>?>.value();
    }
    return repository.write<T>(
      resource: spec.id,
      codec: spec.codec,
      value: value,
      scope: scope,
      mayWrite: mayWrite,
      onWriteStarted: onWriteStarted,
      onWriteCompleted: onWriteCompleted,
    );
  }
}

class _IncompleteResult implements Exception {
  const _IncompleteResult();
}

bool _isEmpty(Object? value) {
  if (value is Iterable<Object?>) return value.isEmpty;
  if (value is Map<Object?, Object?>) return value.isEmpty;
  return false;
}

/// Maps a transport/parse failure to the public [SyncOutcome] axis.
SyncOutcome classifySyncError(Object error) {
  if (error is ClassicOperationRejected || error is ClassicOperationUnhealthy) {
    return SyncOutcome.cancelled;
  }
  if (error is ClassicNeedsRelinkException) {
    return SyncOutcome.sessionExpired;
  }
  if (error is AuthException) {
    return switch (error.kind) {
      AuthFailure.session ||
      AuthFailure.sessionExpired => SyncOutcome.sessionExpired,
      _ => SyncOutcome.offline,
    };
  }
  if (error is ClassicIncompleteException) {
    return SyncOutcome.incomplete;
  }
  if (error is ClassicFormatException) {
    return SyncOutcome.formatError;
  }
  if (error is CacheCodecException ||
      error is CacheDecodeException ||
      error is CacheFormLeakException) {
    return SyncOutcome.formatError;
  }
  if (error is TimeoutException || error is http.ClientException) {
    return SyncOutcome.offline;
  }
  return SyncOutcome.offline;
}

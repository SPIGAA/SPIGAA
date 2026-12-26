/// Persistent, versioned JSON cache for classic-SIGAA academic data.
///
/// Layout under [rootDirectory] (the app-support `spigaa_classic_cache/v1`
/// directory):
///   `accounts/<sha256(account)>/snapshot.json`
///   `accounts/<sha256(account)>/snapshot.json.bak`
///   `accounts/<sha256(account)>/snapshot.json.corrupt`
///   `accounts/<sha256(account)>/lock`
///   `classic-operation.lock`
///
/// Every read-modify-write re-reads the latest snapshot under the account lock
/// before merging, so partial updates never clobber newer data from another
/// isolate or process.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:spigaa/data/cache/cache_file_lock.dart';
import 'package:spigaa/data/cache/classic_cache_schema.dart';

class ClassicCacheSnapshot {
  const ClassicCacheSnapshot({
    required this.schemaVersion,
    required this.accountScope,
    required this.revision,
    required this.savedAt,
    required this.entries,
    required this.recentChanges,
  });

  factory ClassicCacheSnapshot.empty(String accountScope) => ClassicCacheSnapshot(
    schemaVersion: classicCacheSchemaVersion,
    accountScope: accountScope,
    revision: 0,
    savedAt: DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
    entries: const {},
    recentChanges: const [],
  );

  final int schemaVersion;
  final String accountScope;
  final int revision;
  final DateTime savedAt;
  final Map<String, ClassicCacheEntry> entries;
  final List<ClassicCacheChange> recentChanges;

  ClassicCacheEntry? entry(String resourceKey) => entries[resourceKey];

  Map<String, dynamic>? dataFor(String resourceKey) => entries[resourceKey]?.data;

  Map<String, dynamic> toJson() => {
    'schemaVersion': schemaVersion,
    'accountScope': accountScope,
    'revision': revision,
    'savedAt': savedAt.toUtc().toIso8601String(),
    'entries': {
      for (final entry in entries.values) entry.resourceKey: entry.toJson(),
    },
    'recentChanges': [for (final change in recentChanges) change.toJson()],
  };

  static ClassicCacheSnapshot? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final version = raw['schemaVersion'];
    final scope = raw['accountScope'];
    final revision = raw['revision'];
    final savedAtRaw = raw['savedAt'];
    if (version is! int || scope is! String || scope.isEmpty || revision is! int || revision < 0) {
      return null;
    }
    if (savedAtRaw is! String) return null;
    final savedAt = DateTime.tryParse(savedAtRaw);
    if (savedAt == null) return null;

    final entriesRaw = raw['entries'];
    if (entriesRaw is! Map) return null;
    final entries = <String, ClassicCacheEntry>{};
    for (final item in entriesRaw.entries) {
      if (item.key is! String) return null;
      final entry = ClassicCacheEntry.fromJson(item.value);
      if (entry == null || entry.resourceKey != item.key) return null;
      entries[entry.resourceKey] = entry;
    }

    final changesRaw = raw['recentChanges'];
    if (changesRaw is! List) return null;
    final changes = <ClassicCacheChange>[];
    for (final value in changesRaw) {
      final change = ClassicCacheChange.fromJson(value);
      if (change == null) return null;
      changes.add(change);
    }

    return ClassicCacheSnapshot(
      schemaVersion: version,
      accountScope: scope,
      revision: revision,
      savedAt: savedAt,
      entries: entries,
      recentChanges: changes,
    );
  }
}

class ClassicCacheUpdate {
  const ClassicCacheUpdate({
    required this.entries,
    this.changeDescriptions = const {},
  });

  /// Full replacement entry map for the account snapshot. Callers must base it
  /// on the `current` snapshot passed to the mutation so unrelated resources
  /// are preserved.
  final Map<String, ClassicCacheEntry> entries;

  /// Human-readable description per resource key used when its data changed.
  final Map<String, String> changeDescriptions;
}

class ClassicCacheWriteResult {
  const ClassicCacheWriteResult({
    required this.snapshot,
    required this.changed,
    required this.changes,
  });

  final ClassicCacheSnapshot snapshot;

  /// Whether anything was written to disk.
  final bool changed;

  /// Meaningful data changes detected in this update.
  final List<ClassicCacheChange> changes;
}

class CacheDeletionException implements Exception {
  const CacheDeletionException(
    this.scope,
    this.remainingPaths, {
    this.cause,
  });

  final String scope;
  final List<String> remainingPaths;

  /// Original deletion/enumeration failure, when one occurred.
  final Object? cause;

  @override
  String toString() =>
      'CacheDeletionException(scope=$scope, remaining=${remainingPaths.length}'
      '${cause == null ? '' : ', cause=${cause.runtimeType}'})';
}

/// Marks cache paths as excluded from platform backups (iOS implementation).
typedef ClassicCacheBackupExcluder = Future<void> Function(Iterable<String> paths);

class ClassicAcademicCache {
  ClassicAcademicCache({
    required this.rootDirectory,
    DateTime Function()? clock,
    this.beforeAtomicRenameForTesting,
    this.excludePathsFromBackup,
  }) : _clock = clock ?? DateTime.now;

  /// Root directory (`<app-support>/spigaa_classic_cache/v1`).
  final Directory rootDirectory;
  final DateTime Function() _clock;

  /// Test seam to simulate a crash between temp write and rename.
  Future<void> Function()? beforeAtomicRenameForTesting;

  /// Optional platform hook that excludes directories and files from device
  /// backups (for example iOS `isExcludedFromBackup`). Errors propagate so
  /// the cache never silently persists data that would be backed up.
  ClassicCacheBackupExcluder? excludePathsFromBackup;

  static const String accountsDirName = 'accounts';
  static const String snapshotFileName = 'snapshot.json';
  static const String operationLockFileName = 'classic-operation.lock';
  static const int maxRecentChanges = 20;

  static int _tempSequence = 0;

  final Map<String, Future<void>> _localQueues = {};

  Directory accountDirectory(String scope) =>
      Directory('${rootDirectory.path}/$accountsDirName/$scope');

  File snapshotFile(String scope) => File('${accountDirectory(scope).path}/$snapshotFileName');
  File backupFile(String scope) => File('${snapshotFile(scope).path}.bak');
  File corruptFile(String scope) => File('${snapshotFile(scope).path}.corrupt');
  File accountLockFile(String scope) => File('${accountDirectory(scope).path}/lock');
  File operationLockFile() => File('${rootDirectory.path}/$operationLockFileName');

  String get _accountsDirectoryPath => '${rootDirectory.path}/$accountsDirName';

  Future<void> _excludePaths(Iterable<String> paths) async {
    final excluder = excludePathsFromBackup;
    if (excluder == null) return;
    final existing = <String>[];
    for (final path in paths) {
      final type = await FileSystemEntity.type(path, followLinks: false);
      if (type != FileSystemEntityType.notFound) existing.add(path);
    }
    if (existing.isEmpty) return;
    await excluder(existing);
  }

  Future<void> _excludeCacheRoot() async {
    await _excludePaths([rootDirectory.path, _accountsDirectoryPath]);
  }

  Future<void> _excludeAccountDirectory(Directory dir) async {
    await _excludePaths([rootDirectory.path, _accountsDirectoryPath, dir.path]);
  }

  Future<void> _excludeAccountContents(String scope) async {
    if (excludePathsFromBackup == null) return;
    final dir = accountDirectory(scope);
    final paths = <String>[rootDirectory.path, _accountsDirectoryPath, dir.path];
    if (await dir.exists()) {
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is File) paths.add(entity.path);
      }
    }
    await _excludePaths(paths);
  }

  /// Reads the snapshot for [scope], recovering from a corrupt primary via the
  /// backup. Never throws on corrupt/incompatible data: returns an empty
  /// snapshot instead (explicit invalidation).
  Future<ClassicCacheSnapshot> read(String scope) {
    return _serialize(scope, () async {
      final lock = accountLockFile(scope);
      await lock.parent.create(recursive: true);
      await _excludeAccountDirectory(lock.parent);
      return CacheFileLock.exclusive(lock, () async {
        await _excludeAccountContents(scope);
        return _readUnlocked(scope);
      });
    });
  }

  /// Synchronous-capable read used by the serializer; must run under the
  /// account lock.
  Future<ClassicCacheSnapshot> _readUnlocked(String scope) async {
    final primary = snapshotFile(scope);
    final parsedPrimary = await _parseSnapshotFile(primary, expectedScope: scope);
    if (parsedPrimary != null) return parsedPrimary;

    // A missing or corrupt primary is recoverable from a valid backup. Do not
    // return an empty snapshot merely because the primary pathname disappeared.
    final backup = backupFile(scope);
    final parsedBackup = await _parseSnapshotFile(backup, expectedScope: scope);
    if (parsedBackup != null) {
      await _quarantinePrimary(scope);
      await _writeAtomic(scope, parsedBackup);
      return parsedBackup;
    }

    await _quarantinePrimary(scope);
    return ClassicCacheSnapshot.empty(scope);
  }

  Future<ClassicCacheSnapshot?> _parseSnapshotFile(
    File file, {
    String? expectedScope,
  }) async {
    try {
      if (!await file.exists()) return null;
      final raw = await file.readAsString();
      if (raw.trim().isEmpty) return null;
      final snapshot = ClassicCacheSnapshot.fromJson(jsonDecode(raw));
      if (snapshot == null) return null;
      if (snapshot.schemaVersion != classicCacheSchemaVersion) return null;
      if (expectedScope != null && snapshot.accountScope != expectedScope) return null;
      return snapshot;
    } on FormatException {
      return null;
    } on FileSystemException {
      return null;
    } on Object {
      // Wrong JSON metadata types must be classified as corruption, not as a
      // partially populated snapshot. The caller can then try its backup.
      return null;
    }
  }

  Future<void> _quarantinePrimary(String scope) async {
    final primary = snapshotFile(scope);
    try {
      if (await primary.exists()) {
        await primary.rename(corruptFile(scope).path);
        await _excludePaths([corruptFile(scope).path]);
      }
    } on FileSystemException {
      try {
        await primary.delete();
      } on FileSystemException {
        // Nothing more we can safely do.
      }
    }
  }

  /// Applies [mutation] to the latest snapshot under locks.
  ///
  /// The mutation receives a freshly re-read snapshot so it can merge partial
  /// updates without losing unrelated resources. Resulting data that is
  /// unchanged does not create a change notification.
  ///
  /// `mutate` does not itself verify the origin of the returned entries: it
  /// persists whatever map the callback supplies. Provenance is enforced in
  /// the checked producer paths, which set [classicCacheSource] explicitly,
  /// and on read by [ClassicCacheEntry.fromJson] (non-classic sources are
  /// rejected as corruption).
  Future<ClassicCacheWriteResult> mutate(
    String scope,
    FutureOr<ClassicCacheUpdate> Function(ClassicCacheSnapshot current) mutation, {
    FutureOr<bool> Function(ClassicCacheSnapshot latest)? precondition,
  }) {
    return _serialize(scope, () async {
      final lock = accountLockFile(scope);
      await lock.parent.create(recursive: true);
      await _excludeAccountDirectory(lock.parent);
      return CacheFileLock.exclusive(lock, () async {
        await _excludeAccountContents(scope);
        final current = await _readUnlocked(scope);
        if (precondition != null && !await precondition(current)) {
          return ClassicCacheWriteResult(
            snapshot: current,
            changed: false,
            changes: const [],
          );
        }
        final update = await mutation(current);
        final now = _clock().toUtc();
        final changes = <ClassicCacheChange>[];
        for (final entry in update.entries.values) {
          final previous = current.entries[entry.resourceKey];
          if (_dataChanged(previous?.data, entry.data)) {
            final description = update.changeDescriptions[entry.resourceKey];
            if (description != null && description.isNotEmpty) {
              changes.add(
                ClassicCacheChange(
                  resourceKey: entry.resourceKey,
                  detectedAt: now,
                  description: description,
                ),
              );
            }
          }
        }
        final mergedChanges = [
          ...current.recentChanges,
          ...changes,
        ];
        final trimmed = mergedChanges.length > maxRecentChanges
            ? mergedChanges.sublist(mergedChanges.length - maxRecentChanges)
            : mergedChanges;
        final next = ClassicCacheSnapshot(
          schemaVersion: classicCacheSchemaVersion,
          accountScope: scope,
          revision: current.revision + 1,
          savedAt: now,
          entries: Map<String, ClassicCacheEntry>.unmodifiable(update.entries),
          recentChanges: List<ClassicCacheChange>.unmodifiable(trimmed),
        );
        await _writeSnapshot(scope, next);
        return ClassicCacheWriteResult(
          snapshot: next,
          changed: true,
          changes: changes,
        );
      });
    });
  }

  bool _dataChanged(Object? before, Object? after) {
    if (before == null && after == null) return false;
    try {
      return jsonEncode(before) != jsonEncode(after);
    } catch (_) {
      return true;
    }
  }

  Future<void> _writeSnapshot(String scope, ClassicCacheSnapshot snapshot) async {
    final primary = snapshotFile(scope);
    // Keep the previous good primary as the recovery backup.
    try {
      if (await primary.exists()) {
        final valid = await _parseSnapshotFile(primary);
        if (valid != null && valid.schemaVersion == classicCacheSchemaVersion) {
          final backupTmp = File(
            '${backupFile(scope).path}.tmp.$pid.${_tempSequence++}',
          );
          try {
            await backupTmp.writeAsString(await primary.readAsString(), flush: true);
            await _excludePaths([backupTmp.path]);
            await backupTmp.rename(backupFile(scope).path);
            await _excludePaths([backupFile(scope).path]);
          } catch (error) {
            // A failed backup refresh must not block the primary write; drop
            // the leftover temp artifact so it cannot accumulate. Backup
            // exclusion failures are not swallowed.
            try {
              if (await backupTmp.exists()) await backupTmp.delete();
            } on FileSystemException {
              // Account deletion also removes leftover temp files.
            }
            if (error is! FileSystemException) rethrow;
          }
        }
      }
    } on FileSystemException {
      // A missing backup must not block a new primary write.
    }
    await _writeAtomic(scope, snapshot);
  }

  Future<void> _writeAtomic(String scope, ClassicCacheSnapshot snapshot) async {
    final dir = accountDirectory(scope);
    await dir.create(recursive: true);
    await _excludeAccountDirectory(dir);
    final tmp = File('${snapshotFile(scope).path}.tmp.$pid.${_tempSequence++}');
    try {
      await tmp.writeAsString(jsonEncode(snapshot.toJson()), flush: true);
      await _excludePaths([tmp.path]);
      final hook = beforeAtomicRenameForTesting;
      if (hook != null) await hook();
      await tmp.rename(snapshotFile(scope).path);
      await _excludePaths([snapshotFile(scope).path]);
    } on Object {
      // Never leave a half-written temp artifact behind on a failed write or
      // rename; the previous primary stays authoritative either way.
      try {
        if (await tmp.exists()) await tmp.delete();
      } on FileSystemException {
        // Account deletion also removes leftover temp files.
      }
      rethrow;
    }
  }

  /// Deletes one account's cache (logout / unlink). Other accounts are never
  /// touched.
  ///
  /// [whileLocked] runs under the account lock and receives the deletion
  /// callback. Callers that must serialize the deletion with another store
  /// (for example the durable deletion ledger) use it so the outer lock order
  /// is always account lock -> cross-store lock, matching cache mutation
  /// preconditions and avoiding lock-order deadlocks.
  Future<void> deleteAccount(
    String scope, {
    Future<void> Function(Future<void> Function() deleteLocked)? whileLocked,
  }) {
    return _serialize(scope, () async {
      final dir = accountDirectory(scope);
      await _excludeCacheRoot();
      if (!await dir.exists()) {
        if (whileLocked != null) {
          await whileLocked(() async {});
        }
        return;
      }
      final lock = accountLockFile(scope);
      await lock.parent.create(recursive: true);

      await CacheFileLock.exclusive(lock, () async {
        Future<void> deleteLocked() async {
          Object? firstFailure;
          StackTrace? firstStack;

          Future<void> deleteIfPresent(File file) async {
            try {
              if (await file.exists()) await file.delete();
            } catch (error, stack) {
              firstFailure ??= error;
              firstStack ??= stack;
            }
          }

          for (final file in [
            snapshotFile(scope),
            backupFile(scope),
            corruptFile(scope),
          ]) {
            await deleteIfPresent(file);
          }

          try {
            await for (final entity in dir.list()) {
              if (entity is! File) continue;
              final name = entity.uri.pathSegments.last;
              if (name.startsWith('$snapshotFileName.tmp.') ||
                  name.startsWith('$snapshotFileName.bak.tmp.') ||
                  name.startsWith('$snapshotFileName.corrupt.tmp.') ||
                  name.startsWith('$snapshotFileName.tmp.') && name.contains('.bak')) {
                await deleteIfPresent(File(entity.path));
              }
            }
          } catch (error, stack) {
            firstFailure ??= error;
            firstStack ??= stack;
          }

          final remaining = <String>[];
          for (final file in [
            snapshotFile(scope),
            backupFile(scope),
            corruptFile(scope),
          ]) {
            if (await file.exists()) remaining.add(file.path);
          }
          try {
            await for (final entity in dir.list()) {
              if (entity is! File) continue;
              final name = entity.uri.pathSegments.last;
              if (name.startsWith('$snapshotFileName.tmp.') ||
                  name.startsWith('$snapshotFileName.bak.tmp.') ||
                  name.startsWith('$snapshotFileName.corrupt.tmp.')) {
                remaining.add(entity.path);
              }
            }
          } catch (error, stack) {
            // Verification could not complete: never acknowledge success when
            // the account directory could not be fully enumerated.
            firstFailure ??= error;
            firstStack ??= stack;
            remaining.add('${dir.path}/<enumeration failed>');
          }

          if (remaining.isNotEmpty) {
            // Required account data still exists: always report the structured
            // deletion failure with the remaining paths, keeping the original
            // failure alongside it as the cause.
            final error = CacheDeletionException(
              scope,
              remaining,
              cause: firstFailure,
            );
            Error.throwWithStackTrace(error, firstStack ?? StackTrace.current);
          }
        }

        if (whileLocked != null) {
          await whileLocked(deleteLocked);
        } else {
          await deleteLocked();
        }
      });

      // The account lock and marker remain intact. Remove an otherwise empty
      // data directory, but never remove lock/lock.marker or successor markers.
      try {
        var onlyLockArtifacts = true;
        await for (final entity in dir.list()) {
          if (entity is File) {
            final name = entity.uri.pathSegments.last;
            if (name != 'lock' && name != 'lock.marker') {
              onlyLockArtifacts = false;
              break;
            }
          } else {
            onlyLockArtifacts = false;
          }
        }
        if (onlyLockArtifacts) {
          try {
            await dir.delete();
          } on FileSystemException {
            // Lock identity remains stable; a later attempt may retry.
          }
        }
      } on FileSystemException {
        // Lock identity remains stable; cleanup failure is best-effort only
        // after required account data files and temp artifacts were verified.
      }
    });
  }

  /// Acquires the global classic-operation lock (one complete classic logical
  /// operation at a time across isolates/processes). Returns null when busy.
  Future<CacheFileLock?> tryAcquireOperationLock() async {
    await rootDirectory.create(recursive: true);
    await _excludeCacheRoot();
    final file = operationLockFile();
    final lock = await CacheFileLock.tryExclusive(file);
    if (lock != null) {
      try {
        await _excludePaths([file.path, '${file.path}.guard']);
      } catch (_) {
        await lock.release();
        rethrow;
      }
    }
    return lock;
  }

  /// Waits up to [timeout] for the global classic-operation lock.
  Future<T> withOperationLock<T>(
    Future<T> Function() operation, {
    Duration timeout = const Duration(seconds: 45),
  }) async {
    await rootDirectory.create(recursive: true);
    await _excludeCacheRoot();
    final file = operationLockFile();
    return CacheFileLock.exclusive(file, () async {
      await _excludePaths([file.path, '${file.path}.guard']);
      return operation();
    }, timeout: timeout);
  }

  Future<T> _serialize<T>(String scope, Future<T> Function() body) {
    final previous = _localQueues[scope] ?? Future<void>.value();
    final released = Completer<void>();
    final releasedFuture = released.future;
    _localQueues[scope] = releasedFuture;
    return (() async {
      await previous;
      try {
        return await body();
      } finally {
        released.complete();
        if (identical(_localQueues[scope], releasedFuture)) {
          final removed = _localQueues.remove(scope);
          if (removed != null) await removed;
        }
      }
    })();
  }
}

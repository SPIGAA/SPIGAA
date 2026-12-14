/// Persistence boundary for cached documents.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'cache_backup_exclusion.dart';
import 'cache_key.dart';
import 'cache_record.dart';
import '../logging.dart';

/// Persistence boundary for cached documents.
abstract interface class CacheStore {
  /// Reads the envelope for [key], or null if missing/corrupt.
  Future<CacheEnvelope?> read(CacheKey key);

  /// Writes [envelope] for [key] using the two-phase replace protocol.
  Future<void> write(
    CacheKey key,
    CacheEnvelope envelope, {
    bool Function()? mayWrite,
  });

  /// Deletes the cached document for [key] (and its .bak if present).
  Future<void> delete(CacheKey key);

  /// Lists all keys under [accountKey].
  Future<List<CacheKey>> list(String accountKey);

  /// Purges all cached data for [accountKey].
  Future<void> purgeAccount(String accountKey);

  /// Whether the store holds any cached document for any account.
  ///
  /// Used to decide whether a missing install salt may be replaced: a fresh
  /// salt would derive a different account key and orphan whatever is
  /// stored, so the salt may only be regenerated while the store is empty.
  Future<bool> hasAnyData();

  /// Runs maintenance: promotes orphaned .bak, deletes stray .tmp.
  Future<void> sweep();
}

/// File-backed [CacheStore] using one JSON document per key (plan §3.1).
class FileCacheStore implements CacheStore {
  /// Creates a store that resolves its root via [resolveRoot].
  ///
  /// The store appends the account key to the resolved root.
  /// The [resolveRoot] function is called lazily on first use and the
  /// result is cached. If the underlying directory changes, callers
  /// should create a new [FileCacheStore].
  ///
  /// [backupExclusionProbe] reports whether the resolved root is excluded
  /// from platform backups. When it returns false, [write] refuses to store
  /// academic data: the platform may copy the directory into a backup, and
  /// the app must not write data there while it cannot guarantee the
  /// exclusion. Reads and deletions stay available, so the data that is
  /// already there can still be shown and removed.
  FileCacheStore({
    required this.resolveRoot,
    Future<bool> Function(Directory root)? backupExclusionProbe,
  }) : _isBackupExcluded = backupExclusionProbe;

  /// Returns the cache root directory; the store appends the account key.
  final Future<Directory> Function() resolveRoot;

  /// Probe that reports whether the root is excluded from platform backups.
  final Future<bool> Function(Directory root)? _isBackupExcluded;

  Directory? _cachedRoot;
  final Map<String, Future<void>> _chains = <String, Future<void>>{};
  bool _maintenance = false;

  /// Resolves and caches the root directory.
  Future<Directory> _getRoot() async {
    if (_cachedRoot != null) return _cachedRoot!;
    _cachedRoot = await resolveRoot();
    return _cachedRoot!;
  }

  /// Serializes operations targeting the same absolute file path.
  ///
  /// This mirrors the pattern in `ClassicDataController._serializeRequests`:
  /// each target path gets a chain of futures; new operations append to the
  /// chain and await the previous one, ensuring tmp/bak steps never interleave
  /// for the same key.
  ///
  /// The lock key is the ABSOLUTE target path (including account directory),
  /// so different accounts never serialize against each other.
  ///
  /// Operations are rejected if a maintenance task (purge/sweep) is running.
  Future<T> _serialize<T>(
    String absoluteTargetPath,
    Future<T> Function() op,
  ) async {
    if (_maintenance) {
      throw StateError('Cache store is under maintenance');
    }
    final previous = _chains.putIfAbsent(
      absoluteTargetPath,
      () => Future<void>.value(),
    );
    final completer = Completer<T>();
    late final Future<void> next;
    next = previous.then((_) async {
      try {
        completer.complete(await op());
      } catch (e, st) {
        completer.completeError(e, st);
      } finally {
        // Remove the chain entry if it's still the current one (no newer
        // operation has appended to it), preventing map growth.
        if (identical(_chains[absoluteTargetPath], next)) {
          _chains.remove(absoluteTargetPath);
        }
      }
    });
    _chains[absoluteTargetPath] = next;
    return completer.future;
  }

  /// Computes the absolute target file path for [key].
  Future<File> _targetFile(CacheKey key) async {
    final root = await _getRoot();
    final accountDir = Directory('${root.path}/${key.accountKey}');
    final targetPath = '${accountDir.path}/${key.relativePath}';
    return File(targetPath);
  }

  @override
  Future<CacheEnvelope?> read(CacheKey key) async {
    final target = await _targetFile(key);
    try {
      return await _serialize<CacheEnvelope?>(
        target.path,
        () => _readUnlocked(key, target),
      );
    } on StateError {
      // Maintenance in progress; plan requires read must not throw.
      return null;
    }
  }

  Future<CacheEnvelope?> _readUnlocked(CacheKey key, File target) async {
    final bak = File('${target.path}.bak');

    // 1. Try target
    if (await target.exists()) {
      try {
        final content = await target.readAsString(encoding: utf8);
        final envelope = CacheEnvelope.fromJson(jsonDecode(content));
        if (envelope.account != key.accountKey) {
          // Cross-account contamination: treat as corrupt
          await _safeDelete(target);
          appLog('cache read: account mismatch for $key, deleted');
          return null;
        }
        appLog('cache read: hit $key, ${content.length} bytes');
        return envelope;
      } on CacheDecodeException catch (e) {
        appLog('cache read: corrupt $key (${e.runtimeType})');
        await _safeDelete(target);
      } on FormatException catch (_) {
        appLog('cache read: format error $key');
        await _safeDelete(target);
      } on FileSystemException catch (e) {
        appLog(
          'cache read: fs error $key (${e.runtimeType}, code ${e.osError?.errorCode})',
        );
        await _safeDelete(target);
      }
    }

    // 2. Try .bak promotion
    if (await bak.exists()) {
      try {
        final content = await bak.readAsString(encoding: utf8);
        final envelope = CacheEnvelope.fromJson(jsonDecode(content));
        if (envelope.account != key.accountKey) {
          await _safeDelete(bak);
          appLog('cache read: bak account mismatch for $key, deleted');
          return null;
        }
        // Promote .bak -> target
        await bak.rename(target.path);
        appLog('cache read: promoted bak for $key, ${content.length} bytes');
        return envelope;
      } on CacheDecodeException catch (e) {
        appLog('cache read: corrupt bak $key (${e.runtimeType})');
        await _safeDelete(bak);
      } on FormatException catch (_) {
        appLog('cache read: bak format error $key');
        await _safeDelete(bak);
      } on FileSystemException catch (e) {
        appLog(
          'cache read: bak fs error $key (${e.runtimeType}, code ${e.osError?.errorCode})',
        );
        await _safeDelete(bak);
      }
    }

    // 3. Missing both
    appLog('cache read: miss $key');
    return null;
  }

  @override
  Future<void> write(
    CacheKey key,
    CacheEnvelope envelope, {
    bool Function()? mayWrite,
  }) async {
    if (envelope.account != key.accountKey) {
      throw ArgumentError(
        'Envelope account (${envelope.account}) does not match key account (${key.accountKey})',
      );
    }
    await _requireWritable();
    if (mayWrite != null && !mayWrite()) return;
    final target = await _targetFile(key);
    await _serialize<void>(
      target.path,
      () => _writeUnlocked(key, target, envelope, mayWrite: mayWrite),
    );
  }

  /// Refuses the write when the platform backup exclusion is not established.
  ///
  /// The guarantee has to hold before the first byte is written, not when the
  /// directory was first resolved: academic data that lands in a directory the
  /// platform copies into a backup leaves the device, and the app cannot
  /// take it back.
  Future<void> _requireWritable() async {
    final probe = _isBackupExcluded;
    if (probe == null) return;
    final root = await _getRoot();
    if (await probe(root)) return;
    throw const CacheBackupExclusionException(
      'the cache root is not excluded from platform backups',
    );
  }

  Future<void> _writeUnlocked(
    CacheKey key,
    File target,
    CacheEnvelope envelope, {
    bool Function()? mayWrite,
  }) async {
    final tmp = File('${target.path}.tmp');
    final bak = File('${target.path}.bak');

    // The operation may have been invalidated while waiting for the
    // per-file serialization chain. Check before recreating its directory.
    if (mayWrite != null && !mayWrite()) return;

    // Ensure parent directory exists
    await target.parent.create(recursive: true);

    // Directory creation is asynchronous; logout/relink may invalidate the
    // operation while it is in progress. Do not persist the envelope then.
    if (mayWrite != null && !mayWrite()) return;

    final jsonString = jsonEncode(envelope.toJson());
    final bytes = utf8.encode(jsonString);

    try {
      // 1. Write to .tmp with flush
      await tmp.writeAsBytes(bytes, mode: FileMode.writeOnly, flush: true);

      // Staging is asynchronous. The operation may have been invalidated while
      // the bytes were being flushed; never let that obsolete document replace
      // the committed one.
      if (mayWrite != null && !mayWrite()) {
        await _safeDelete(tmp);
        return;
      }

      // 2. If target exists, rename to .bak
      if (await target.exists()) {
        await target.rename(bak.path);
      }

      // The backup rename is asynchronous too. Abort before the final commit
      // if the operation became obsolete meanwhile. The previous document is
      // still in .bak and a read promotes it; the staged .tmp is discarded.
      if (mayWrite != null && !mayWrite()) {
        await _safeDelete(tmp);
        return;
      }

      // 3. Rename .tmp -> target
      await tmp.rename(target.path);

      // The commit rename is asynchronous too. Invalidation may land while it
      // is pending: the replacement is now at the target, but the previous
      // document is still in .bak. Put the previous document back instead of
      // deleting it, so an obsolete replacement never becomes the committed
      // value. Without a previous document, remove the obsolete replacement.
      if (mayWrite != null && !mayWrite()) {
        await _safeDelete(target);
        if (await bak.exists()) {
          await bak.rename(target.path);
        }
        return;
      }

      // 4. Delete .bak
      if (await bak.exists()) {
        await bak.delete();
      }

      appLog('cache write: $key, ${bytes.length} bytes');
    } catch (e) {
      // Cleanup leftover .tmp on failure (best effort)
      await _safeDelete(tmp);
      appLog('cache write: failed $key (${e.runtimeType})');
      rethrow;
    }
  }

  @override
  Future<void> delete(CacheKey key) async {
    final target = await _targetFile(key);
    return _serialize<void>(target.path, () => _deleteUnlocked(key, target));
  }

  Future<void> _deleteUnlocked(CacheKey key, File target) async {
    final bak = File('${target.path}.bak');

    await _safeDelete(target);
    await _safeDelete(bak);
    appLog('cache delete: $key');
  }

  @override
  Future<List<CacheKey>> list(String accountKey) async {
    // Validate accountKey format (same rules as CacheKey components)
    if (!CacheKey.isComponent(accountKey)) {
      appLog('cache list: invalid accountKey, returning empty');
      return <CacheKey>[];
    }

    final root = await _getRoot();
    final accountDir = Directory('${root.path}/$accountKey');

    if (!await accountDir.exists()) {
      return <CacheKey>[];
    }

    final keys = <CacheKey>[];
    final entities = accountDir.list(recursive: true, followLinks: false);

    try {
      await for (final entity in entities) {
        if (entity is! File) continue;
        final path = entity.path;
        if (!path.endsWith('.json')) continue;
        // Skip .tmp and .bak files (they end with .tmp or .bak, not .json)
        if (path.endsWith('.tmp') || path.endsWith('.bak')) continue;

        final relative = path.substring(accountDir.path.length + 1);
        final key = _relativeToKey(accountKey, relative);
        if (key != null) {
          keys.add(key);
        }
      }
    } on FileSystemException {
      // Directory deleted mid-iteration (e.g. concurrent purge). Return
      // whatever was collected so far, or empty list.
    }

    // Deterministic order
    keys.sort((a, b) => a.relativePath.compareTo(b.relativePath));
    return keys;
  }

  @override
  Future<void> purgeAccount(String accountKey) async {
    if (!CacheKey.isComponent(accountKey)) {
      throw ArgumentError('Invalid accountKey: $accountKey');
    }

    // Set maintenance flag FIRST to block new operations, then wait for
    // in-flight ones. This prevents a write from starting between the
    // wait and the flag flip, which could recreate a file after purge.
    _maintenance = true;
    try {
      await _waitForPendingChains();

      final root = await _getRoot();
      final accountDir = Directory('${root.path}/$accountKey');

      if (await accountDir.exists()) {
        await accountDir.delete(recursive: true);
      }
      appLog('cache purge: completed');
    } finally {
      _maintenance = false;
    }
  }

  @override
  Future<bool> hasAnyData() async {
    final root = await _getRoot();
    if (!await root.exists()) return false;
    try {
      final entities = root.list(followLinks: false);
      await for (final entity in entities) {
        if (entity is! Directory) continue;
        await for (final child in entity.list(followLinks: false)) {
          if (child is File) return true;
        }
      }
    } on FileSystemException {
      // The root was removed while it was being read: nothing is cached.
      return false;
    }
    return false;
  }

  @override
  Future<void> sweep() async {
    // Set maintenance flag FIRST to block new operations, then wait for
    // in-flight ones. This prevents a write from starting between the
    // wait and the flag flip.
    _maintenance = true;
    try {
      await _waitForPendingChains();

      final root = await _getRoot();

      if (!await root.exists()) return;

      final accountDirs = <Directory>[];
      final rootEntities = root.list(followLinks: false);
      await for (final entity in rootEntities) {
        if (entity is Directory) {
          accountDirs.add(entity);
        }
      }

      for (final accountDir in accountDirs) {
        await _sweepAccountDir(accountDir);
      }
    } finally {
      _maintenance = false;
    }
  }

  /// Waits for all pending serialization chains to complete.
  Future<void> _waitForPendingChains() async {
    final chains = _chains.values.toList();
    if (chains.isEmpty) return;
    await Future.wait(chains.map((f) => f.catchError((_) {})));
  }

  /// Returns the canonical base name shared by `<base>.json`,
  /// `<base>.json.tmp`, and `<base>.json.bak`.
  static String _canonicalBase(String path) {
    var p = path;
    if (p.endsWith('.tmp') || p.endsWith('.bak')) {
      p = p.substring(0, p.length - 4);
    }
    if (p.endsWith('.json')) {
      p = p.substring(0, p.length - 5);
    }
    return p;
  }

  Future<void> _sweepAccountDir(Directory accountDir) async {
    final Map<String, _FileTriplet> triplets = {};

    final entities = accountDir.list(recursive: true, followLinks: false);
    await for (final entity in entities) {
      if (entity is! File) continue;
      final path = entity.path;
      // Only consider .json, .json.tmp, .json.bak files
      if (!path.endsWith('.json') &&
          !path.endsWith('.json.tmp') &&
          !path.endsWith('.json.bak')) {
        continue;
      }
      final base = _canonicalBase(path);
      if (path.endsWith('.tmp')) {
        triplets.putIfAbsent(base, () => _FileTriplet()).tmp = entity;
      } else if (path.endsWith('.bak')) {
        triplets.putIfAbsent(base, () => _FileTriplet()).bak = entity;
      } else {
        // .json target
        triplets.putIfAbsent(base, () => _FileTriplet()).target = entity;
      }
    }

    for (final entry in triplets.entries) {
      final triplet = entry.value;

      // Delete stray .tmp
      if (triplet.tmp != null) {
        try {
          await triplet.tmp!.delete();
          appLog('cache sweep: deleted stray tmp');
        } catch (_) {
          // Ignore
        }
      }

      // Handle .bak
      if (triplet.bak != null) {
        if (triplet.target == null || !await triplet.target!.exists()) {
          // Promote .bak -> target by stripping .bak from the bak path
          try {
            final bakPath = triplet.bak!.path;
            final targetPath = bakPath.substring(
              0,
              bakPath.length - 4,
            ); // strip .bak
            await triplet.bak!.rename(targetPath);
            appLog('cache sweep: promoted bak to target');
          } catch (_) {
            // If promotion fails, delete the bak
            try {
              await triplet.bak!.delete();
            } catch (_) {}
          }
        } else {
          // Target exists, delete .bak
          try {
            await triplet.bak!.delete();
            appLog('cache sweep: deleted redundant bak');
          } catch (_) {}
        }
      }
    }
  }

  /// Converts a relative path (under account dir) to a CacheKey.
  /// Returns null if the path doesn't map to a valid key.
  CacheKey? _relativeToKey(String accountKey, String relative) {
    // Skip .tmp and .bak files
    if (relative.endsWith('.tmp') || relative.endsWith('.bak')) return null;
    if (!relative.endsWith('.json')) return null;

    final withoutExt = relative.substring(
      0,
      relative.length - 5,
    ); // strip .json
    // Split on either forward or backslash to support Windows paths from
    // Directory.list. The `path` package is not a direct dependency.
    final segments = withoutExt.split(RegExp(r'[\\/]'));

    try {
      if (segments.length == 1) {
        // e.g. grades.json
        return CacheKey(accountKey: accountKey, resource: segments[0]);
      } else if (segments.length == 2) {
        // e.g. course/abc123.json
        return CacheKey(
          accountKey: accountKey,
          resource: segments[0],
          scopeId: segments[1],
        );
      }
    } on CacheKeyValidationError {
      // Invalid key components - skip silently
    }
    return null;
  }

  /// Best-effort delete that never throws.
  Future<void> _safeDelete(FileSystemEntity entity) async {
    try {
      if (await entity.exists()) {
        await entity.delete();
      }
    } catch (_) {
      // Ignore cleanup errors
    }
  }
}

/// Internal helper for sweep to track .json, .tmp, .bak triplets.
class _FileTriplet {
  File? target;
  File? tmp;
  File? bak;
}

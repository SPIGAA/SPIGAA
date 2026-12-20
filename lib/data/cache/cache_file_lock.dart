/// Cross-isolate / cross-process file lock used by the classic cache.
///
/// `RandomAccessFile.lock` is released per process on some platforms, so two
/// isolates in the same process can both hold an OS file lock. A marker file
/// created atomically (`createSync(exclusive: true)`) is layered on top to
/// serialize isolates in the same process; a heartbeat keeps a live holder's
/// marker fresh and an abandoned marker is recovered after [staleTimeout].
///
/// Known residual limitation (no ownership-safe primitive is available in
/// `dart:io`): marker recovery reads/renames by pathname, and release reads the
/// token then deletes the pathname, so two contenders that both act during the
/// same stale-recovery window can, in principle, overlap. The protocol narrows
/// that window as far as plain files allow, and the OS lock still excludes a
/// second *process*. A fully ownership-safe protocol would need conditional
/// unlink/compare-and-swap (or `flock`, which Dart does not expose); see
/// `docs/research/classic-cache-cumulative-coderabbit-audit.md` (A2/A8).
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:crypto/crypto.dart';

class CacheLockTimeoutException implements Exception {
  const CacheLockTimeoutException(this.lockPath);

  final String lockPath;

  @override
  String toString() => 'CacheLockTimeoutException($lockPath)';
}

class CacheFileLock {
  CacheFileLock._(this._handle, this._marker, this._token, this._heartbeat);

  static const Duration defaultStaleTimeout = Duration(seconds: 30);
  static const Duration _heartbeatInterval = Duration(seconds: 3);
  static const Duration _retryDelay = Duration(milliseconds: 15);

  final RandomAccessFile _handle;
  final File _marker;
  final String _token;
  final Timer _heartbeat;

  static String _tokenFor() =>
      '$pid-${Isolate.current.hashCode}-${Random().nextInt(1 << 32)}-'
      '${DateTime.now().microsecondsSinceEpoch}';

  static Future<T> exclusive<T>(
    File lockFile,
    Future<T> Function() operation, {
    Duration timeout = const Duration(seconds: 30),
    Duration staleTimeout = defaultStaleTimeout,
  }) async {
    final marker = File('${lockFile.path}.marker');
    final deadline = DateTime.now().add(timeout);
    while (true) {
      final held = await _tryAcquire(
        lockFile,
        marker,
        staleTimeout: staleTimeout,
        blocking: false,
      );
      if (held != null) {
        try {
          return await operation();
        } finally {
          await held.release();
        }
      }
      if (DateTime.now().isAfter(deadline)) {
        throw CacheLockTimeoutException(lockFile.path);
      }
      await Future<void>.delayed(_retryDelay);
    }
  }

  /// Acquires the lock without waiting. Returns null when another operation
  /// already holds it.
  static Future<CacheFileLock?> tryExclusive(
    File lockFile, {
    Duration staleTimeout = defaultStaleTimeout,
  }) {
    final marker = File('${lockFile.path}.marker');
    return _tryAcquire(
      lockFile,
      marker,
      staleTimeout: staleTimeout,
      blocking: false,
    );
  }

  static Future<CacheFileLock?> _tryAcquire(
    File lockFile,
    File marker, {
    required Duration staleTimeout,
    required bool blocking,
  }) async {
    final key = lockFile.absolute.path;
    // Serialize isolates inside this process first with an exclusive marker.
    final token = _tokenFor();
    final acquiredMarker = await _acquireMarker(marker, token, staleTimeout);
    if (!acquiredMarker) return null;
    RandomAccessFile? handle;
    try {
      await lockFile.parent.create(recursive: true);
      handle = await lockFile.open(mode: FileMode.append);
      await handle.lock(FileLock.exclusive);
    } on FileSystemException catch (_) {
      if (handle != null) {
        try {
          await handle.close();
        } catch (_) {}
      }
      await _releaseMarker(marker, token);
      return null;
    }
    // Same-isolate local queue guard: markers are process-wide files, but two
    // async operations in one isolate can still race on marker create/delete.
    // The exclusive marker already resolves that; nothing else is needed.
    final heartbeat = Timer.periodic(_heartbeatInterval, (_) {
      try {
        if (marker.readAsStringSync() == token) {
          marker.setLastModifiedSync(DateTime.now());
        }
      } on FileSystemException {
        // Another contender recovered the marker as stale; do not touch it.
      }
    });
    // Keep the path in the key only for debugging/tests.
    assert(key.isNotEmpty);
    return CacheFileLock._(handle, marker, token, heartbeat);
  }

  static Future<bool> _acquireMarker(
    File marker,
    String token,
    Duration staleTimeout,
  ) async {
    try {
      await marker.parent.create(recursive: true);
      marker.createSync(exclusive: true);
      try {
        marker.writeAsStringSync(token, flush: true);
      } catch (_) {
        try {
          marker.deleteSync();
        } on FileSystemException {
          // Leave stale recovery to the next contender.
        }
        rethrow;
      }
      return true;
    } on PathExistsException {
      return _recoverOrClaimMarker(marker, token, staleTimeout);
    }
  }

  /// Handles an existing marker. Returns true only when the stale marker was
  /// reclaimed and [marker] now holds [token].
  ///
  /// The ownership decision completes SYNCHRONOUSLY while this caller owns
  /// the vacated canonical pathname: between the atomic claim rename and the
  /// final create/rename there is no await, so a contender cannot acquire the
  /// pathname mid-decision and pair it with a same-process OS lock (which does
  /// not serialize isolates on every platform). The restore branch can still
  /// replace a marker created during that same vacated window; that residual
  /// overlap is documented on the library and cannot be closed with pathname
  /// operations alone.
  static bool _recoverOrClaimMarker(
    File marker,
    String token,
    Duration staleTimeout,
  ) {
    File? quarantine;
    try {
      final stat = marker.statSync();
      if (DateTime.now().difference(stat.modified) < staleTimeout) {
        return false;
      }

      // Atomically claim the candidate marker by renaming it to a
      // contender-specific quarantine path. The renamer is the only code that
      // can reclaim that exact directory entry.
      quarantine = File(
        '${marker.path}.recovery.$pid.${Random().nextInt(1 << 32)}',
      );
      try {
        marker.renameSync(quarantine.path);
      } on FileSystemException {
        return false;
      }

      // Decide from the quarantined snapshot (its mtime is the last heartbeat
      // before the rename) without ever leaving the canonical pathname
      // vacated across an await.
      final quarantinedStat = quarantine.statSync();
      final fresh = DateTime.now().difference(quarantinedStat.modified) <
          staleTimeout;
      if (fresh) {
        // The owner was live at rename time (its heartbeat refreshed the
        // marker after our first stale check). Hand the pathname back
        // atomically: renameSync replaces any contender marker that slipped
        // in, and that contender's token-guarded release will not delete the
        // restored owner marker.
        try {
          quarantine.renameSync(marker.path);
          quarantine = null;
        } on FileSystemException {
          // Best effort; the quarantined snapshot is abandoned below.
        }
        return false;
      }

      // Genuinely stale: delete the quarantined snapshot and reclaim the
      // canonical pathname for THIS caller in the same synchronous block.
      try {
        quarantine.deleteSync();
      } on FileSystemException {
        // Deletion is best effort; the reclaimed marker below is
        // authoritative either way.
      }
      quarantine = null;
      try {
        marker.createSync(exclusive: true);
      } on PathExistsException {
        // A contender created the marker between the delete and the create
        // (adjacent syscalls); it owns the pathname now.
        return false;
      }
      try {
        marker.writeAsStringSync(token, flush: true);
      } catch (_) {
        try {
          marker.deleteSync();
        } on FileSystemException {
          // Leave stale recovery to the next contender.
        }
        return false;
      }
      return true;
    } on FileSystemException {
      // Marker disappeared or another contender is recovering it.
      if (quarantine != null) {
        try {
          quarantine.deleteSync();
        } on FileSystemException {
          // Quarantine cleanup is best effort.
        }
      }
      return false;
    }
  }

  static Future<void> _releaseMarker(File marker, String token) async {
    // Token-checked, but the read and the delete are separate pathname
    // operations: a stalled holder whose marker was recovered between them
    // could delete a replacement marker. No conditional unlink exists in
    // `dart:io`; see the library-level residual-risk note.
    try {
      if (marker.readAsStringSync() == token) {
        marker.deleteSync();
      }
    } on FileSystemException {
      // Already gone or recovered as stale.
    }
  }

  Future<void> release() async {
    _heartbeat.cancel();
    try {
      await _handle.unlock();
    } catch (_) {
      // Closing below releases the OS lock anyway.
    } finally {
      await _handle.close();
    }
    await _releaseMarker(_marker, _token);
  }
}

/// Deterministic scope hash for an account identifier. Usernames are never
/// written to filenames or to the snapshot.
String classicCacheAccountScope(String accountIdentifier) {
  final normalized = accountIdentifier.trim().toLowerCase();
  final digest = sha256.convert(utf8.encode('spigaa-classic-cache:$normalized'));
  return digest.toString();
}

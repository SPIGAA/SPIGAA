/// Cross-isolate / cross-process file lock used by the classic cache.
///
/// `RandomAccessFile.lock` is released per process on some platforms, so two
/// isolates in the same process can both hold an OS file lock. A marker file
/// created atomically (`createSync(exclusive: true)`) is layered on top to
/// serialize isolates in the same process; a heartbeat keeps a live holder's
/// marker fresh and an abandoned marker is recovered after [staleTimeout].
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
      await _recoverStaleMarker(marker, staleTimeout);
      return false;
    }
  }

  static Future<void> _recoverStaleMarker(
    File marker,
    Duration staleTimeout,
  ) async {
    try {
      final stat = marker.statSync();
      if (DateTime.now().difference(stat.modified) < staleTimeout) return;

      // Atomically claim the candidate marker by renaming it to a
      // contender-specific quarantine path. The renamer is the only code that
      // can reclaim that exact directory entry; if a live owner replaced it,
      // POSIX rename semantics will move the replacement, and we discard only
      // the stale snapshot after revalidating token/time from the quarantine.
      final quarantine = File(
        '${marker.path}.recovery.$pid.${Random().nextInt(1 << 32)}',
      );
      try {
        await marker.rename(quarantine.path);
      } on FileSystemException {
        return;
      }

      try {
        final token = await quarantine.readAsString();
        final quarantineStat = await quarantine.stat();
        if (quarantineStat.modified.year < 0) return;
        if (DateTime.now().difference(quarantineStat.modified) < staleTimeout) {
          // The marker was refreshed between the initial check and rename.
          // Restore it only if no replacement holder created the live marker.
          if (!await marker.exists()) {
            await quarantine.rename(marker.path);
          }
          return;
        }
        // token is intentionally read but never trusted as a live owner proof;
        // stale recovery is safe only after an age revalidation under rename.
        assert(token.isNotEmpty);
      } catch (_) {
        // Continue cleanup; the quarantined artifact is abandoned.
      } finally {
        try {
          await quarantine.delete();
        } on FileSystemException {
          // Quarantine cleanup is best effort.
        }
      }
    } on FileSystemException {
      // Marker disappeared or another contender is recovering it.
    }
  }

  static Future<void> _releaseMarker(File marker, String token) async {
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

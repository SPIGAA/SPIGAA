/// Cross-isolate / cross-process file lock used by the classic cache.
library;

import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:ffi/ffi.dart';

class CacheLockTimeoutException implements Exception {
  const CacheLockTimeoutException(this.lockPath);

  final String lockPath;

  @override
  String toString() => 'CacheLockTimeoutException($lockPath)';
}

// POSIX record locks are process-wide. Take a nonblocking flock first:
// separate opens (even in one process) contend, and process exit releases
// ownership. Use a separate stable inode because closing any descriptor for
// the record lock file can release the holder's process-wide record lock.
final class _IsolateGuard implements Finalizable {
  _IsolateGuard(this._stream) {
    _finalizer.attach(this, _stream, detach: this);
  }

  static final _libc = DynamicLibrary.process();
  static final _open = _libc
      .lookupFunction<
        Pointer<Void> Function(Pointer<Utf8>, Pointer<Utf8>),
        Pointer<Void> Function(Pointer<Utf8>, Pointer<Utf8>)
      >('fopen');
  static final _fileno = _libc
      .lookupFunction<Int Function(Pointer<Void>), int Function(Pointer<Void>)>('fileno');
  static final _flock = _libc.lookupFunction<Int Function(Int, Int), int Function(int, int)>(
    'flock',
  );
  static final _close = _libc.lookup<NativeFunction<Int Function(Pointer<Void>)>>('fclose');
  static final _finalizer = NativeFinalizer(_close.cast());

  final Pointer<Void> _stream;

  static _IsolateGuard? tryAcquire(String path) => using((arena) {
    final stream = _open(path.toNativeUtf8(allocator: arena), 'a'.toNativeUtf8(allocator: arena));
    if (stream == nullptr) throw FileSystemException('Cannot open cache guard', path);
    final guard = _IsolateGuard(stream);
    const lockExclusive = 2;
    const lockNonBlocking = 4;
    if (_flock(_fileno(stream), lockExclusive | lockNonBlocking) == 0) return guard;
    guard.close();
    return null;
  });

  void close() {
    _finalizer.detach(this);
    _close.asFunction<int Function(Pointer<Void>)>()(_stream);
  }
}

class CacheFileLock {
  CacheFileLock._(this._handle, this._guard);

  static const Duration _retryDelay = Duration(milliseconds: 15);

  final RandomAccessFile _handle;
  final _IsolateGuard? _guard;
  bool _released = false;

  static Future<T> exclusive<T>(
    File lockFile,
    Future<T> Function() operation, {
    Duration timeout = const Duration(seconds: 30),
  }) async {
    final timer = Stopwatch()..start();
    do {
      final held = await tryExclusive(lockFile);
      if (held != null) {
        try {
          return await operation();
        } finally {
          await held.release();
        }
      }
      final remaining = timeout - timer.elapsed;
      if (remaining <= Duration.zero) break;
      await Future<void>.delayed(remaining < _retryDelay ? remaining : _retryDelay);
    } while (timer.elapsed < timeout);
    throw CacheLockTimeoutException(lockFile.path);
  }

  static Future<CacheFileLock?> tryExclusive(File lockFile) async {
    await lockFile.parent.create(recursive: true);
    // Windows byte-range locks already exclude other handles in this process.
    final guard = Platform.isWindows ? null : _IsolateGuard.tryAcquire('${lockFile.path}.guard');
    if (!Platform.isWindows && guard == null) return null;
    RandomAccessFile? handle;
    var acquired = false;
    try {
      handle = await lockFile.open(mode: FileMode.append);
      try {
        await handle.lock(FileLock.exclusive);
      } on FileSystemException {
        return null;
      }
      acquired = true;
      return CacheFileLock._(handle, guard);
    } finally {
      if (!acquired) {
        try {
          await handle?.close();
        } finally {
          guard?.close();
        }
      }
    }
  }

  Future<void> release() async {
    if (_released) return;
    _released = true;
    try {
      await _handle.close();
    } finally {
      _guard?.close();
    }
  }
}

/// Deterministic scope hash for an account identifier. Usernames are never
/// written to filenames or to the snapshot.
String classicCacheAccountScope(String accountIdentifier) {
  final normalized = accountIdentifier.trim().toLowerCase();
  final digest = sha256.convert(utf8.encode('spigaa-classic-cache:$normalized'));
  return digest.toString();
}

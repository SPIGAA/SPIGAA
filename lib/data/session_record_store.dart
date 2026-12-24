import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:spigaa/data/session.dart';

const String sessionRecordKey = 'session_json';
const String sessionOwnerKey = 'next_class_widget_owner';
const String sessionOwnerTransferKey = 'next_class_widget_owner_transfer';

/// SharedPreferences key holding the account scopes (hashed) whose classic
/// cache still must be deleted. Written before credentials are cleared during
/// logout so the obligation survives process death; drained at session start
/// and on every logout. Automatic reauthentication also refuses saved
/// credentials whose scope is still pending deletion, so credentials left by
/// an interrupted logout can never sign the app back in.
const String classicPendingCacheDeletionsKey =
    'classic_pending_cache_deletions';
const String _sessionLockFileName = 'spigaa-session-record.lock';
const String _markerGuardFileName = 'spigaa-session-record.lock.guard';
const Duration _markerGuardStaleTimeout = Duration(seconds: 10);
const Duration _markerGuardRetryDelay = Duration(milliseconds: 2);
const String _markerAcquiredCommand = 'acquired';
const String _markerReleasedCommand = 'marker-released';
const String _recoveryClaimedCommand = 'recovery-claimed';
const String _recoveryClaimReleasedCommand = 'recovery-released';
const String _releasedMarkerPrefix = 'released:';
const int _maxRecoveryClaimCleanupAttempts = 3;
const int _maxMarkerCleanupAttempts = 3;

class SessionRecordLockCleanupException implements Exception {
  const SessionRecordLockCleanupException({
    required this.operationStarted,
    required this.operationCompleted,
    required this.cleanupError,
    this.operationError,
  });

  final bool operationStarted;
  final bool operationCompleted;
  final Object cleanupError;
  final Object? operationError;

  @override
  String toString() =>
      'Session lock cleanup failed '
      '(operationStarted: $operationStarted, '
      'operationCompleted: $operationCompleted, '
      'cleanupError: ${cleanupError.runtimeType})';
}

class _IncompleteMarkerCleanupException implements Exception {
  const _IncompleteMarkerCleanupException(this.cause);

  final Object cause;
}

int _markerGuardSequence = 0;

Future<void> _recoverStaleMarkerGuard(File guardFile) async {
  try {
    final stat = guardFile.statSync();
    if (DateTime.now().difference(stat.modified) < _markerGuardStaleTimeout) {
      return;
    }
    final staleGuard = File(
      '${guardFile.path}.stale.$pid.${_markerGuardSequence++}',
    );
    guardFile.renameSync(staleGuard.path);
    try {
      staleGuard.deleteSync();
    } on PathNotFoundException {
      // Already cleaned up.
    }
  } on PathNotFoundException {
    // The guard was released while we were checking it.
  } on FileSystemException {
    // Keep retrying; another contender may still be releasing the guard.
  }
}

Future<T> _withMarkerGuard<T>(Future<T> Function() operation) async {
  final guardFile = File('${Directory.systemTemp.path}/$_markerGuardFileName');
  final token =
      '$pid-${Isolate.current.hashCode}-${_markerGuardSequence++}-'
      '${DateTime.now().microsecondsSinceEpoch}';
  while (true) {
    try {
      guardFile.createSync(exclusive: true);
      try {
        guardFile.writeAsStringSync(token);
      } catch (_) {
        try {
          if (guardFile.readAsStringSync().isEmpty) guardFile.deleteSync();
        } on FileSystemException {
          // Leave recovery to the stale-guard cleanup.
        }
        rethrow;
      }
      break;
    } on PathExistsException {
      await _recoverStaleMarkerGuard(guardFile);
      await Future<void>.delayed(_markerGuardRetryDelay);
    }
  }
  final heartbeat = Timer.periodic(const Duration(seconds: 2), (_) {
    try {
      if (guardFile.readAsStringSync() == token) {
        guardFile.setLastModifiedSync(DateTime.now());
      }
    } on FileSystemException {
      // The guard may have been recovered as stale while we held it.
    }
  });
  try {
    return await operation();
  } finally {
    heartbeat.cancel();
    try {
      if (guardFile.readAsStringSync() == token) {
        final releasedGuard = File(
          '${guardFile.path}.released.$pid.${_markerGuardSequence++}',
        );
        guardFile.renameSync(releasedGuard.path);
        try {
          releasedGuard.deleteSync();
        } on PathNotFoundException {
          // Already cleaned up.
        }
      }
    } on PathNotFoundException {
      // The guard was already released.
    } on FileSystemException catch (error) {
      _logLockCleanupFailure(error);
    }
  }
}

void _logLockCleanupFailure(Object error) {
  if (kDebugMode) {
    debugPrint('[spigaa/session] lock cleanup failed: ${error.runtimeType}');
  }
}

Future<void> _retryCleanupDelay() =>
    Future<void>.delayed(const Duration(milliseconds: 100));

Future<void> _deleteMarker(File marker) async {
  final delete = SessionRecordStore.markerDeleteForTesting;
  if (delete == null) {
    await marker.delete();
  } else {
    await delete(marker);
  }
}

Future<void> _writeMarker(File marker, String contents) async {
  final write = SessionRecordStore.markerWriteForTesting;
  if (write == null) {
    await marker.writeAsString(contents);
  } else {
    await write(marker, contents);
  }
}

Future<void> _deleteRecoveryClaim(File claim) async {
  final delete = SessionRecordStore.recoveryClaimDeleteForTesting;
  if (delete == null) {
    claim.deleteSync();
  } else {
    await delete(claim);
  }
}

void _disarmOwnerExitListener(SendPort ownerExitPort) {
  Isolate.current.removeOnExitListener(ownerExitPort);
  ownerExitPort.send(false);
}

Future<bool> _releaseRecoveryClaim(
  File claim,
  String ownerToken,
  SendPort ownerExitPort,
) async {
  for (var attempt = 0; attempt < _maxRecoveryClaimCleanupAttempts; attempt++) {
    try {
      final contents = claim.readAsStringSync();
      if (contents.isNotEmpty && contents != ownerToken) {
        ownerExitPort.send(_recoveryClaimReleasedCommand);
        return true;
      }
      if (contents.isEmpty) return false;
      await _deleteRecoveryClaim(claim);
      ownerExitPort.send(_recoveryClaimReleasedCommand);
      return true;
    } on PathNotFoundException {
      ownerExitPort.send(_recoveryClaimReleasedCommand);
      return true;
    } on FileSystemException catch (error) {
      _logLockCleanupFailure(error);
      if (attempt + 1 < _maxRecoveryClaimCleanupAttempts) {
        await _retryCleanupDelay();
      }
    }
  }
  return false;
}

class _PendingRecoveryClaim {
  const _PendingRecoveryClaim({
    required this.claim,
    required this.ownerToken,
    required this.ownerExitPort,
  });

  final File claim;
  final String ownerToken;
  final SendPort ownerExitPort;
}

final List<_PendingRecoveryClaim> _pendingRecoveryClaims = [];

class _PendingReleasedMarker {
  const _PendingReleasedMarker({
    required this.marker,
    required this.ownerToken,
    required this.ownerExitPort,
    required this.keepOwnerExitListener,
  });

  final File marker;
  final String ownerToken;
  final SendPort ownerExitPort;
  final bool keepOwnerExitListener;
}

final List<_PendingReleasedMarker> _pendingReleasedMarkers = [];

bool _hasPendingRecoveryClaim(File claim, String ownerToken) =>
    _pendingRecoveryClaims.any(
      (pending) =>
          pending.claim.path == claim.path && pending.ownerToken == ownerToken,
    );

bool _hasPendingReleasedMarker(File marker, String ownerToken) =>
    _pendingReleasedMarkers.any(
      (pending) =>
          pending.marker.path == marker.path &&
          pending.ownerToken == ownerToken,
    );

bool _hasPendingCleanupForOwner(SendPort ownerExitPort) =>
    _pendingRecoveryClaims.any(
      (pending) => identical(pending.ownerExitPort, ownerExitPort),
    ) ||
    _pendingReleasedMarkers.any(
      (pending) => identical(pending.ownerExitPort, ownerExitPort),
    );

void _disarmOwnerExitListenerWhenClean(SendPort ownerExitPort) {
  if (!_hasPendingCleanupForOwner(ownerExitPort)) {
    _disarmOwnerExitListener(ownerExitPort);
  }
}

void _rememberPendingRecoveryClaim(
  File claim,
  String ownerToken,
  SendPort ownerExitPort,
) {
  if (_hasPendingRecoveryClaim(claim, ownerToken)) return;
  _pendingRecoveryClaims.add(
    _PendingRecoveryClaim(
      claim: claim,
      ownerToken: ownerToken,
      ownerExitPort: ownerExitPort,
    ),
  );
}

void _rememberPendingReleasedMarker(
  File marker,
  String ownerToken,
  SendPort ownerExitPort,
  bool keepOwnerExitListener,
) {
  if (_hasPendingReleasedMarker(marker, ownerToken)) return;
  _pendingReleasedMarkers.add(
    _PendingReleasedMarker(
      marker: marker,
      ownerToken: ownerToken,
      ownerExitPort: ownerExitPort,
      keepOwnerExitListener: keepOwnerExitListener,
    ),
  );
}

Future<void> _retryPendingRecoveryClaims() async {
  for (final pending in List<_PendingRecoveryClaim>.of(
    _pendingRecoveryClaims,
  )) {
    final released = await _withMarkerGuard(
      () => _releaseRecoveryClaim(
        pending.claim,
        pending.ownerToken,
        pending.ownerExitPort,
      ),
    );
    if (!released) continue;
    _pendingRecoveryClaims.remove(pending);
    _disarmOwnerExitListenerWhenClean(pending.ownerExitPort);
  }
}

Future<void> _retryPendingReleasedMarkers() async {
  for (final pending in List<_PendingReleasedMarker>.of(
    _pendingReleasedMarkers,
  )) {
    try {
      await _withMarkerGuard(
        () => _removeMarkerOrMarkReleased(
          pending.marker,
          pending.ownerToken,
          pending.ownerExitPort,
          keepOwnerExitListener: pending.keepOwnerExitListener,
        ),
      );
      _pendingReleasedMarkers.remove(pending);
    } on _IncompleteMarkerCleanupException catch (error) {
      throw SessionRecordLockCleanupException(
        operationStarted: false,
        operationCompleted: false,
        cleanupError: error.cause,
      );
    }
  }
}

Future<void> _deleteOwnedFileWhenOwnerExits(
  File file,
  String ownerToken,
) async {
  while (true) {
    try {
      final deleted = await _withMarkerGuard(() async {
        final contents = await file.readAsString();
        if (contents != ownerToken) return true;
        await file.delete();
        return true;
      });
      if (deleted) return;
    } on PathNotFoundException {
      return;
    } on FileSystemException catch (error) {
      _logLockCleanupFailure(error);
      await _retryCleanupDelay();
    }
  }
}

Future<bool> _markMarkerReleased(
  File marker,
  String ownerToken, {
  bool allowEmpty = false,
}) async {
  final contents = await marker.readAsString();
  if (contents != ownerToken && !(allowEmpty && contents.isEmpty)) return false;
  await _writeMarker(marker, '$_releasedMarkerPrefix$ownerToken');
  return true;
}

Future<void> _removeMarkerOrMarkReleased(
  File marker,
  String ownerToken,
  SendPort ownerExitPort, {
  bool allowEmpty = false,
  bool keepOwnerExitListener = false,
}) async {
  var markerMayBeEmptyAfterWriteFailure = false;
  Object? lastError;

  void finishCleanup() {
    _pendingReleasedMarkers.removeWhere(
      (pending) =>
          pending.marker.path == marker.path &&
          pending.ownerToken == ownerToken,
    );
    if (keepOwnerExitListener) {
      ownerExitPort.send(_markerReleasedCommand);
    } else {
      _disarmOwnerExitListenerWhenClean(ownerExitPort);
    }
  }

  for (var attempt = 0; attempt < _maxMarkerCleanupAttempts; attempt++) {
    String contents;
    try {
      contents = await marker.readAsString();
    } on PathNotFoundException {
      finishCleanup();
      return;
    } on FileSystemException catch (error) {
      lastError = error;
      _logLockCleanupFailure(error);
      if (attempt + 1 < _maxMarkerCleanupAttempts) {
        await _retryCleanupDelay();
      }
      continue;
    }

    if (contents != ownerToken &&
        !(contents.isEmpty &&
            (allowEmpty || markerMayBeEmptyAfterWriteFailure))) {
      finishCleanup();
      return;
    }

    for (var deleteAttempt = 0; deleteAttempt < 2; deleteAttempt++) {
      try {
        await _deleteMarker(marker);
        finishCleanup();
        return;
      } on PathNotFoundException {
        finishCleanup();
        return;
      } on FileSystemException catch (error) {
        lastError = error;
        _logLockCleanupFailure(error);
      }
    }

    try {
      final markedReleased = await _markMarkerReleased(
        marker,
        ownerToken,
        allowEmpty: allowEmpty || markerMayBeEmptyAfterWriteFailure,
      );
      if (!markedReleased) {
        finishCleanup();
        return;
      }
      finishCleanup();
      return;
    } on PathNotFoundException {
      finishCleanup();
      return;
    } on FileSystemException catch (error) {
      lastError = error;
      _logLockCleanupFailure(error);
      markerMayBeEmptyAfterWriteFailure = true;
      if (attempt + 1 < _maxMarkerCleanupAttempts) {
        await _retryCleanupDelay();
      }
    }
  }

  _rememberPendingReleasedMarker(
    marker,
    ownerToken,
    ownerExitPort,
    keepOwnerExitListener,
  );
  throw _IncompleteMarkerCleanupException(
    lastError ??
        FileSystemException('The session lock marker could not be released.'),
  );
}

Future<void> _releaseLockWhenOwnerExits(List<Object?> arguments) async {
  final marker = File(arguments[0] as String);
  final ownerToken = arguments[1] as String;
  final recoveryClaim = File(arguments[2] as String);
  final readyPort = arguments[3] as SendPort;
  final commandPort = ReceivePort();
  readyPort.send(commandPort.sendPort);
  var ownsMarker = false;
  var ownsRecoveryClaim = false;
  await for (final command in commandPort) {
    if (command == _markerAcquiredCommand) {
      ownsMarker = true;
      continue;
    }
    if (command == _markerReleasedCommand) {
      ownsMarker = false;
      continue;
    }
    if (command == _recoveryClaimedCommand) {
      ownsRecoveryClaim = true;
      continue;
    }
    if (command == _recoveryClaimReleasedCommand) {
      ownsRecoveryClaim = false;
      continue;
    }
    if (command == true) {
      Object? cleanupError;
      StackTrace? cleanupStackTrace;
      try {
        if (ownsMarker) {
          await _deleteOwnedFileWhenOwnerExits(marker, ownerToken);
        }
      } catch (error, stackTrace) {
        cleanupError = error;
        cleanupStackTrace = stackTrace;
      } finally {
        if (ownsRecoveryClaim) {
          try {
            await _deleteOwnedFileWhenOwnerExits(recoveryClaim, ownerToken);
          } catch (error, stackTrace) {
            cleanupError ??= error;
            cleanupStackTrace ??= stackTrace;
          }
        }
      }
      if (cleanupError != null) {
        Error.throwWithStackTrace(cleanupError, cleanupStackTrace!);
      }
      break;
    }
    if (command == false) break;
  }
  commandPort.close();
}

class _IsolateFileLock {
  const _IsolateFileLock({
    required this.marker,
    required this.ownerToken,
    required this.ownerExitPort,
    this.recoveryClaim,
  });

  final File marker;
  final String ownerToken;
  final SendPort ownerExitPort;
  final File? recoveryClaim;

  Future<void> release() async {
    await _withMarkerGuard(() async {
      final claimReleased =
          recoveryClaim == null ||
          await _releaseRecoveryClaim(
            recoveryClaim!,
            ownerToken,
            ownerExitPort,
          );
      if (!claimReleased) {
        _rememberPendingRecoveryClaim(
          recoveryClaim!,
          ownerToken,
          ownerExitPort,
        );
      }
      await _removeMarkerOrMarkReleased(
        marker,
        ownerToken,
        ownerExitPort,
        keepOwnerExitListener: !claimReleased,
      );
    });
  }
}

String sessionRecordFor(Session session) =>
    '${session.accessToken}|${session.refreshToken}|'
    '${session.expiresAt.millisecondsSinceEpoch}';

String? sessionOwnerFor(String? sessionRecord) => sessionRecord == null
    ? null
    : sha256.convert(utf8.encode(sessionRecord)).toString();

/// Durable binding between the saved session record and the authenticated
/// account it belongs to. Automatic primary-session reauthentication requires
/// this binding to match both the current session record and the saved
/// credentials, so stale credentials left by an interrupted logout or account
/// switch can never silently sign the app into another account.
const String sessionAccountBindingKey = 'session_account_binding';

String _sessionAccountBindingValue(String username, String record) =>
    jsonEncode({'username': username, 'record': sessionOwnerFor(record)});

/// Returns the account bound to [record], or null when the binding is absent
/// or belongs to a different session record.
String? sessionAccountForRecord(SharedPreferences prefs, String? record) {
  if (record == null) return null;
  final raw = prefs.getString(sessionAccountBindingKey);
  if (raw == null) return null;
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! Map<String, dynamic>) return null;
    final username = decoded['username'];
    final boundRecord = decoded['record'];
    if (username is! String || username.isEmpty) return null;
    if (boundRecord != sessionOwnerFor(record)) return null;
    return username;
  } catch (_) {
    return null;
  }
}

/// Persists the account binding for [record]. Returns whether the write was
/// confirmed by the preferences implementation.
Future<bool> writeSessionAccountBinding(
  SharedPreferences prefs,
  String record,
  String username,
) {
  if (username.isEmpty) {
    return prefs.remove(sessionAccountBindingKey);
  }
  return prefs.setString(
    sessionAccountBindingKey,
    _sessionAccountBindingValue(username, record),
  );
}

/// Carries an existing account binding across a same-account token rotation.
/// A missing/mismatched previous binding is removed rather than guessed.
Future<bool> carrySessionAccountBinding(
  SharedPreferences prefs, {
  required String? previousRecord,
  required String nextRecord,
}) async {
  final username = sessionAccountForRecord(prefs, previousRecord);
  if (username == null) {
    await prefs.remove(sessionAccountBindingKey);
    return true;
  }
  return writeSessionAccountBinding(prefs, nextRecord, username);
}

Session? parseSessionRecord(String? record) {
  if (record == null) return null;
  final parts = record.split('|');
  if (parts.length != 3) return null;
  final expiresAt = int.tryParse(parts[2]);
  if (expiresAt == null) return null;
  try {
    return Session(
      accessToken: parts[0],
      refreshToken: parts[1],
      expiresAt: DateTime.fromMillisecondsSinceEpoch(expiresAt),
    );
  } on ArgumentError {
    return null;
  }
}

class SessionRecordStore {
  @visibleForTesting
  static bool fileLockEnabled = true;

  @visibleForTesting
  static Future<void> Function(File marker)? markerDeleteForTesting;

  @visibleForTesting
  static Future<void> Function(File marker, String contents)?
  markerWriteForTesting;

  @visibleForTesting
  static Future<void> Function(File claim)? recoveryClaimDeleteForTesting;

  static Future<void> _localQueue = Future<void>.value();

  static Future<bool> _tryClaimReleasedMarker({
    required File marker,
    required File claim,
    required String expectedContents,
    required String ownerToken,
    required SendPort ownerExitPort,
  }) async {
    var claimCreated = false;
    try {
      claim.createSync(exclusive: true);
      claimCreated = true;
    } on PathExistsException {
      String claimContents;
      try {
        claimContents = claim.readAsStringSync();
      } on PathNotFoundException {
        return false;
      }
      _PendingRecoveryClaim? abandonedClaim;
      if (claimContents.isNotEmpty) {
        String markerContents;
        try {
          markerContents = marker.readAsStringSync();
        } on PathNotFoundException {
          return false;
        }
        for (final pending in _pendingRecoveryClaims) {
          if (pending.claim.path == claim.path &&
              pending.ownerToken == claimContents) {
            abandonedClaim = pending;
            break;
          }
        }
        if (markerContents != '$_releasedMarkerPrefix$claimContents' &&
            abandonedClaim == null) {
          return false;
        }
      }
      try {
        claim.deleteSync();
        claim.createSync(exclusive: true);
        claimCreated = true;
      } on PathExistsException {
        return false;
      } on PathNotFoundException {
        return false;
      }
      if (abandonedClaim != null) {
        _pendingRecoveryClaims.remove(abandonedClaim);
        abandonedClaim.ownerExitPort.send(_recoveryClaimReleasedCommand);
        _disarmOwnerExitListenerWhenClean(abandonedClaim.ownerExitPort);
      }
    }
    if (!claimCreated) return false;

    ownerExitPort.send(_recoveryClaimedCommand);
    var markerCreated = false;
    try {
      claim.writeAsStringSync(ownerToken);
      String markerContents;
      try {
        markerContents = marker.readAsStringSync();
      } on PathNotFoundException {
        return false;
      }
      if (markerContents != expectedContents) return false;
      try {
        await _deleteMarker(marker);
      } on PathNotFoundException {
        return false;
      }
      try {
        marker.createSync(exclusive: true);
      } on PathExistsException {
        return false;
      }
      ownerExitPort.send(_markerAcquiredCommand);
      marker.writeAsStringSync(ownerToken);
      markerCreated = true;
      return true;
    } finally {
      if (!markerCreated) {
        final claimReleased = await _releaseRecoveryClaim(
          claim,
          ownerToken,
          ownerExitPort,
        );
        if (!claimReleased) {
          _rememberPendingRecoveryClaim(claim, ownerToken, ownerExitPort);
        }
      }
    }
  }

  static Future<_IsolateFileLock> _acquireIsolateLock({
    Future<void> Function()? afterMarkerCreated,
    void Function()? onMarkerAlreadyExists,
  }) async {
    final lockFile = File(
      '${Directory.systemTemp.path}/$_sessionLockFileName.$pid.held',
    );
    final recoveryClaim = File('${lockFile.path}.recovery');
    final ownerToken = '$pid-${DateTime.now().microsecondsSinceEpoch}';
    final readyPort = ReceivePort();
    await Isolate.spawn(_releaseLockWhenOwnerExits, [
      lockFile.path,
      ownerToken,
      recoveryClaim.path,
      readyPort.sendPort,
    ]);
    final ownerExitPort = await readyPort.first as SendPort;
    readyPort.close();
    Isolate.current.addOnExitListener(ownerExitPort, response: true);

    Future<_IsolateFileLock> finishAcquisition({File? claimedRecovery}) async {
      final claim = claimedRecovery;
      try {
        if (afterMarkerCreated != null) await afterMarkerCreated();
        final claimReleased = await _withMarkerGuard(
          () async =>
              claim == null ||
              await _releaseRecoveryClaim(claim, ownerToken, ownerExitPort),
        );
        return _IsolateFileLock(
          marker: lockFile,
          ownerToken: ownerToken,
          ownerExitPort: ownerExitPort,
          recoveryClaim: claimReleased ? null : claim,
        );
      } catch (operationError, operationStackTrace) {
        final claimReleased = await _withMarkerGuard(
          () async =>
              claim == null ||
              await _releaseRecoveryClaim(claim, ownerToken, ownerExitPort),
        );
        if (!claimReleased && claim != null) {
          _rememberPendingRecoveryClaim(claim, ownerToken, ownerExitPort);
        }
        try {
          await _withMarkerGuard(
            () => _removeMarkerOrMarkReleased(
              lockFile,
              ownerToken,
              ownerExitPort,
              allowEmpty: true,
              keepOwnerExitListener: !claimReleased,
            ),
          );
        } on _IncompleteMarkerCleanupException catch (cleanupError) {
          throw SessionRecordLockCleanupException(
            operationStarted: false,
            operationCompleted: false,
            cleanupError: cleanupError.cause,
            operationError: operationError,
          );
        }
        Error.throwWithStackTrace(operationError, operationStackTrace);
      }
    }

    while (true) {
      try {
        await _retryPendingReleasedMarkers();
        await _retryPendingRecoveryClaims();
      } catch (_) {
        _disarmOwnerExitListenerWhenClean(ownerExitPort);
        rethrow;
      }
      if (lockFile.existsSync()) onMarkerAlreadyExists?.call();

      late final ({
        bool acquired,
        bool retry,
        String? contents,
        File? claimedRecovery,
      })
      result;
      try {
        result = await _withMarkerGuard(() async {
          try {
            lockFile.createSync(exclusive: true);
          } on PathExistsException {
            String? contents;
            try {
              contents = lockFile.readAsStringSync();
            } on PathNotFoundException {
              return (
                acquired: false,
                retry: true,
                contents: null,
                claimedRecovery: null,
              );
            } on FileSystemException {
              return (
                acquired: false,
                retry: false,
                contents: null,
                claimedRecovery: null,
              );
            }

            if (contents.startsWith(_releasedMarkerPrefix) &&
                contents.length > _releasedMarkerPrefix.length) {
              final claimed = await _tryClaimReleasedMarker(
                marker: lockFile,
                claim: recoveryClaim,
                expectedContents: contents,
                ownerToken: ownerToken,
                ownerExitPort: ownerExitPort,
              );
              if (claimed) {
                return (
                  acquired: true,
                  retry: false,
                  contents: contents,
                  claimedRecovery: recoveryClaim,
                );
              }
            }

            if (contents.isEmpty) {
              try {
                lockFile.deleteSync();
                return (
                  acquired: false,
                  retry: true,
                  contents: contents,
                  claimedRecovery: null,
                );
              } on PathNotFoundException {
                return (
                  acquired: false,
                  retry: true,
                  contents: contents,
                  claimedRecovery: null,
                );
              } on FileSystemException catch (error) {
                _logLockCleanupFailure(error);
              }
            }

            return (
              acquired: false,
              retry: false,
              contents: contents,
              claimedRecovery: null,
            );
          }

          ownerExitPort.send(_markerAcquiredCommand);
          try {
            lockFile.writeAsStringSync(ownerToken);
          } catch (operationError) {
            try {
              await _removeMarkerOrMarkReleased(
                lockFile,
                ownerToken,
                ownerExitPort,
                allowEmpty: true,
              );
            } on _IncompleteMarkerCleanupException catch (cleanupError) {
              throw SessionRecordLockCleanupException(
                operationStarted: false,
                operationCompleted: false,
                cleanupError: cleanupError.cause,
                operationError: operationError,
              );
            }
            rethrow;
          }
          return (
            acquired: true,
            retry: false,
            contents: ownerToken,
            claimedRecovery: null,
          );
        });
      } catch (_) {
        _disarmOwnerExitListenerWhenClean(ownerExitPort);
        rethrow;
      }

      if (result.acquired) {
        return finishAcquisition(claimedRecovery: result.claimedRecovery);
      }
      if (result.retry) continue;

      if (result.contents != null &&
          result.contents!.startsWith(_releasedMarkerPrefix) &&
          result.contents!.length > _releasedMarkerPrefix.length) {
        onMarkerAlreadyExists?.call();
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  static Future<T> _withLock<T>(
    Future<T> Function() operation, {
    Future<void> Function()? afterMarkerCreated,
    void Function()? onMarkerAlreadyExists,
  }) async {
    final isolateLock = await _acquireIsolateLock(
      afterMarkerCreated: afterMarkerCreated,
      onMarkerAlreadyExists: onMarkerAlreadyExists,
    );
    RandomAccessFile? handle;
    var locked = false;
    var operationStarted = false;
    var operationCompleted = false;
    Object? operationError;
    try {
      final lockFile = File(
        '${Directory.systemTemp.path}/$_sessionLockFileName',
      );
      handle = await lockFile.open(mode: FileMode.append);
      await handle.lock(FileLock.blockingExclusive);
      locked = true;
      operationStarted = true;
      final result = await operation();
      operationCompleted = true;
      return result;
    } catch (error, stackTrace) {
      operationError = error;
      Error.throwWithStackTrace(error, stackTrace);
    } finally {
      try {
        if (handle != null) {
          try {
            if (locked) await handle.unlock();
          } finally {
            await handle.close();
          }
        }
      } finally {
        try {
          await isolateLock.release();
        } on _IncompleteMarkerCleanupException catch (error) {
          throw SessionRecordLockCleanupException(
            operationStarted: operationStarted,
            operationCompleted: operationCompleted,
            cleanupError: error.cause,
            operationError: operationError,
          );
        }
      }
    }
  }

  static Future<T> exclusive<T>(
    Future<T> Function(SharedPreferences prefs) operation,
  ) {
    if (!fileLockEnabled) {
      return () async {
        final prefs = await SharedPreferences.getInstance();
        await prefs.reload();
        return operation(prefs);
      }();
    }

    final previous = _localQueue;
    final released = Completer<void>();
    _localQueue = released.future;
    return (() async {
      await previous;
      try {
        return await _withLock(() async {
          final prefs = await SharedPreferences.getInstance();
          await prefs.reload();
          return await operation(prefs);
        });
      } finally {
        released.complete();
      }
    })();
  }
}

Future<void> prepareSessionOwnerTransfer(
  SharedPreferences prefs, {
  required String previousRecord,
  required String nextRecord,
}) async {
  final previousOwner = sessionOwnerFor(previousRecord);
  final nextOwner = sessionOwnerFor(nextRecord);
  if (previousOwner == null ||
      nextOwner == null ||
      prefs.getString(sessionOwnerKey) != previousOwner) {
    return;
  }

  final transfer = '$previousOwner|$nextOwner';
  final wrote = await prefs.setString(sessionOwnerTransferKey, transfer);
  if (!wrote) {
    await prefs.reload();
    if (prefs.getString(sessionOwnerTransferKey) != transfer) {
      throw StateError('The widget owner transfer could not be recorded.');
    }
  }
}

Future<void> repairSessionOwnerTransfer(
  SharedPreferences prefs, {
  required String storedRecord,
}) async {
  final transfer = prefs.getString(sessionOwnerTransferKey);
  if (transfer == null) return;

  final owners = transfer.split('|');
  if (owners.length != 2) {
    throw StateError('The widget owner transfer record is malformed.');
  }
  final previousOwner = owners[0];
  final nextOwner = owners[1];
  if (nextOwner != sessionOwnerFor(storedRecord)) {
    await prefs.remove(sessionOwnerTransferKey);
    return;
  }

  final currentOwner = prefs.getString(sessionOwnerKey);
  if (currentOwner == previousOwner) {
    final wrote = await prefs.setString(sessionOwnerKey, nextOwner);
    if (!wrote) {
      await prefs.reload();
      if (prefs.getString(sessionOwnerKey) != nextOwner) {
        throw StateError('Widget session ownership could not be updated.');
      }
    }
  } else if (currentOwner != nextOwner) {
    await prefs.remove(sessionOwnerTransferKey);
    return;
  }

  await prefs.remove(sessionOwnerTransferKey);
  await prefs.reload();
  if (prefs.getString(sessionOwnerTransferKey) != null) {
    throw StateError('The widget owner transfer could not be cleared.');
  }
}

@visibleForTesting
Future<T> runWithSessionRecordLockForTesting<T>(
  Future<T> Function() operation, {
  Future<void> Function()? afterMarkerCreated,
  void Function()? onMarkerAlreadyExists,
}) => SessionRecordStore._withLock(
  operation,
  afterMarkerCreated: afterMarkerCreated,
  onMarkerAlreadyExists: onMarkerAlreadyExists,
);

@visibleForTesting
Future<void> cleanSessionLockMarkerAfterOwnerExitForTesting(
  File marker,
  String ownerToken,
) => _deleteOwnedFileWhenOwnerExits(marker, ownerToken);

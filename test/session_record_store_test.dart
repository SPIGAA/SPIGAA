import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:spigaa/data/session_record_store.dart';

Future<void> _holdSessionLock(SendPort events) async {
  final releasePort = ReceivePort();
  events.send(releasePort.sendPort);
  var contentionReported = false;
  await runWithSessionRecordLockForTesting(
    () async {
      events.send('entered');
      await releasePort.first;
    },
    onMarkerAlreadyExists: () {
      if (contentionReported) return;
      contentionReported = true;
      events.send('contended');
    },
  );
  events.send('done');
  releasePort.close();
}

Future<void> _holdSessionLockUntilKilled(SendPort events) async {
  await runWithSessionRecordLockForTesting(() async {
    events.send('entered');
    await Completer<void>().future;
  });
}

Future<void> _holdWhileClaimingReleasedMarker(List<Object?> arguments) async {
  final events = arguments[0] as SendPort;
  final releasePort = ReceivePort();
  SessionRecordStore.markerDeleteForTesting = (marker) async {
    if ((await marker.readAsString()).startsWith('released:')) {
      final allowDelete = ReceivePort();
      events.send(['delete-gate', allowDelete.sendPort]);
      await allowDelete.first;
      allowDelete.close();
    }
    await marker.delete();
  };
  events.send('started');
  var contentionReported = false;
  await runWithSessionRecordLockForTesting(
    () async {
      events.send(['release-gate', releasePort.sendPort]);
      events.send('entered');
      await releasePort.first;
    },
    onMarkerAlreadyExists: () {
      if (contentionReported) return;
      contentionReported = true;
      events.send('contended');
    },
  );
  events.send('done');
  releasePort.close();
}

Future<void> _stopWorker(Isolate? worker, Completer<void> exited) async {
  if (worker == null) return;
  try {
    await exited.future.timeout(const Duration(seconds: 5));
  } on TimeoutException {
    worker.kill(priority: Isolate.immediate);
    await exited.future.timeout(const Duration(seconds: 5));
  }
}

void main() {
  test('exclusive session lock serializes separate isolates', () async {
    final firstEvents = ReceivePort();
    final firstEntered = Completer<void>();
    final firstDone = Completer<void>();
    SendPort? releaseFirst;
    firstEvents.listen((message) {
      if (message is SendPort) releaseFirst = message;
      if (message == 'entered') firstEntered.complete();
      if (message == 'done') firstDone.complete();
    });

    final secondEvents = ReceivePort();
    final secondEntered = Completer<void>();
    final secondContended = Completer<void>();
    final secondDone = Completer<void>();
    SendPort? releaseSecond;
    secondEvents.listen((message) {
      if (message is SendPort) releaseSecond = message;
      if (message == 'contended') secondContended.complete();
      if (message == 'entered') secondEntered.complete();
      if (message == 'done') secondDone.complete();
    });

    final firstExitedEvents = ReceivePort();
    final firstExited = Completer<void>();
    firstExitedEvents.listen((_) => firstExited.complete());
    final secondExitedEvents = ReceivePort();
    final secondExited = Completer<void>();
    secondExitedEvents.listen((_) => secondExited.complete());
    Isolate? firstWorker;
    Isolate? secondWorker;
    try {
      firstWorker = await Isolate.spawn(
        _holdSessionLock,
        firstEvents.sendPort,
        onExit: firstExitedEvents.sendPort,
      );
      await firstEntered.future.timeout(const Duration(seconds: 5));
      secondWorker = await Isolate.spawn(
        _holdSessionLock,
        secondEvents.sendPort,
        onExit: secondExitedEvents.sendPort,
      );
      await secondContended.future.timeout(const Duration(seconds: 5));
      expect(secondEntered.isCompleted, isFalse);
      releaseFirst!.send(null);
      await firstDone.future.timeout(const Duration(seconds: 5));
      await secondEntered.future.timeout(const Duration(seconds: 5));
      releaseSecond!.send(null);
      await secondDone.future.timeout(const Duration(seconds: 5));
    } finally {
      releaseFirst?.send(null);
      releaseSecond?.send(null);
      Object? cleanupError;
      StackTrace? cleanupStackTrace;
      try {
        await _stopWorker(firstWorker, firstExited);
      } catch (error, stackTrace) {
        cleanupError ??= error;
        cleanupStackTrace ??= stackTrace;
      }
      try {
        await _stopWorker(secondWorker, secondExited);
      } catch (error, stackTrace) {
        cleanupError ??= error;
        cleanupStackTrace ??= stackTrace;
      }
      try {
        await runWithSessionRecordLockForTesting(() async {}).timeout(const Duration(seconds: 5));
      } catch (error, stackTrace) {
        cleanupError ??= error;
        cleanupStackTrace ??= stackTrace;
      } finally {
        firstEvents.close();
        secondEvents.close();
        firstExitedEvents.close();
        secondExitedEvents.close();
      }
      if (cleanupError != null) {
        Error.throwWithStackTrace(cleanupError, cleanupStackTrace!);
      }
    }
  });

  test('lock is recoverable after the holding isolate exits', () async {
    final events = ReceivePort();
    final entered = Completer<void>();
    events.listen((message) {
      if (message == 'entered') entered.complete();
    });

    final holder = await Isolate.spawn(
      _holdSessionLockUntilKilled,
      events.sendPort,
    );
    try {
      await entered.future.timeout(const Duration(seconds: 5));
      holder.kill(priority: Isolate.immediate);
      await runWithSessionRecordLockForTesting(() async {}).timeout(const Duration(seconds: 5));
    } finally {
      holder.kill(priority: Isolate.immediate);
      events.close();
    }
  });

  test('failed marker deletion does not block a later acquisition', () async {
    var failNextDelete = true;
    SessionRecordStore.markerDeleteForTesting = (marker) async {
      if (failNextDelete) {
        failNextDelete = false;
        throw FileSystemException('synthetic delete failure', marker.path);
      }
      await marker.delete();
    };
    addTearDown(() => SessionRecordStore.markerDeleteForTesting = null);

    var operations = 0;
    await runWithSessionRecordLockForTesting(() async {
      operations++;
    }).timeout(const Duration(seconds: 5));
    await runWithSessionRecordLockForTesting(() async {
      operations++;
    }).timeout(const Duration(seconds: 5));

    expect(operations, 2);
  });

  test(
    'released marker with repeated deletion failures is retried later',
    () async {
      var deleteAttempts = 0;
      SessionRecordStore.markerDeleteForTesting = (marker) async {
        deleteAttempts++;
        if (deleteAttempts <= 2) {
          throw FileSystemException('synthetic delete failure', marker.path);
        }
        await marker.delete();
      };
      addTearDown(() => SessionRecordStore.markerDeleteForTesting = null);

      var operations = 0;
      final result = await runWithSessionRecordLockForTesting(() async {
        operations++;
        return 'committed';
      });
      expect(result, 'committed');

      await runWithSessionRecordLockForTesting(() async {
        operations++;
      }).timeout(const Duration(seconds: 5));

      expect(operations, 2);
      expect(deleteAttempts, 4);
    },
  );

  test(
    'marker cleanup retries when marking it released temporarily fails',
    () async {
      var writeAttempts = 0;
      SessionRecordStore.markerDeleteForTesting = (marker) async {
        throw FileSystemException('synthetic delete failure', marker.path);
      };
      SessionRecordStore.markerWriteForTesting = (marker, contents) async {
        writeAttempts++;
        if (writeAttempts == 1) {
          await marker.writeAsString('');
          throw FileSystemException('synthetic write failure', marker.path);
        }
        await marker.writeAsString(contents);
      };
      addTearDown(() {
        SessionRecordStore.markerDeleteForTesting = null;
        SessionRecordStore.markerWriteForTesting = null;
      });

      final result = await runWithSessionRecordLockForTesting(
        () async => 'committed',
      ).timeout(const Duration(seconds: 5));

      expect(result, 'committed');
      expect(writeAttempts, 2);

      SessionRecordStore.markerDeleteForTesting = null;
      SessionRecordStore.markerWriteForTesting = null;
      await runWithSessionRecordLockForTesting(() async {}).timeout(const Duration(seconds: 5));
    },
  );

  test('marker deletion is retried when release writes keep failing', () async {
    var deleteAttempts = 0;
    var writeAttempts = 0;
    SessionRecordStore.markerDeleteForTesting = (marker) async {
      deleteAttempts++;
      if (deleteAttempts < 3) {
        throw FileSystemException('synthetic delete failure', marker.path);
      }
      await marker.delete();
    };
    SessionRecordStore.markerWriteForTesting = (marker, _) async {
      writeAttempts++;
      await marker.writeAsString('');
      throw FileSystemException('synthetic write failure', marker.path);
    };
    addTearDown(() {
      SessionRecordStore.markerDeleteForTesting = null;
      SessionRecordStore.markerWriteForTesting = null;
    });

    final result = await runWithSessionRecordLockForTesting(
      () async => 'committed',
    ).timeout(const Duration(seconds: 5));

    expect(result, 'committed');
    expect(deleteAttempts, 3);
    expect(writeAttempts, 1);
    SessionRecordStore.markerDeleteForTesting = null;
    SessionRecordStore.markerWriteForTesting = null;
    await runWithSessionRecordLockForTesting(() async {}).timeout(const Duration(seconds: 5));
  });

  test(
    'persistent marker cleanup failure is bounded and recoverable',
    () async {
      var operations = 0;
      var deleteAttempts = 0;
      var writeAttempts = 0;
      SessionRecordStore.markerDeleteForTesting = (marker) async {
        deleteAttempts++;
        throw FileSystemException('persistent delete failure', marker.path);
      };
      SessionRecordStore.markerWriteForTesting = (marker, contents) async {
        writeAttempts++;
        throw FileSystemException('persistent write failure', marker.path);
      };
      addTearDown(() {
        SessionRecordStore.markerDeleteForTesting = null;
        SessionRecordStore.markerWriteForTesting = null;
      });

      await expectLater(
        runWithSessionRecordLockForTesting(() async {
          operations++;
          return 'committed';
        }).timeout(const Duration(seconds: 5)),
        throwsA(
          isA<SessionRecordLockCleanupException>()
              .having(
                (error) => error.operationStarted,
                'operationStarted',
                isTrue,
              )
              .having(
                (error) => error.operationCompleted,
                'operationCompleted',
                isTrue,
              ),
        ),
      );

      expect(operations, 1);
      expect(deleteAttempts, 6);
      expect(writeAttempts, 3);

      SessionRecordStore.markerDeleteForTesting = null;
      SessionRecordStore.markerWriteForTesting = null;
      expect(
        await runWithSessionRecordLockForTesting(() async => 'recovered')
            .timeout(const Duration(seconds: 5)),
        'recovered',
      );
    },
  );

  test(
    'recovery claim cleanup retries after a transient delete failure',
    () async {
      SessionRecordStore.markerDeleteForTesting = (marker) async {
        throw FileSystemException('synthetic delete failure', marker.path);
      };
      addTearDown(() {
        SessionRecordStore.markerDeleteForTesting = null;
        SessionRecordStore.recoveryClaimDeleteForTesting = null;
      });

      await runWithSessionRecordLockForTesting(() async {}).timeout(const Duration(seconds: 5));
      SessionRecordStore.markerDeleteForTesting = null;

      var claimDeleteAttempts = 0;
      SessionRecordStore.recoveryClaimDeleteForTesting = (claim) async {
        claimDeleteAttempts++;
        if (claimDeleteAttempts == 1) {
          throw FileSystemException(
            'synthetic claim delete failure',
            claim.path,
          );
        }
        claim.deleteSync();
      };

      await runWithSessionRecordLockForTesting(() async {}).timeout(const Duration(seconds: 5));
      expect(claimDeleteAttempts, 2);
    },
  );

  test(
    'persistent recovery claim deletion does not block a later exclusive call',
    () async {
      SharedPreferences.setMockInitialValues({});
      File? pendingClaim;
      SessionRecordStore.markerDeleteForTesting = (marker) async {
        throw FileSystemException('synthetic delete failure', marker.path);
      };
      addTearDown(() async {
        SessionRecordStore.markerDeleteForTesting = null;
        SessionRecordStore.recoveryClaimDeleteForTesting = null;
        if (pendingClaim?.existsSync() ?? false) pendingClaim!.deleteSync();
      });

      await SessionRecordStore.exclusive((prefs) async {});
      SessionRecordStore.markerDeleteForTesting = null;

      var claimDeleteAttempts = 0;
      SessionRecordStore.recoveryClaimDeleteForTesting = (claim) async {
        pendingClaim = claim;
        claimDeleteAttempts++;
        throw FileSystemException(
          'persistent synthetic claim delete failure',
          claim.path,
        );
      };

      final recovered = await SessionRecordStore.exclusive(
        (prefs) async => 'recovered',
      ).timeout(const Duration(seconds: 5));
      final later = await SessionRecordStore.exclusive((prefs) async => 'later')
          .timeout(const Duration(seconds: 5));

      expect(recovered, 'recovered');
      expect(later, 'later');
      expect(claimDeleteAttempts, greaterThan(0));
    },
  );

  test(
    'released marker and stale claim recover after filesystem access returns',
    () async {
      SharedPreferences.setMockInitialValues({});
      File? marker;
      File? claim;
      SessionRecordStore.markerDeleteForTesting = (file) async {
        marker = file;
        throw FileSystemException('synthetic marker failure', file.path);
      };
      addTearDown(() async {
        SessionRecordStore.markerDeleteForTesting = null;
        SessionRecordStore.recoveryClaimDeleteForTesting = null;
        if (claim?.existsSync() ?? false) claim!.deleteSync();
      });

      await runWithSessionRecordLockForTesting(() async {}).timeout(const Duration(seconds: 5));
      expect(marker!.readAsStringSync(), startsWith('released:'));

      SessionRecordStore.recoveryClaimDeleteForTesting = (file) async {
        claim = file;
        throw FileSystemException('synthetic claim failure', file.path);
      };
      await expectLater(
        SessionRecordStore.exclusive((prefs) async {}),
        throwsA(isA<FileSystemException>()),
      );
      expect(claim!.existsSync(), isTrue);
      expect(marker!.readAsStringSync(), startsWith('released:'));

      SessionRecordStore.markerDeleteForTesting = null;
      SessionRecordStore.recoveryClaimDeleteForTesting = null;
      final result = await SessionRecordStore.exclusive(
        (prefs) async => 'acquired',
      ).timeout(const Duration(seconds: 5));

      expect(result, 'acquired');
      expect(claim!.existsSync(), isFalse);
    },
  );

  test(
    'released marker takeover is exclusive among separate isolates',
    () async {
      var deleteAttempts = 0;
      SessionRecordStore.markerDeleteForTesting = (marker) async {
        deleteAttempts++;
        if (deleteAttempts <= 2) {
          throw FileSystemException('synthetic delete failure', marker.path);
        }
        await marker.delete();
      };
      addTearDown(() => SessionRecordStore.markerDeleteForTesting = null);

      await runWithSessionRecordLockForTesting(() async {});
      SessionRecordStore.markerDeleteForTesting = null;

      final firstEvents = ReceivePort();
      final firstStarted = Completer<void>();
      final firstEntered = Completer<void>();
      final firstDone = Completer<void>();
      final firstDeleteGate = Completer<SendPort>();
      final firstReleaseGate = Completer<SendPort>();
      final firstExitedEvents = ReceivePort();
      final firstExited = Completer<void>();
      firstExitedEvents.listen((_) => firstExited.complete());
      firstEvents.listen((message) {
        if (message == 'started') firstStarted.complete();
        if (message == 'entered') firstEntered.complete();
        if (message == 'done') firstDone.complete();
        if (message case ['delete-gate', final SendPort port]) {
          firstDeleteGate.complete(port);
        }
        if (message case ['release-gate', final SendPort port]) {
          firstReleaseGate.complete(port);
        }
      });

      final secondEvents = ReceivePort();
      final secondStarted = Completer<void>();
      final secondEntered = Completer<void>();
      final secondContended = Completer<void>();
      var secondDeleteStarted = false;
      final secondDeleteGate = Completer<SendPort>();
      final secondDone = Completer<void>();
      final secondReleaseGate = Completer<SendPort>();
      final secondExitedEvents = ReceivePort();
      final secondExited = Completer<void>();
      secondExitedEvents.listen((_) => secondExited.complete());
      secondEvents.listen((message) {
        if (message == 'started') secondStarted.complete();
        if (message == 'contended') secondContended.complete();
        if (message == 'entered') secondEntered.complete();
        if (message == 'done') secondDone.complete();
        if (message case ['delete-gate', final SendPort port]) {
          secondDeleteStarted = true;
          secondDeleteGate.complete(port);
        }
        if (message case ['release-gate', final SendPort port]) {
          secondReleaseGate.complete(port);
        }
      });

      Isolate? firstWorker;
      Isolate? secondWorker;
      try {
        firstWorker = await Isolate.spawn(_holdWhileClaimingReleasedMarker, [
          firstEvents.sendPort,
        ], onExit: firstExitedEvents.sendPort);
        await firstStarted.future.timeout(const Duration(seconds: 5));
        final allowFirstDelete = await firstDeleteGate.future.timeout(
          const Duration(seconds: 5),
        );
        secondWorker = await Isolate.spawn(_holdWhileClaimingReleasedMarker, [
          secondEvents.sendPort,
        ], onExit: secondExitedEvents.sendPort);
        await secondStarted.future.timeout(const Duration(seconds: 5));
        await secondContended.future.timeout(const Duration(seconds: 5));
        expect(secondDeleteStarted, isFalse);
        expect(secondEntered.isCompleted, isFalse);

        allowFirstDelete.send(null);
        final firstOwner = await Future.any([
          firstEntered.future.then((_) => 1),
          secondEntered.future.then((_) => 2),
        ]).timeout(const Duration(seconds: 5));
        await Future<void>.delayed(const Duration(milliseconds: 100));
        expect(
          firstOwner == 1 ? secondEntered.isCompleted : firstEntered.isCompleted,
          isFalse,
        );

        if (firstOwner == 1) {
          (await firstReleaseGate.future).send(null);
          await firstDone.future.timeout(const Duration(seconds: 5));
          await secondEntered.future.timeout(const Duration(seconds: 5));
          (await secondReleaseGate.future).send(null);
          await secondDone.future.timeout(const Duration(seconds: 5));
        } else {
          (await secondReleaseGate.future).send(null);
          await secondDone.future.timeout(const Duration(seconds: 5));
          await firstEntered.future.timeout(const Duration(seconds: 5));
          (await firstReleaseGate.future).send(null);
          await firstDone.future.timeout(const Duration(seconds: 5));
        }
      } finally {
        // Fire-and-forget cleanup: send release signals to isolate gates.
        // These are intentionally not awaited to avoid deadlocks if an isolate
        // fails to complete its gate (e.g., due to timeout).
        unawaited(firstDeleteGate.future.then((port) => port.send(null)));
        unawaited(secondDeleteGate.future.then((port) => port.send(null)));
        unawaited(firstReleaseGate.future.then((port) => port.send(null)));
        unawaited(secondReleaseGate.future.then((port) => port.send(null)));

        Object? cleanupError;
        StackTrace? cleanupStackTrace;
        try {
          await _stopWorker(firstWorker, firstExited);
        } catch (error, stackTrace) {
          cleanupError ??= error;
          cleanupStackTrace ??= stackTrace;
        }
        try {
          await _stopWorker(secondWorker, secondExited);
        } catch (error, stackTrace) {
          cleanupError ??= error;
          cleanupStackTrace ??= stackTrace;
        }
        try {
          await runWithSessionRecordLockForTesting(() async {}).timeout(const Duration(seconds: 5));
        } catch (error, stackTrace) {
          cleanupError ??= error;
          cleanupStackTrace ??= stackTrace;
        } finally {
          firstEvents.close();
          secondEvents.close();
          firstExitedEvents.close();
          secondExitedEvents.close();
        }
        if (cleanupError != null) {
          Error.throwWithStackTrace(cleanupError, cleanupStackTrace!);
        }
      }
    },
  );

  test(
    'marker deletion failure after acquisition error is recoverable',
    () async {
      var deleteAttempts = 0;
      SessionRecordStore.markerDeleteForTesting = (marker) async {
        deleteAttempts++;
        if (deleteAttempts <= 2) {
          throw FileSystemException('synthetic delete failure', marker.path);
        }
        await marker.delete();
      };
      addTearDown(() => SessionRecordStore.markerDeleteForTesting = null);

      await expectLater(
        runWithSessionRecordLockForTesting(
          () async {},
          afterMarkerCreated: () async {
            throw StateError('synthetic acquisition failure');
          },
        ),
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'message',
            'synthetic acquisition failure',
          ),
        ),
      );

      await runWithSessionRecordLockForTesting(() async {}).timeout(const Duration(seconds: 5));
      expect(deleteAttempts, 4);
    },
  );

  test('owner-exit cleanup preserves an empty replacement marker', () async {
    final marker = File(
      '${Directory.systemTemp.path}/spigaa-session-record.lock.$pid.test',
    );
    await marker.writeAsString('');
    addTearDown(() async {
      if (marker.existsSync()) await marker.delete();
    });

    await cleanSessionLockMarkerAfterOwnerExitForTesting(marker, 'old-owner');

    expect(marker.existsSync(), isTrue);
  });

  test(
    'an abandoned empty marker is recovered by the next acquisition',
    () async {
      final marker = File(
        '${Directory.systemTemp.path}/spigaa-session-record.lock.$pid.held',
      );
      await marker.writeAsString('');
      addTearDown(() async {
        if (marker.existsSync()) await marker.delete();
      });

      await runWithSessionRecordLockForTesting(() async {}).timeout(const Duration(seconds: 5));

      expect(marker.existsSync(), isFalse);
    },
  );
}

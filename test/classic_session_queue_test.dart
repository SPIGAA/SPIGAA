// Offline tests for the session-wide operation coordinator. These use plain
// Dart futures and the in-memory fake source: no WebView, network, or login.

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import 'package:student_portal/data/classic/classic.dart';
import 'package:student_portal/features/classic/classic_data_controller.dart';

import 'classic_fixtures.dart';

Future<void> _flush() async {
  for (var i = 0; i < 6; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  group('ClassicSessionCoordinator', () {
    test('serializes whole operations and keeps FIFO within a priority',
        () async {
      final events = <ClassicSessionEvent>[];
      final coordinator = ClassicSessionCoordinator(onEvent: events.add);
      final gate = Completer<void>();
      final order = <String>[];

      final first = coordinator.run('first', (_) => gate.future);
      await _flush();
      final second = coordinator.run('second', (_) async {
        order.add('second');
      });
      final third = coordinator.run('third', (_) async {
        order.add('third');
      });
      await _flush();

      expect(coordinator.currentLease?.label, 'first');
      expect(order, isEmpty);
      expect(coordinator.pendingCount, 2);

      gate.complete();
      await Future.wait<void>([first, second, third]);

      expect(order, ['second', 'third']);
      expect(
        events
            .where((e) => e.kind == ClassicSessionEventKind.acquired)
            .map((e) => e.label),
        ['first', 'second', 'third'],
      );
      expect(
        events
            .where((e) => e.kind == ClassicSessionEventKind.released)
            .map((e) => e.label),
        ['first', 'second', 'third'],
      );
      expect(coordinator.isBusy, isFalse);
      expect(coordinator.pendingCount, 0);
    });

    test('high priority overtakes queued normal and low work', () async {
      final coordinator = ClassicSessionCoordinator();
      final gate = Completer<void>();
      final order = <String>[];

      final held = coordinator.run('held', (_) => gate.future);
      await _flush();
      final low = coordinator.run(
        'background',
        (_) async => order.add('background'),
        priority: ClassicOperationPriority.low,
      );
      final normal = coordinator.run(
        'navigation',
        (_) async => order.add('navigation'),
      );
      final high = coordinator.run(
        'quiz',
        (_) async => order.add('quiz'),
        priority: ClassicOperationPriority.high,
      );
      await _flush();

      gate.complete();
      await Future.wait<void>([held, low, normal, high]);

      expect(order, ['quiz', 'navigation', 'background']);
    });

    test('aging promotes waiting work instead of starving it', () async {
      var now = DateTime.utc(2026, 1, 1);
      final coordinator = ClassicSessionCoordinator(
        aging: const Duration(seconds: 1),
        now: () => now,
      );
      final gate = Completer<void>();
      final order = <String>[];

      final held = coordinator.run('held', (_) => gate.future);
      await _flush();
      final aged = coordinator.run(
        'waiting navigation',
        (_) async => order.add('waiting navigation'),
      );
      now = now.add(const Duration(seconds: 2));
      final highOne = coordinator.run(
        'quiz one',
        (_) async => order.add('quiz one'),
        priority: ClassicOperationPriority.high,
      );
      final highTwo = coordinator.run(
        'quiz two',
        (_) async => order.add('quiz two'),
        priority: ClassicOperationPriority.high,
      );
      await _flush();

      gate.complete();
      await Future.wait<void>([held, aged, highOne, highTwo]);

      expect(order, [
        'waiting navigation',
        'quiz one',
        'quiz two',
      ]);
    });

    test('nested work reuses the owner lease; stale leases are rejected',
        () async {
      final coordinator = ClassicSessionCoordinator();
      late ClassicSessionLease outerLease;
      var nestedSawSameLease = false;

      await coordinator.run('outer', (lease) async {
        outerLease = lease;
        final nested = await coordinator.run(
          'nested',
          (inner) async {
            nestedSawSameLease = identical(inner, lease);
            expect(coordinator.currentLease, same(lease));
            return 42;
          },
          parentLease: lease,
        );
        expect(nested, 42);
        expect(coordinator.pendingCount, 0);
      });

      expect(nestedSawSameLease, isTrue);
      expect(coordinator.isBusy, isFalse);
      await expectLater(
        coordinator.run(
          'stale',
          (_) async => 0,
          parentLease: outerLease,
        ),
        throwsA(isA<ClassicLeaseViolationException>()),
      );
      expect(coordinator.isBusy, isFalse);
    });

    test('failures release ownership and are logged by type', () async {
      final events = <ClassicSessionEvent>[];
      final coordinator = ClassicSessionCoordinator(onEvent: events.add);

      await expectLater(
        coordinator.run('broken', (_) async => throw StateError('boom')),
        throwsA(isA<StateError>()),
      );

      expect(coordinator.isBusy, isFalse);
      final failed = events.singleWhere(
        (e) =>
            e.kind == ClassicSessionEventKind.failed && e.label == 'broken',
      );
      expect(failed.errorType, 'StateError');
      expect(failed.duration, isNotNull);
      expect(failed.priority, ClassicOperationPriority.normal);
      expect(
        events.where(
          (e) =>
              e.kind == ClassicSessionEventKind.released && e.label == 'broken',
        ),
        isEmpty,
      );

      var nextRan = false;
      await coordinator.run('after failure', (_) async => nextRan = true);
      expect(nextRan, isTrue);
    });

    test('pending operations can be canceled before acquisition', () async {
      final events = <ClassicSessionEvent>[];
      final coordinator = ClassicSessionCoordinator(onEvent: events.add);
      final gate = Completer<void>();
      var pendingRan = false;

      final held = coordinator.run('held', (_) => gate.future);
      await _flush();
      final handle = coordinator.schedule('pending', (_) async {
        pendingRan = true;
      });

      expect(handle.cancel(), isTrue);
      await expectLater(
        handle.future,
        throwsA(isA<ClassicOperationCanceledException>()),
      );
      expect(handle.isPending, isFalse);
      expect(handle.cancel(), isFalse);

      gate.complete();
      await held;
      await _flush();

      expect(pendingRan, isFalse);
      expect(
        events.where(
          (e) => e.kind == ClassicSessionEventKind.canceled,
        ).single.label,
        'pending',
      );
      expect(coordinator.pendingCount, 0);
    });

    test('suppression defers background work but never blocks user work',
        () async {
      final events = <ClassicSessionEvent>[];
      final coordinator = ClassicSessionCoordinator(onEvent: events.add);
      final gate = Completer<void>();
      var backgroundRan = false;

      final held = coordinator.run('held', (_) => gate.future);
      await _flush();
      final background = coordinator.run(
        'background navigation',
        (_) async => backgroundRan = true,
        priority: ClassicOperationPriority.low,
      );
      final guard = coordinator.suppressBackground('quiz attempt');
      await _flush();

      gate.complete();
      await held;
      final userWorkRan = Completer<void>();
      await coordinator.run(
        'quiz submission',
        (_) async => userWorkRan.complete(),
        priority: ClassicOperationPriority.high,
      );
      await _flush();

      expect(userWorkRan.isCompleted, isTrue);
      expect(backgroundRan, isFalse);
      expect(
        events.where(
          (e) =>
              e.kind == ClassicSessionEventKind.deferred &&
              e.label == 'background navigation',
        ),
        isNotEmpty,
      );

      expect(coordinator.cancelPendingBackground(), 1);
      await expectLater(
        background,
        throwsA(isA<ClassicOperationCanceledException>()),
      );
      guard.release();
      expect(coordinator.backgroundSuppressed, isFalse);
      expect(backgroundRan, isFalse);
    });

    test('cancelling a started job does not release its lease or stop it',
        () async {
      final coordinator = ClassicSessionCoordinator();
      final gate = Completer<void>();
      var finished = false;
      var nextRan = false;

      final handle = coordinator.schedule('started', (_) async {
        await gate.future;
        finished = true;
      });
      await _flush();

      expect(handle.isPending, isFalse);
      expect(handle.cancel(), isFalse);
      expect(coordinator.isBusy, isTrue);
      final next = coordinator.run('next', (_) async => nextRan = true);
      await _flush();
      expect(nextRan, isFalse);

      gate.complete();
      await handle.future;
      await next;
      expect(finished, isTrue);
      expect(nextRan, isTrue);
      expect(coordinator.isBusy, isFalse);
    });

    test('a sensitive context blocks normal work but keeps quiz work running',
        () async {
      final coordinator = ClassicSessionCoordinator();
      final guard = coordinator.suppressBackground(
        'quiz attempt',
        blockNormal: true,
      );
      var tabRan = false;
      var quizRan = false;

      final tab = coordinator.run('class tab 3', (_) async => tabRan = true);
      final quiz = coordinator.run(
        'quiz submit',
        (_) async => quizRan = true,
        priority: ClassicOperationPriority.high,
      );
      await _flush();

      expect(quizRan, isTrue);
      expect(tabRan, isFalse);
      expect(coordinator.pendingCount, 1);

      await quiz;
      guard.release();
      await tab;
      expect(tabRan, isTrue);
      expect(coordinator.sensitiveContextActive, isFalse);
    });

    test('non-interactive cancellation keeps already queued quiz work',
        () async {
      final coordinator = ClassicSessionCoordinator();
      final gate = Completer<void>();
      final held = coordinator.run('held', (_) => gate.future);
      await _flush();

      final outcomes = <String, Object?>{};
      final scheduled = <String>[
        for (final priority in [
          ClassicOperationPriority.low,
          ClassicOperationPriority.normal,
          ClassicOperationPriority.high,
        ])
          priority.name,
      ];
      final handles = [
        for (final priority in [
          ClassicOperationPriority.low,
          ClassicOperationPriority.normal,
          ClassicOperationPriority.high,
        ])
          coordinator.schedule(
            priority.name,
            (lease) async => outcomes[priority.name] = 'ran',
            priority: priority,
          ),
      ];

      // Attach listeners before cancellation: canceled futures complete with
      // an error synchronously and must not be left unhandled for a microtask.
      final canceled = handles
          .take(2)
          .map(
            (handle) => expectLater(
              handle.future,
              throwsA(isA<ClassicOperationCanceledException>()),
            ),
          )
          .toList();

      expect(coordinator.cancelPendingNonInteractive(), 2);
      gate.complete();
      await held;
      await handles.last.future;
      await Future.wait(canceled);

      expect(scheduled, ['low', 'normal', 'high']);
      expect(outcomes, {'high': 'ran'});
    });

    test('a throwing diagnostic listener cannot strand the session', () async {
      final coordinator = ClassicSessionCoordinator(onEvent: (_) {
        throw StateError('listener failed');
      });
      final order = <String>[];

      await coordinator.run('first', (_) async => order.add('first'));
      await coordinator.run('second', (_) async => order.add('second'));

      expect(order, ['first', 'second']);
      expect(coordinator.isBusy, isFalse);
      expect(coordinator.pendingCount, 0);
    });

    test('session invalidation bumps the generation and drops queued work',
        () async {
      final coordinator = ClassicSessionCoordinator();
      final generation = coordinator.sessionGeneration;
      final gate = Completer<void>();
      final held = coordinator.run(
        'live operation',
        (_) => gate.future,
        priority: ClassicOperationPriority.high,
      );
      await _flush();
      final pending = coordinator.schedule('deferred', (_) async => 'ran');

      coordinator.invalidateSession();

      expect(coordinator.sessionGeneration, generation + 1);
      await expectLater(
        pending.future,
        throwsA(isA<ClassicOperationCanceledException>()),
      );
      gate.complete();
      await held;
    });

    test('background guards are reference counted and release idempotently',
        () async {
      final coordinator = ClassicSessionCoordinator();
      final first = coordinator.suppressBackground('class detail');
      final second = coordinator.suppressBackground('quiz intro');

      first.release();
      first.release();
      expect(coordinator.backgroundSuppressed, isTrue);

      second.release();
      expect(coordinator.backgroundSuppressed, isFalse);
      second.release();
      expect(coordinator.backgroundSuppressed, isFalse);
    });
  });

  group('shared session wiring', () {
    test('all APIs built from one source share its coordinator', () {
      final coordinator = ClassicSessionCoordinator();
      final fake = FakeClassicSource(coordinator: coordinator);
      final first = ClassicApi(fake);
      final second = ClassicApi(fake);
      final explicit = ClassicApi(
        _NonHostSource(FakeClassicSource()),
        coordinator: coordinator,
      );

      expect(first.coordinator, same(coordinator));
      expect(second.coordinator, same(coordinator));
      expect(explicit.coordinator, same(coordinator));
      // A host already owns the queue: a second coordinator would split
      // ownership of one underlying SIGAA session.
      expect(
        () => ClassicApi(FakeClassicSource(), coordinator: coordinator),
        throwsArgumentError,
      );
    });

    test('production transport keeps its request-level serializer', () {
      final source = File(
        'lib/features/classic/classic_data_controller.dart',
      ).readAsStringSync();

      expect(source, contains('implements ClassicHtmlSource, ClassicSessionHost'));
      expect(source, contains('Future<T> _serializeRequests<T>'));
      expect(source, contains('_requestsBusy = gate.future'));
      expect(
        source,
        contains('_serializeRequests(() => _requestUnlocked'),
      );
    });

    test('detaching between requests cancels queued work', () async {
      final controller = ClassicDataController();
      final gate = Completer<void>();
      final held = controller.sessionCoordinator.run(
        'workflow between requests',
        (_) => gate.future,
        priority: ClassicOperationPriority.high,
      );
      await _flush();
      expect(controller.sessionCoordinator.isBusy, isTrue);

      final pending = controller.sessionCoordinator.schedule(
        'queued before detach',
        (_) async => 'should not run',
      );
      // No in-page request is in flight, but the workflow still owns a lease.
      // Detach must quarantine it instead of leaving queued work behind a
      // lease that can no longer make progress.
      controller.detach();

      await expectLater(
        pending.future,
        throwsA(isA<ClassicOperationCanceledException>()),
      );
      gate.complete();
      await held;
      expect(controller.sessionCoordinator.isBusy, isFalse);
      expect(
        await controller.sessionCoordinator.run('after detach', (_) async => 42),
        42,
      );
    });

    test('detach cancels deferred work even with no lease held', () async {
      final controller = ClassicDataController();
      final guard = controller.sessionCoordinator.suppressBackground('quiz');
      final pending = controller.sessionCoordinator.schedule(
        'deferred grade refresh',
        (_) async => 'ran',
        priority: ClassicOperationPriority.low,
      );
      await _flush();
      expect(pending.isPending, isTrue);

      controller.detach();
      guard.release();

      await expectLater(
        pending.future,
        throwsA(isA<ClassicOperationCanceledException>()),
      );
    });

    test('transport isolates result slots and bounds platform calls', () {
      final source = File(
        'lib/features/classic/classic_data_controller.dart',
      ).readAsStringSync();

      // A late response from a timed-out request must not overwrite the slot
      // a later operation is polling.
      expect(source, contains('window.__sigRequests[key]'));
      expect(source, contains('window.__sigByteRequests[key]'));
      expect(source, isNot(contains(RegExp(r'window\.__sigR\s*='))));
      expect(source, isNot(contains(RegExp(r'window\.__sigBR\s*='))));
      expect(source, contains('_platformCallTimeout'));
      expect(source, contains('_pollTimeout'));
      expect(source, contains('_sessionInvalid'));
      expect(source, contains('sessionCoordinator.isBusy'));
      expect(source, contains('exceeded its response deadline'));
      // Late callbacks from a detached view must not drive a replacement one.
      expect(source, contains('identical(_controller, controller)) _onPageFinished'));
      expect(source, contains('invalidateSession()'));
    });

    test('ambiguous state-changing posts disable further retries', () {
      final quiz = File(
        'lib/features/courses/quiz_attempt_screen.dart',
      ).readAsStringSync();
      final task = File(
        'lib/features/courses/task_delivery_screen.dart',
      ).readAsStringSync();

      expect(quiz, contains('_sendInDoubt'));
      expect(quiz, contains('!_sendInDoubt'));
      expect(task, contains('_submitInDoubt'));
      expect(task, contains('_submitInDoubt || file == null'));

      final images = File(
        'lib/features/courses/quiz_content.dart',
      ).readAsStringSync();
      expect(images, contains('coordinator.sessionGeneration'));
    });
  });
}

/// A source without a host, used to prove an explicit coordinator still works
/// for isolated non-host fixtures.
class _NonHostSource implements ClassicHtmlSource {
  _NonHostSource(this._inner);

  final ClassicHtmlSource _inner;

  @override
  Future<String> get(String path) => _inner.get(path);

  @override
  Future<Uint8List> getBytes(Uri url) => _inner.getBytes(url);

  @override
  Future<String> post(Uri action, Map<String, String> fields) =>
      _inner.post(action, fields);

  @override
  Future<String> postFields(
    Uri action,
    List<MapEntry<String, String>> fields,
  ) => _inner.postFields(action, fields);

  @override
  Future<Uint8List> postBytes(Uri action, Map<String, String> fields) =>
      _inner.postBytes(action, fields);

  @override
  Future<String> postMultipart(
    Uri action,
    Map<String, String> fields, {
    required String fileField,
    required String fileName,
    required Uint8List fileBytes,
  }) => _inner.postMultipart(
    action,
    fields,
    fileField: fileField,
    fileName: fileName,
    fileBytes: fileBytes,
  );
}

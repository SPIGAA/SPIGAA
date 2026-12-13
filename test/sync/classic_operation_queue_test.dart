// Tests for the logical-operation queue of the shared SIGAA WebView
// (plan §5): one operation at a time, priority order, no nested deadlock,
// cooperative cancellation and transport fencing states.

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';

import 'package:student_portal/data/sync/classic_operation_queue.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('single operation guarantee', () {
    test('two logical operations never overlap', () async {
      final queue = ClassicOperationQueue();
      var active = 0;
      var maxActive = 0;
      final release = Completer<void>();

      final first = queue.run<void>(
        label: 'first',
        priority: ClassicOperationPriority.user,
        body: (token) async {
          active++;
          maxActive = active > maxActive ? active : maxActive;
          await release.future;
          active--;
        },
      );
      // Let the first operation take the permit.
      await pumpEventQueue();

      final second = queue.run<void>(
        label: 'second',
        priority: ClassicOperationPriority.user,
        body: (token) async {
          active++;
          maxActive = active > maxActive ? active : maxActive;
          active--;
        },
      );
      await pumpEventQueue();

      // The second operation must still be waiting for the permit.
      expect(maxActive, 1);
      expect(queue.isRunning, isTrue);
      expect(queue.hasPending, isTrue);

      release.complete();
      await first;
      await second;
      expect(maxActive, 1);
      expect(queue.isIdle, isTrue);
    });

    test(
      'a queued operation starts only after the previous one finished',
      () async {
        final queue = ClassicOperationQueue();
        final order = <String>[];

        final first = queue.run<void>(
          label: 'first',
          priority: ClassicOperationPriority.user,
          body: (token) async {
            order.add('first-start');
            await Future<void>.delayed(const Duration(milliseconds: 10));
            order.add('first-end');
          },
        );
        final second = queue.run<void>(
          label: 'second',
          priority: ClassicOperationPriority.user,
          body: (token) async {
            order.add('second-start');
          },
        );

        await Future.wait([first, second]);
        expect(order, ['first-start', 'first-end', 'second-start']);
      },
    );
  });

  group('priority', () {
    test('a user operation overtakes a prefetch one', () async {
      final queue = ClassicOperationQueue();
      final order = <String>[];
      final release = Completer<void>();

      final blocking = queue.run<void>(
        label: 'blocking',
        priority: ClassicOperationPriority.foreground,
        body: (token) async {
          order.add('blocking-start');
          await release.future;
          order.add('blocking-end');
        },
      );
      await pumpEventQueue();

      final prefetch = queue.run<void>(
        label: 'prefetch',
        priority: ClassicOperationPriority.prefetch,
        body: (token) async {
          order.add('prefetch');
        },
      );
      final user = queue.run<void>(
        label: 'user',
        priority: ClassicOperationPriority.user,
        body: (token) async {
          order.add('user');
        },
      );
      final foreground = queue.run<void>(
        label: 'foreground',
        priority: ClassicOperationPriority.foreground,
        body: (token) async {
          order.add('foreground');
        },
      );
      await pumpEventQueue();

      release.complete();
      await Future.wait([blocking, prefetch, user, foreground]);

      expect(order, [
        'blocking-start',
        'blocking-end',
        'user',
        'foreground',
        'prefetch',
      ]);
    });

    test('equal priorities keep their arrival order', () async {
      final queue = ClassicOperationQueue();
      final order = <String>[];
      final release = Completer<void>();

      final blocking = queue.run<void>(
        label: 'blocking',
        priority: ClassicOperationPriority.user,
        body: (token) async {
          await release.future;
        },
      );
      await pumpEventQueue();

      final first = queue.run<void>(
        label: 'first',
        priority: ClassicOperationPriority.user,
        body: (token) async => order.add('first'),
      );
      final second = queue.run<void>(
        label: 'second',
        priority: ClassicOperationPriority.user,
        body: (token) async => order.add('second'),
      );
      await pumpEventQueue();

      release.complete();
      await Future.wait([blocking, first, second]);
      expect(order, ['first', 'second']);
    });
  });

  group('nesting', () {
    test('a nested acquisition runs inline instead of deadlocking', () async {
      final queue = ClassicOperationQueue();
      var nestedRan = false;

      final outer = queue.run<String>(
        label: 'outer',
        priority: ClassicOperationPriority.user,
        body: (token) async {
          final inner = await queue.run<String>(
            label: 'inner',
            priority: ClassicOperationPriority.user,
            body: (innerToken) async {
              nestedRan = true;
              return 'inner';
            },
          );
          return 'outer:$inner';
        },
      );

      expect(await outer, 'outer:inner');
      expect(nestedRan, isTrue);
      expect(queue.isIdle, isTrue);
    });

    test(
      'detached work is queued instead of running inside the operation',
      () async {
        final queue = ClassicOperationQueue();
        final order = <String>[];
        final release = Completer<void>();

        final outer = queue.run<void>(
          label: 'outer',
          priority: ClassicOperationPriority.user,
          body: (token) async {
            order.add('outer-start');
            unawaited(
              queue.runDetached(() async {
                await queue.run<void>(
                  label: 'detached-op',
                  priority: ClassicOperationPriority.user,
                  body: (innerToken) async => order.add('detached'),
                );
              }),
            );
            await release.future;
            order.add('outer-end');
          },
        );
        await pumpEventQueue();

        // The detached operation must not have run inside the outer one.
        expect(order, ['outer-start']);

        release.complete();
        await outer;
        await pumpEventQueue();
        expect(order, ['outer-start', 'outer-end', 'detached']);
      },
    );
  });

  group('cancellation', () {
    test('a cancelled operation reports itself as stale', () async {
      final queue = ClassicOperationQueue();
      final release = Completer<void>();
      ClassicOperationToken? token;

      final operation = queue.run<void>(
        label: 'long',
        priority: ClassicOperationPriority.user,
        body: (opToken) async {
          token = opToken;
          await release.future;
        },
      );
      await pumpEventQueue();

      expect(token!.isStale, isFalse);
      queue.beginRejecting();
      expect(token!.isStale, isTrue);
      expect(token!.isCancelled, isTrue);

      release.complete();
      await operation;
    });

    test('a stale operation cannot publish its result', () async {
      final queue = ClassicOperationQueue();
      var stale = false;
      var published = false;
      final release = Completer<void>();

      final operation = queue.run<void>(
        label: 'long',
        priority: ClassicOperationPriority.user,
        isStale: () => stale,
        body: (token) async {
          await release.future;
          if (token.isStale) return;
          published = true;
        },
      );
      await pumpEventQueue();

      stale = true;
      release.complete();
      await operation;

      expect(published, isFalse);
    });
  });

  group('transport health', () {
    test('no operation can start while the transport is unhealthy', () async {
      final queue = ClassicOperationQueue();
      queue.fence();

      expect(queue.isFenced, isTrue);
      expect(queue.isRefusing, isTrue);
      await expectLater(
        queue.run<void>(
          label: 'blocked',
          priority: ClassicOperationPriority.user,
          body: (token) async {},
        ),
        throwsA(isA<ClassicOperationUnhealthy>()),
      );
    });

    test('a fresh attach restores the queue', () async {
      final queue = ClassicOperationQueue();
      queue.fence();
      expect(queue.isFenced, isTrue);

      queue.resetAfterAttach();

      expect(queue.isFenced, isFalse);
      final result = await queue.run<String>(
        label: 'after-attach',
        priority: ClassicOperationPriority.user,
        body: (token) async => 'ok',
      );
      expect(result, 'ok');
    });

    test('a rejecting queue stays rejecting until it is resumed', () async {
      final queue = ClassicOperationQueue();
      queue.beginRejecting();

      await expectLater(
        queue.run<void>(
          label: 'blocked',
          priority: ClassicOperationPriority.user,
          body: (token) async {},
        ),
        throwsA(isA<ClassicOperationRejected>()),
      );

      // A fresh attach alone must not reopen a session transition.
      queue.resetAfterAttach();
      await expectLater(
        queue.run<void>(
          label: 'still-blocked',
          priority: ClassicOperationPriority.user,
          body: (token) async {},
        ),
        throwsA(isA<ClassicOperationRejected>()),
      );

      queue.resume();
      final result = await queue.run<String>(
        label: 'resumed',
        priority: ClassicOperationPriority.user,
        body: (token) async => 'ok',
      );
      expect(result, 'ok');
    });
  });

  group('exclusive access', () {
    test('an exclusive operation waits for the running one', () async {
      final queue = ClassicOperationQueue();
      final order = <String>[];
      final release = Completer<void>();

      final active = queue.run<void>(
        label: 'active',
        priority: ClassicOperationPriority.user,
        body: (token) async {
          order.add('active-start');
          await release.future;
          order.add('active-end');
        },
      );
      await pumpEventQueue();

      final exclusive = queue.runExclusive<void>(
        label: 'exclusive',
        waitTimeout: const Duration(seconds: 5),
        body: (token) async {
          order.add('exclusive');
        },
      );
      await pumpEventQueue();

      // The exclusive operation must not have run yet.
      expect(order, ['active-start']);

      release.complete();
      await active;
      await exclusive;
      expect(order, ['active-start', 'active-end', 'exclusive']);
    });

    test('an exclusive operation keeps new operations out', () async {
      final queue = ClassicOperationQueue();
      final order = <String>[];
      final release = Completer<void>();

      final exclusive = queue.runExclusive<void>(
        label: 'exclusive',
        waitTimeout: const Duration(seconds: 5),
        body: (token) async {
          order.add('exclusive-start');
          await release.future;
          order.add('exclusive-end');
        },
      );
      await pumpEventQueue();

      await expectLater(
        queue.run<void>(
          label: 'blocked',
          priority: ClassicOperationPriority.user,
          body: (token) async => order.add('blocked'),
        ),
        throwsA(isA<ClassicOperationRejected>()),
      );

      release.complete();
      await exclusive;
      expect(order, ['exclusive-start', 'exclusive-end']);
    });

    test('the queue works again after the exclusive operation', () async {
      final queue = ClassicOperationQueue();
      await queue.runExclusive<void>(
        label: 'exclusive',
        waitTimeout: const Duration(seconds: 5),
        body: (token) async {},
      );

      final result = await queue.run<String>(
        label: 'after',
        priority: ClassicOperationPriority.user,
        body: (token) async => 'ok',
      );
      expect(result, 'ok');
    });
  });

  group('draining', () {
    test('drain waits for the running operation', () async {
      final queue = ClassicOperationQueue();
      final release = Completer<void>();

      final operation = queue.run<void>(
        label: 'long',
        priority: ClassicOperationPriority.user,
        body: (token) async => release.future,
      );
      await pumpEventQueue();

      var drained = false;
      final drain = queue.drain(const Duration(seconds: 5)).then((value) {
        drained = value;
      });
      await pumpEventQueue();
      expect(drained, isFalse);

      release.complete();
      await operation;
      await drain;
      expect(drained, isTrue);
    });

    test('drain completes while the queue is rejecting', () async {
      final queue = ClassicOperationQueue();
      final release = Completer<void>();

      final operation = queue.run<void>(
        label: 'long',
        priority: ClassicOperationPriority.user,
        body: (token) async => release.future,
      );
      await pumpEventQueue();

      queue.beginRejecting();
      final drain = queue.drain(const Duration(seconds: 5));
      release.complete();
      await operation;

      expect(await drain, isTrue);
    });

    test(
      'a pending operation is dropped when the queue starts rejecting',
      () async {
        final queue = ClassicOperationQueue();
        final release = Completer<void>();

        final active = queue.run<void>(
          label: 'active',
          priority: ClassicOperationPriority.user,
          body: (token) async => release.future,
        );
        await pumpEventQueue();

        final pending = queue.run<void>(
          label: 'pending',
          priority: ClassicOperationPriority.user,
          body: (token) async {},
        );

        queue.beginRejecting();
        await expectLater(pending, throwsA(isA<ClassicOperationRejected>()));

        release.complete();
        await active;
      },
    );
  });
}

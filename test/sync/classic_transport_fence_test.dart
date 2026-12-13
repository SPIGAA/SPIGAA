// Tests for the transport fence: the queue drain, the transport-idle wait,
// and the poisoned-transport path (plan §5).

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:student_portal/data/classic/classic.dart';
import 'package:student_portal/data/sync/classic_operation_queue.dart';
import 'package:student_portal/data/sync/classic_transport_fence.dart';
import 'package:student_portal/features/classic/classic_content_controller.dart';
import 'package:student_portal/features/classic/classic_data_controller.dart';
import 'package:student_portal/state/app_state.dart';
import 'package:student_portal/state/classic_credentials.dart';

import '../cache/fake_cache_store.dart';
import '../classic_fixtures.dart';

/// A classic source whose portal request can be held open, so a logical
/// operation stays active for as long as the test needs.
class _BlockingClassicSource extends FakeClassicSource {
  final Completer<void> entered = Completer<void>();
  final Completer<void> release = Completer<void>();

  @override
  Future<String> get(String path) async {
    if (path == ClassicApi.portalPath) {
      if (!entered.isCompleted) entered.complete();
      await release.future;
    }
    return super.get(path);
  }
}

/// The secure-storage plugin never answers in the test environment.
class _NoopClassicCredentialsStore extends ClassicCredentialsStore {
  @override
  Future<void> clear() async {}

  @override
  Future<ClassicCredentials?> read() async => null;

  @override
  Future<void> save(String username, String password) async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('ClassicTransportFence', () {
    test('a quiet transport lets the fence succeed', () async {
      final queue = ClassicOperationQueue();
      var poisoned = false;
      final fence = ClassicTransportFence(
        queue: queue,
        transportIdle: (timeout) async {},
        poisonTransport: () async => poisoned = true,
      );

      final outcome = await fence.fence(
        drainTimeout: const Duration(seconds: 1),
        idleTimeout: const Duration(seconds: 1),
      );

      expect(outcome, ClassicFenceOutcome.clean);
      expect(poisoned, isFalse);
    });

    test('a queue drain timeout poisons the transport', () async {
      final queue = ClassicOperationQueue();
      final release = Completer<void>();
      var poisoned = false;

      final operation = queue.run<void>(
        label: 'stuck',
        priority: ClassicOperationPriority.user,
        body: (token) async => release.future,
      );
      await pumpEventQueue();

      final fence = ClassicTransportFence(
        queue: queue,
        transportIdle: (timeout) async {},
        poisonTransport: () async => poisoned = true,
      );

      final outcome = await fence.fence(
        drainTimeout: const Duration(milliseconds: 20),
        idleTimeout: const Duration(seconds: 1),
      );

      expect(outcome, ClassicFenceOutcome.poisoned);
      expect(poisoned, isTrue);
      expect(queue.isFenced, isTrue);

      release.complete();
      await operation;
    });

    test('a transport idle timeout poisons the transport', () async {
      final queue = ClassicOperationQueue();
      var poisoned = false;

      final fence = ClassicTransportFence(
        queue: queue,
        transportIdle: (timeout) => Future<void>.delayed(
          timeout,
          () => throw TimeoutException('transport did not settle', timeout),
        ),
        poisonTransport: () async => poisoned = true,
      );

      final outcome = await fence.fence(
        drainTimeout: const Duration(seconds: 1),
        idleTimeout: const Duration(milliseconds: 20),
      );

      expect(outcome, ClassicFenceOutcome.poisoned);
      expect(poisoned, isTrue);
      expect(queue.isFenced, isTrue);
    });

    test('the fence rejects new operations while it drains', () async {
      final queue = ClassicOperationQueue();
      final release = Completer<void>();

      final operation = queue.run<void>(
        label: 'stuck',
        priority: ClassicOperationPriority.user,
        body: (token) async => release.future,
      );
      await pumpEventQueue();

      final fence = ClassicTransportFence(
        queue: queue,
        transportIdle: (timeout) async {},
        poisonTransport: () async {},
      );

      final pending = fence.fence(
        drainTimeout: const Duration(seconds: 1),
        idleTimeout: const Duration(seconds: 1),
      );
      await pumpEventQueue();

      await expectLater(
        queue.run<void>(
          label: 'late',
          priority: ClassicOperationPriority.user,
          body: (token) async {},
        ),
        throwsA(isA<ClassicOperationRejected>()),
      );

      release.complete();
      await operation;
      await pending;
    });
  });

  group('transport idle', () {
    test('waits for an issued transport call', () async {
      final controller = ClassicDataController();
      final release = Completer<void>();
      final issued = Completer<void>();

      unawaited(
        controller.debugIssueTransportCall(() async {
          issued.complete();
          await release.future;
        }),
      );
      await issued.future;

      var idle = false;
      final wait = controller
          .transportIdle(timeout: const Duration(seconds: 5))
          .then((_) => idle = true);

      await pumpEventQueue();
      expect(idle, isFalse);

      release.complete();
      await wait;
      expect(idle, isTrue);
    });

    test('times out when the transport never settles', () async {
      final controller = ClassicDataController();
      final issued = Completer<void>();

      unawaited(
        controller.debugIssueTransportCall(() async {
          issued.complete();
          // Never completes: the transport stays busy.
          await Completer<void>().future;
        }),
      );
      await issued.future;

      await expectLater(
        controller.transportIdle(timeout: const Duration(milliseconds: 20)),
        throwsA(isA<TimeoutException>()),
      );
    });

    test('is immediate when nothing was issued', () async {
      final controller = ClassicDataController();
      await controller.transportIdle(timeout: const Duration(seconds: 1));
    });
  });

  group('AppState session transition', () {
    test(
      'logout during an active operation rejects new work and waits for it',
      () async {
        SharedPreferences.setMockInitialValues({});
        final queue = ClassicOperationQueue();
        final source = _BlockingClassicSource()
          ..onGet(ClassicApi.portalPath, fixture('portal.html'));
        final content = ClassicContentController(
          source: source,
          operationQueue: queue,
        );
        final state = AppState(
          operationQueue: queue,
          classicSourceOverride: source,
          classicContentOverride: content,
          classicCredentials: _NoopClassicCredentialsStore(),
          cacheStore: FakeCacheStore(),
        );

        // A WebView request is still in flight: the transport is busy even
        // though the logical operation may already have been released.
        final transportIssued = Completer<void>();
        final transportRelease = Completer<void>();
        unawaited(
          state.classicData.debugIssueTransportCall(() async {
            transportIssued.complete();
            await transportRelease.future;
          }),
        );
        await transportIssued.future;

        final load = content.refreshCourses();
        await source.entered.future;

        var logoutDone = false;
        final logout = state.logout().then((_) => logoutDone = true);
        await pumpEventQueue();

        // The queue refuses new work while the session ends...
        expect(queue.isRefusing, isTrue);
        // ...and the logout has not completed: the transport is still busy.
        expect(logoutDone, isFalse);

        // A new operation is dropped instead of running.
        await content.refreshNews();

        transportRelease.complete();
        source.release.complete();
        await load;
        await logout;

        expect(logoutDone, isTrue);
        expect(state.status, AppStatus.loggedOut);
        // The stale operation published nothing.
        expect(content.courses, isNull);

        state.dispose();
      },
    );

    test('a poisoned transport refuses every operation', () async {
      SharedPreferences.setMockInitialValues({});
      final queue = ClassicOperationQueue();
      final source = _BlockingClassicSource()
        ..onGet(ClassicApi.portalPath, fixture('portal.html'));
      final content = ClassicContentController(
        source: source,
        operationQueue: queue,
      );
      final state = AppState(
        operationQueue: queue,
        classicSourceOverride: source,
        classicContentOverride: content,
        classicCredentials: _NoopClassicCredentialsStore(),
        cacheStore: FakeCacheStore(),
      );

      queue.fence();
      expect(queue.isFenced, isTrue);

      // The content controller leaves the visible data untouched.
      await content.refreshCourses();
      expect(content.courses, isNull);

      await expectLater(
        queue.run<void>(
          label: 'blocked',
          priority: ClassicOperationPriority.user,
          body: (token) async {},
        ),
        throwsA(isA<ClassicOperationUnhealthy>()),
      );

      state.dispose();
    });

    test('a relink waits for active work and holds the transport', () async {
      SharedPreferences.setMockInitialValues({});
      final queue = ClassicOperationQueue();
      final source = _BlockingClassicSource()
        ..onGet(ClassicApi.portalPath, fixture('portal.html'));
      final content = ClassicContentController(
        source: source,
        operationQueue: queue,
      );
      final state = AppState(
        operationQueue: queue,
        classicSourceOverride: source,
        classicContentOverride: content,
        classicCredentials: _NoopClassicCredentialsStore(),
        cacheStore: FakeCacheStore(),
      );

      final load = content.refreshCourses();
      await source.entered.future;

      final relink = state.relinkClassic('student', 'password');
      await pumpEventQueue();

      // The relink has taken the transport exclusively: new operations are
      // refused while it waits for the active one.
      expect(queue.state, ClassicOperationQueueState.draining);
      await expectLater(
        queue.run<void>(
          label: 'blocked',
          priority: ClassicOperationPriority.user,
          body: (token) async {},
        ),
        throwsA(isA<ClassicOperationRejected>()),
      );

      source.release.complete();
      await load;
      // No WebView is attached in this test, so the relink itself fails —
      // what matters is that it ran only after the active operation settled.
      await relink;

      expect(queue.isIdle, isTrue);
      state.dispose();
    });
  });
}

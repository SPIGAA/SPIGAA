// The shared SIGAA WebView carries one logical operation at a time.
//
// Every JSF surface uses the queue owned by AppState, so a class detail,
// grades batch, quiz, task, or news detail cannot interleave with another
// operation on the same ViewState. The tests below use an in-memory transport
// that can hold one request open and records the maximum number of requests
// in flight. Synchronization is deterministic: tests wait on completers that
// the transport or the test completes, and widget tests advance only with
// explicit frame pumps.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:student_portal/data/auth_service.dart';
import 'package:student_portal/data/classic/classic.dart';
import 'package:student_portal/data/session.dart';
import 'package:student_portal/data/sync/classic_operation_queue.dart';
import 'package:student_portal/data/sync/classic_operation_runner.dart';
import 'package:student_portal/features/courses/class_detail_screen.dart';
import 'package:student_portal/features/courses/class_news_detail_screen.dart';
import 'package:student_portal/features/courses/principal_tab.dart';
import 'package:student_portal/features/courses/quiz_intro_screen.dart';
import 'package:student_portal/features/courses/task_submission_screen.dart';
import 'package:student_portal/models.dart';
import 'package:student_portal/state/app_state.dart';
import 'package:student_portal/state/classic_credentials.dart';

import '../cache/fake_cache_store.dart';
import '../classic_fixtures.dart';
import '../localized_app.dart';

const _submenuPath = '/sigaa/ensino/turma/consultar_turma.jsf';
const _gradeCoursePath = '/sigaa/portais/discente/turmas.jsf';
const _gradeReportPath = '/sigaa/ava/index.jsf';

/// One request suspended by the fake transport.
class _Hold {
  final Completer<void> entered = Completer<void>();
  final Completer<void> gate = Completer<void>();

  /// Lets the suspended request finish.
  void release() {
    if (!gate.isCompleted) gate.complete();
  }
}

/// A fixture transport that can hold a request open and detects overlap.
///
/// The fake deliberately does not serialize requests. If two logical
/// operations share the WebView at once, [maxConcurrent] grows beyond one.
class _GatedSource extends FakeClassicSource {
  final List<_Hold> _holds = <_Hold>[];
  final List<({int count, Completer<void> completer})> _completionWaiters =
      <({int count, Completer<void> completer})>[];

  /// Highest number of requests that were in flight at the same time.
  int maxConcurrent = 0;

  /// Number of requests that reached the transport.
  int requests = 0;

  int _inFlight = 0;
  int _completedRequests = 0;

  /// Holds the next request until the returned hold is released.
  _Hold holdNext() {
    final hold = _Hold();
    _holds.add(hold);
    return hold;
  }

  /// Waits until at least [count] requests have finished.
  Future<void> waitForCompletedRequests(int count) {
    if (_completedRequests >= count) return Future<void>.value();
    final completer = Completer<void>();
    _completionWaiters.add((count: count, completer: completer));
    return completer.future;
  }

  Future<T> _gated<T>(Future<T> Function() request) async {
    requests++;
    _inFlight++;
    if (_inFlight > maxConcurrent) maxConcurrent = _inFlight;
    try {
      final hold = _holds.isEmpty ? null : _holds.removeAt(0);
      if (hold != null) {
        if (!hold.entered.isCompleted) hold.entered.complete();
        await hold.gate.future;
      }
      return await request();
    } finally {
      _inFlight--;
      _completedRequests++;
      _completeWaiters();
    }
  }

  void _completeWaiters() {
    _completionWaiters.removeWhere((waiter) {
      if (_completedRequests < waiter.count) return false;
      waiter.completer.complete();
      return true;
    });
  }

  @override
  Future<String> get(String path) => _gated(() => super.get(path));

  // FakeClassicSource.post delegates to postFields, so this override counts
  // both entry points exactly once.
  @override
  Future<String> postFields(
    Uri action,
    List<MapEntry<String, String>> fields,
  ) => _gated(() => super.postFields(action, fields));
}

/// Avoids the secure-storage plugin, which never answers in a test binding.
class _StubCredentials extends ClassicCredentialsStore {
  @override
  Future<void> save(String username, String password) async {}

  @override
  Future<ClassicCredentials?> read() async => null;

  @override
  Future<void> clear() async {}
}

/// A login stub for state that needs the Meu IFSC side of AppState.
class _StubAuth extends AuthService {
  @override
  Future<Session> login(String username, String password) async => Session(
    accessToken: 'test-access',
    refreshToken: 'test-refresh',
    expiresAt: DateTime.now().add(const Duration(hours: 1)),
  );
}

/// A linked app state whose SIGAA pages come from [source].
AppState _linkedState(
  FakeClassicSource source, {
  ClassicOperationQueue? queue,
}) {
  SharedPreferences.setMockInitialValues({});
  final state = AppState(
    classicSourceOverride: source,
    operationQueue: queue,
    classicCredentials: _StubCredentials(),
    cacheStore: FakeCacheStore(),
  );
  state.classicLinked = true;
  addTearDown(state.dispose);
  return state;
}

/// A logged-in app state with an in-memory SIGAA transport.
Future<AppState> _loggedInState(
  FakeClassicSource source, {
  ClassicOperationQueue? queue,
}) async {
  SharedPreferences.setMockInitialValues({});
  final state = AppState(
    auth: _StubAuth(),
    client: _mockIfscClient(),
    classicSourceOverride: source,
    operationQueue: queue,
    classicCredentials: _StubCredentials(),
    cacheStore: FakeCacheStore(),
  )..classicLinked = true;
  addTearDown(state.dispose);
  await state.login('student', 'test');
  return state;
}

/// Answers the small set of Meu IFSC requests needed by [AppState.login].
http.Client _mockIfscClient() => MockClient((request) async {
  switch (request.url.path) {
    case '/user':
      return http.Response(
        '{"usuario":"student","nome":"Test","sobrenome":"Student",'
        '"email":"student@example.invalid"}',
        200,
      );
    case '/v1/matriculas':
      return http.Response(
        '[{"matricula":1001,"idDiscente":700001,'
        '"curso":"Sample course","ano":2026,"periodo":2}]',
        200,
      );
    case '/v1/horarios/700001':
      return http.Response('[]', 200);
    default:
      return http.Response('Unexpected Meu IFSC request', 500);
  }
});

CourseSection _fixtureSection() =>
    parseCourseSections(parseDocument(fixture('portal.html'))).first;

/// A source with the portal, class, and grade pages used by AppState.
_GatedSource _gradesSource() => _GatedSource()
  ..onGet(ClassicApi.portalPath, fixture('portal.html'))
  ..onGet(ClassicApi.coursesPath, fixture('turmas.html'))
  ..onPost(ClassicApi.portalPath, fixture('course_base.html'))
  ..onPost(_submenuPath, fixture('lessons.html'))
  ..onPost(
    _gradeCoursePath,
    fixture('course_base.html').replaceFirst(_submenuPath, _gradeReportPath),
  )
  ..onPost(_gradeReportPath, fixture('grades.html'));

/// Pumps frames until the shared queue has no active or pending operation.
Future<void> _pumpUntilQueueIdle(
  WidgetTester tester,
  ClassicOperationQueue queue,
) async {
  for (var frame = 0; frame < 5 && !queue.isIdle; frame++) {
    await tester.pump();
  }
  expect(queue.isIdle, isTrue);
}

/// A small navigation host used to prove that a pushed screen uses the queue.
class _NavigationHost extends StatelessWidget {
  const _NavigationHost({
    required this.api,
    required this.quiz,
    required this.runner,
  });

  final ClassicApi api;
  final Quiz quiz;
  final ClassicOperationRunner runner;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: FilledButton(
          onPressed: () {
            unawaited(
              Navigator.of(context).push<void>(
                MaterialPageRoute<void>(
                  builder: (_) =>
                      QuizIntroScreen(api: api, quiz: quiz, runner: runner),
                ),
              ),
            );
          },
          child: const Text('Open quiz'),
        ),
      ),
    );
  }
}

void main() {
  group('shared JSF surfaces', () {
    testWidgets('a class-detail load and a grades batch never overlap', (
      tester,
    ) async {
      // Login reaches the launcher-widget background refresh, which schedules
      // platform work on Android. Keep the test zone free of that timer.
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);

      final source = _gradesSource();
      final queue = ClassicOperationQueue();
      final state = await _loggedInState(source, queue: queue);

      final hold = source.holdNext();
      await pumpLocalized(
        tester,
        ClassDetailScreen(state: state, courseSection: _fixtureSection()),
        settle: false,
      );
      await hold.entered.future;

      final grades = state.refreshGrades();
      await tester.pump();

      expect(
        source.requests,
        1,
        reason: 'the grades batch must not touch the held transport',
      );
      expect(queue.hasPending, isTrue);

      hold.release();
      await grades;
      await pumpLocalized(tester, const SizedBox.shrink(), settle: false);
      await _pumpUntilQueueIdle(tester, queue);

      expect(state.grades, isNotEmpty);
      expect(
        source.maxConcurrent,
        1,
        reason: 'no two requests may share the WebView at the same time',
      );
      expect(queue.isIdle, isTrue);
    });

    testWidgets('a quiz intro and another JSF operation never overlap', (
      tester,
    ) async {
      final source = _GatedSource();
      final queue = ClassicOperationQueue();
      final runner = ClassicOperationRunner(queue);
      final api = ClassicApi(source);
      final quiz = parseQuizzes(
        parseDocument(fixture('quizzes.html')),
        api.origin,
      ).firstWhere((item) => item.openAnswersForm != null);
      source
        ..onGet(ClassicApi.portalPath, fixture('portal.html'))
        ..onPost(quiz.openAnswersForm!.action.path, fixture('quiz_intro.html'));

      final hold = source.holdNext();
      final blocker = runner.run<String>(
        label: 'jsf-blocker',
        body: (token) => source.get(ClassicApi.portalPath),
      );
      await hold.entered.future;

      await pumpLocalized(
        tester,
        QuizIntroScreen(api: api, quiz: quiz, runner: runner),
        settle: false,
      );
      await tester.pump();

      expect(source.requests, 1);
      expect(queue.hasPending, isTrue);

      hold.release();
      await blocker;
      await source.waitForCompletedRequests(2);
      await tester.pump();
      await _pumpUntilQueueIdle(tester, queue);

      expect(source.maxConcurrent, 1);
    });

    testWidgets('a task submission and another JSF operation never overlap', (
      tester,
    ) async {
      final source = _GatedSource();
      final queue = ClassicOperationQueue();
      final state = _linkedState(source, queue: queue);
      final runner = state.classicRunner;
      final api = ClassicApi(source);
      final task = parseTasks(
        parseDocument(fixture('tasks.html')),
        api.origin,
      ).firstWhere((item) => item.viewSubmissionForm != null);
      source
        ..onGet(ClassicApi.portalPath, fixture('portal.html'))
        ..onPost(
          task.viewSubmissionForm!.action.path,
          fixture('task_submission.html'),
        );

      final hold = source.holdNext();
      final blocker = runner.run<String>(
        label: 'jsf-blocker',
        body: (token) => source.get(ClassicApi.portalPath),
      );
      await hold.entered.future;

      await pumpLocalized(
        tester,
        TaskSubmissionScreen(state: state, api: api, task: task),
        settle: false,
      );
      await tester.pump();

      expect(source.requests, 1);
      expect(queue.hasPending, isTrue);

      hold.release();
      await blocker;
      await source.waitForCompletedRequests(2);
      await tester.pump();
      await _pumpUntilQueueIdle(tester, queue);

      expect(source.maxConcurrent, 1);
    });

    testWidgets('a class-news detail and another JSF operation never overlap', (
      tester,
    ) async {
      final source = _GatedSource();
      final queue = ClassicOperationQueue();
      final runner = ClassicOperationRunner(queue);
      final api = ClassicApi(source);
      final newsItem = parseCourseNews(
        parseDocument(fixture('news.html')),
        api.origin,
      ).firstWhere((item) => item.openForm != null);
      source
        ..onGet(ClassicApi.portalPath, fixture('portal.html'))
        ..onPost(newsItem.openForm!.action.path, fixture('news_detail.html'));

      final hold = source.holdNext();
      final blocker = runner.run<String>(
        label: 'jsf-blocker',
        body: (token) => source.get(ClassicApi.portalPath),
      );
      await hold.entered.future;

      await pumpLocalized(
        tester,
        ClassNewsDetailScreen(api: api, newsItem: newsItem, runner: runner),
        settle: false,
      );
      await tester.pump();

      expect(source.requests, 1);
      expect(queue.hasPending, isTrue);

      hold.release();
      await blocker;
      await source.waitForCompletedRequests(2);
      await tester.pump();
      await _pumpUntilQueueIdle(tester, queue);

      expect(source.maxConcurrent, 1);
    });

    testWidgets('a screen opened by navigation waits for the running work', (
      tester,
    ) async {
      final source = _GatedSource();
      final queue = ClassicOperationQueue();
      final state = _linkedState(source, queue: queue);
      final api = ClassicApi(source);
      final quiz = parseQuizzes(
        parseDocument(fixture('quizzes.html')),
        api.origin,
      ).firstWhere((item) => item.openAnswersForm != null);
      source
        ..onGet(ClassicApi.portalPath, fixture('portal.html'))
        ..onPost(quiz.openAnswersForm!.action.path, fixture('quiz_intro.html'));

      final hold = source.holdNext();
      final refresh = state.classicContent.refreshCourses();
      await hold.entered.future;

      await pumpLocalized(
        tester,
        _NavigationHost(api: api, quiz: quiz, runner: state.classicRunner),
        settle: false,
      );
      await tester.tap(find.text('Open quiz'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.byType(QuizIntroScreen), findsOneWidget);
      expect(
        source.requests,
        1,
        reason: 'the navigated screen must wait for the content operation',
      );
      expect(queue.hasPending, isTrue);

      hold.release();
      await refresh;
      await source.waitForCompletedRequests(2);
      await tester.pump();
      await _pumpUntilQueueIdle(tester, queue);

      expect(source.maxConcurrent, 1);
    });

    test('a nested acquisition runs inline instead of deadlocking', () async {
      final queue = ClassicOperationQueue();
      final runner = ClassicOperationRunner(queue);
      final order = <String>[];

      final outcome = await runner.run<String>(
        label: 'outer',
        body: (token) async {
          order.add('outer-start');
          final inner = await runner.run<String>(
            label: 'inner',
            body: (innerToken) async {
              order.add('inner');
              return 'inner-value';
            },
          );
          order.add('outer-end');
          return 'outer(${inner.value})';
        },
      );

      expect(outcome.skipped, isFalse);
      expect(outcome.value, 'outer(inner-value)');
      expect(order, ['outer-start', 'inner', 'outer-end']);
      expect(queue.isIdle, isTrue);
    });

    testWidgets('a disposed active screen does not publish a stale result', (
      tester,
    ) async {
      final source = _GatedSource()
        ..onPost(_submenuPath, fixture('lessons.html'));
      final queue = ClassicOperationQueue();
      final runner = ClassicOperationRunner(queue);
      final api = ClassicApi(source);

      final hold = source.holdNext();
      await pumpLocalized(
        tester,
        PrincipalTab(
          api: api,
          base: parseDocument(fixture('course_base.html')),
          runner: runner,
        ),
        settle: false,
      );
      await hold.entered.future;
      expect(source.requests, 1);

      await pumpLocalized(tester, const SizedBox.shrink(), settle: false);
      hold.release();
      await source.waitForCompletedRequests(1);
      await tester.pump();
      await _pumpUntilQueueIdle(tester, queue);

      expect(find.byType(PrincipalTab), findsNothing);
      expect(tester.takeException(), isNull);
      expect(source.requests, 1);
    });

    testWidgets('a screen disposed while queued issues no request', (
      tester,
    ) async {
      final source = _GatedSource()
        ..onGet(ClassicApi.portalPath, fixture('portal.html'))
        ..onPost(_submenuPath, fixture('lessons.html'));
      final queue = ClassicOperationQueue();
      final runner = ClassicOperationRunner(queue);
      final api = ClassicApi(source);

      final hold = source.holdNext();
      final blocker = runner.run<String>(
        label: 'running',
        body: (token) => source.get(ClassicApi.portalPath),
      );
      await hold.entered.future;

      await pumpLocalized(
        tester,
        PrincipalTab(
          api: api,
          base: parseDocument(fixture('course_base.html')),
          runner: runner,
        ),
        settle: false,
      );
      await tester.pump();

      expect(source.requests, 1);
      expect(queue.hasPending, isTrue);

      await pumpLocalized(tester, const SizedBox.shrink(), settle: false);
      hold.release();
      await blocker;
      await tester.pump();
      await _pumpUntilQueueIdle(tester, queue);

      expect(
        source.requests,
        1,
        reason: 'the disposed screen must not issue its queued request',
      );
      expect(tester.takeException(), isNull);
    });

    test(
      'cancelling drops queued work and suppresses the active result',
      () async {
        final queue = ClassicOperationQueue();
        final runner = ClassicOperationRunner(queue);
        final entered = Completer<void>();
        final release = Completer<void>();
        var activeSawStale = false;
        var published = false;

        final active = runner.run<String>(
          label: 'active',
          body: (token) async {
            entered.complete();
            await release.future;
            activeSawStale = token.isStale;
            return 'active-value';
          },
        );
        await entered.future;

        final direct = queue.run<String>(
          label: 'queued-direct',
          priority: ClassicOperationPriority.user,
          body: (token) async => 'never',
        );
        final directExpectation = expectLater(
          direct,
          throwsA(isA<ClassicOperationRejected>()),
        );
        final queued = runner.run<String>(
          label: 'queued-runner',
          body: (token) async => 'never',
        );

        queue.beginRejecting();
        await directExpectation;
        expect((await queued).skipped, isTrue);

        release.complete();
        final activeOutcome = await active;
        if (!activeOutcome.skipped) {
          published = activeOutcome.value == 'active-value';
        }

        expect(activeSawStale, isTrue);
        expect(published, isFalse);
        expect(activeOutcome.skipped, isTrue);
      },
    );

    test(
      'a screen operation is skipped while the session ends or is fenced',
      () async {
        final source = _GatedSource()
          ..onGet(ClassicApi.portalPath, fixture('portal.html'));
        final queue = ClassicOperationQueue();
        final runner = ClassicOperationRunner(queue);

        queue.beginRejecting();
        final rejecting = await runner.run<String>(
          label: 'screen',
          body: (token) => source.get(ClassicApi.portalPath),
        );
        expect(rejecting.skipped, isTrue);
        expect(source.requests, 0);

        queue.resume();
        queue.fence();
        final fenced = await runner.run<String>(
          label: 'screen',
          body: (token) => source.get(ClassicApi.portalPath),
        );
        expect(fenced.skipped, isTrue);
        expect(source.requests, 0);
      },
    );

    test('Meu IFSC HTTP stays outside the JSF queue', () async {
      final queue = ClassicOperationQueue();
      final runner = ClassicOperationRunner(queue);
      final entered = Completer<void>();
      final release = Completer<void>();
      var requests = 0;
      final auth = AuthService(
        client: MockClient((request) async {
          requests++;
          return http.Response('ok', 200);
        }),
      );

      final jsf = runner.run<void>(
        label: 'jsf',
        body: (token) async {
          entered.complete();
          await release.future;
        },
      );
      await entered.future;
      expect(queue.isRunning, isTrue);

      final busy = await auth.debugGet(
        Uri.parse('https://autenticador.ifsc.edu.br/ping'),
      );
      expect(busy.statusCode, 200);

      queue.fence();
      final fenced = await auth.debugGet(
        Uri.parse('https://autenticador.ifsc.edu.br/ping'),
      );
      expect(fenced.statusCode, 200);
      expect(requests, 2);

      release.complete();
      expect((await jsf).skipped, isTrue);
    });

    test(
      'priority and FIFO order are unchanged through the queue and runner',
      () async {
        final queueOrder = await _priorityOrder(throughRunner: false);
        final runnerOrder = await _priorityOrder(throughRunner: true);
        const expected = ['user', 'user-2', 'foreground', 'prefetch'];

        expect(queueOrder, expected);
        expect(runnerOrder, expected);
      },
    );
  });
}

/// Runs one priority scenario through either the queue or its runner.
Future<List<String>> _priorityOrder({required bool throughRunner}) async {
  final queue = ClassicOperationQueue();
  final runner = ClassicOperationRunner(queue);
  final entered = Completer<void>();
  final release = Completer<void>();
  final order = <String>[];

  Future<void> blockerBody(ClassicOperationToken token) async {
    entered.complete();
    await release.future;
  }

  final blocker = throughRunner
      ? runner.run<void>(label: 'blocker', body: blockerBody)
      : queue.run<void>(
          label: 'blocker',
          priority: ClassicOperationPriority.user,
          body: blockerBody,
        );
  await entered.future;

  if (throughRunner) {
    final outcomesFuture = Future.wait(<Future<ClassicOperationOutcome<void>>>[
      runner.run<void>(
        label: 'foreground',
        priority: ClassicOperationPriority.foreground,
        body: (token) async => order.add('foreground'),
      ),
      runner.run<void>(
        label: 'user',
        priority: ClassicOperationPriority.user,
        body: (token) async => order.add('user'),
      ),
      runner.run<void>(
        label: 'user-2',
        priority: ClassicOperationPriority.user,
        body: (token) async => order.add('user-2'),
      ),
      runner.run<void>(
        label: 'prefetch',
        priority: ClassicOperationPriority.prefetch,
        body: (token) async => order.add('prefetch'),
      ),
    ]);
    await Future<void>.value();
    release.complete();
    final outcomes = await outcomesFuture;

    expect(outcomes.every((outcome) => !outcome.skipped), isTrue);
  } else {
    final futures = <Future<void>>[
      queue.run<void>(
        label: 'foreground',
        priority: ClassicOperationPriority.foreground,
        body: (token) async => order.add('foreground'),
      ),
      queue.run<void>(
        label: 'user',
        priority: ClassicOperationPriority.user,
        body: (token) async => order.add('user'),
      ),
      queue.run<void>(
        label: 'user-2',
        priority: ClassicOperationPriority.user,
        body: (token) async => order.add('user-2'),
      ),
      queue.run<void>(
        label: 'prefetch',
        priority: ClassicOperationPriority.prefetch,
        body: (token) async => order.add('prefetch'),
      ),
    ];
    await Future<void>.value();
    release.complete();
    await Future.wait(futures);
  }

  await blocker;
  return List<String>.of(order);
}

// Quiz screens suppress background navigation without keeping a session lease
// while the user reads, answers, or confirms. All pages come from fixtures.

import 'dart:async';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:student_portal/data/classic/classic.dart';
import 'package:student_portal/features/courses/quiz_attempt_screen.dart';
import 'package:student_portal/features/courses/quiz_intro_screen.dart';
import 'package:student_portal/models.dart';

import 'classic_fixtures.dart';
import 'localized_app.dart';

Future<void> _frames(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
}

Quiz _fixtureQuiz(ClassicApi api) => parseQuizzes(
  parseDocument(fixture('quizzes.html')),
  api.origin,
).firstWhere((quiz) => quiz.canRespond);

QuizIntro _fixtureIntro(ClassicApi api) =>
    parseQuizIntro(parseDocument(fixture('quiz_intro.html')), api.origin);

void _serveQuizImage(FakeClassicSource fake) {
  fake.onGetBytes(
    'https://sigaa.ifsc.edu.br/shared/verImagem?salvar=false'
    '&idArquivo=4242&key=synthetic',
    Uint8List(0),
  );
}

void main() {
  testWidgets('intro suppresses background work without holding a lease', (
    tester,
  ) async {
    final events = <ClassicSessionEvent>[];
    final coordinator = ClassicSessionCoordinator(onEvent: events.add);
    final fake = FakeClassicSource(coordinator: coordinator);
    final api = ClassicApi(fake);
    final quiz = _fixtureQuiz(api);
    fake.onPost(quiz.openAnswersForm!.action.path, fixture('quiz_intro.html'));

    await pumpLocalized(tester, QuizIntroScreen(api: api, quiz: quiz));

    expect(find.byType(QuizIntroScreen), findsOneWidget);
    expect(coordinator.backgroundSuppressed, isTrue);
    expect(coordinator.currentLease, isNull);

    var backgroundRan = false;
    final background = coordinator.schedule(
      'background navigation',
      (_) async => backgroundRan = true,
      priority: ClassicOperationPriority.low,
    );
    final backgroundCanceled = background.future.then(
      (_) => false,
      onError: (Object error) => error is ClassicOperationCanceledException,
    );
    await _frames(tester);

    expect(background.isPending, isTrue);
    expect(backgroundRan, isFalse);
    expect(
      events.where(
        (e) =>
            e.kind == ClassicSessionEventKind.deferred &&
            e.label == 'background navigation',
      ),
      isNotEmpty,
    );

    expect(background.cancel(), isTrue);
    expect(await backgroundCanceled, isTrue);
  });

  testWidgets('active attempt cancels queued background work and keeps quiz work running',
      (tester) async {
    final events = <ClassicSessionEvent>[];
    final coordinator = ClassicSessionCoordinator(onEvent: events.add);
    final fake = FakeClassicSource(coordinator: coordinator);
    final api = ClassicApi(fake);
    final intro = _fixtureIntro(api);
    fake.onPost(intro.accessForm!.action.path, fixture('quiz_attempt.html'));
    _serveQuizImage(fake);

    // A test guard keeps the background job pending (deferred) until the
    // attempt screen initializes and cancels it. The quiz's own high-priority
    // load is unaffected by the guard.
    final guard = coordinator.suppressBackground('test screen');
    final background = coordinator.run(
      'background navigation',
      (_) async => throw StateError('background ran'),
      priority: ClassicOperationPriority.low,
    );
    final backgroundCanceled = background.then(
      (_) => false,
      onError: (Object error) => error is ClassicOperationCanceledException,
    );

    await pumpLocalized(
      tester,
      QuizAttemptScreen(api: api, intro: intro, title: 'Synthetic Quiz'),
    );
    await _frames(tester);

    expect(await backgroundCanceled, isTrue);
    expect(coordinator.backgroundSuppressed, isTrue);

    expect(find.byType(QuizAttemptScreen), findsOneWidget);
    expect(
      events
          .where(
            (e) =>
                e.kind == ClassicSessionEventKind.acquired &&
                e.label == 'quiz start attempt',
          ),
      isNotEmpty,
    );

    var interactiveRan = false;
    await coordinator.run(
      'user quiz action',
      (_) async => interactiveRan = true,
      priority: ClassicOperationPriority.high,
    );
    expect(interactiveRan, isTrue);
    expect(coordinator.currentLease, isNull);
    expect(coordinator.pendingCount, 0);

    guard.release();
  });

  testWidgets('accepting the disclosure re-reads the intro before starting', (
    tester,
  ) async {
    final fake = FakeClassicSource();
    final api = ClassicApi(fake);
    final quiz = _fixtureQuiz(api);
    const oldAction =
        'action="/sigaa/ava/QuestionarioTurma/visualizarQuestionario.jsf"';
    const freshPath =
        '/sigaa/ava/QuestionarioTurma/visualizarQuestionarioFresh.jsf';
    final oldIntro = fixture('quiz_intro.html');
    final freshIntro = oldIntro.replaceFirst(
      oldAction,
      'action="$freshPath"',
    );
    fake
      ..onPost(quiz.openAnswersForm!.action.path, oldIntro)
      ..onPost(quiz.openAnswersForm!.action.path, freshIntro)
      ..onPost(freshPath, fixture('quiz_attempt.html'));
    _serveQuizImage(fake);

    await pumpLocalized(tester, QuizIntroScreen(api: api, quiz: quiz));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Continuar tentativa'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Entendo e aceito'));
    // The attempt screen keeps an image spinner alive while cached bytes are
    // decoded; pumping frames is enough to observe the route and its POST.
    await _frames(tester);
    await _frames(tester);

    expect(find.byType(QuizAttemptScreen), findsOneWidget);
    expect(fake.log, contains('POST $freshPath'));
    expect(
      fake.log.where((entry) => entry == 'POST $freshPath').length,
      1,
      reason: 'the disclosed start must send the attempt POST only once',
    );
  });

  testWidgets('authenticated quiz images are cached per session', (
    tester,
  ) async {
    const imageLog = 'GET_BYTES /shared/verImagem';
    Future<void> frames() async {
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    Future<(ClassicApi, FakeClassicSource)> prepare(
      List<int> bytes,
    ) async {
      final fake = FakeClassicSource();
      final api = ClassicApi(fake);
      final intro = _fixtureIntro(api);
      fake
        ..onPost(intro.accessForm!.action.path, fixture('quiz_attempt.html'))
        ..onGetBytes(
          'https://sigaa.ifsc.edu.br/shared/verImagem?salvar=false'
          '&idArquivo=4242&key=synthetic',
          bytes,
        );
      return (api, fake);
    }

    final (firstApi, firstFake) = await prepare([1]);
    await pumpLocalized(
      tester,
      QuizAttemptScreen(
        key: const ValueKey('first-session'),
        api: firstApi,
        intro: _fixtureIntro(firstApi),
        title: 'A',
      ),
    );
    await frames();

    final (secondApi, secondFake) = await prepare([2]);
    await pumpLocalized(
      tester,
      QuizAttemptScreen(
        key: const ValueKey('second-session'),
        api: secondApi,
        intro: _fixtureIntro(secondApi),
        title: 'B',
      ),
    );
    await frames();

    expect(firstFake.log, contains(imageLog));
    expect(
      secondFake.log,
      contains(imageLog),
      reason: 'a different session must not reuse the first session bytes',
    );
  });

  testWidgets('leaving intro cancels a queued start before it posts', (
    tester,
  ) async {
    final events = <ClassicSessionEvent>[];
    final coordinator = ClassicSessionCoordinator(onEvent: events.add);
    final fake = FakeClassicSource(coordinator: coordinator);
    final api = ClassicApi(fake);
    final quiz = _fixtureQuiz(api);
    final intro = _fixtureIntro(api);
    final gate = Completer<void>();
    fake.onPost(quiz.openAnswersForm!.action.path, fixture('quiz_intro.html'));

    await pumpLocalized(
      tester,
      _DisposableIntro(api: api, quiz: quiz),
    );
    await _frames(tester);

    // Occupy the queue so the accepted start is still pending when the user
    // leaves the screen.
    final held = coordinator.run(
      'held quiz slot',
      (_) => gate.future,
      priority: ClassicOperationPriority.high,
    );
    await _frames(tester);

    await tester.tap(find.text('Continuar tentativa'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Entendo e aceito'));
    await _frames(tester);
    expect(
      events.where(
        (event) =>
            event.label == 'quiz disclosed start' &&
            event.kind == ClassicSessionEventKind.queued,
      ),
      isNotEmpty,
    );

    await tester.tap(find.text('Fechar intro'));
    await _frames(tester);

    gate.complete();
    await held;
    await tester.pumpAndSettle();

    expect(
      events.where(
        (event) =>
            event.label == 'quiz disclosed start' &&
            event.kind == ClassicSessionEventKind.canceled,
      ),
      isNotEmpty,
    );
    expect(
      fake.log.where(
        (entry) => entry == 'POST ${intro.accessForm!.action.path}',
      ),
      isEmpty,
      reason: 'a start that never acquired the lease must not reach SIGAA',
    );
  });
}

class _DisposableIntro extends StatefulWidget {
  const _DisposableIntro({required this.api, required this.quiz});

  final ClassicApi api;
  final Quiz quiz;

  @override
  State<_DisposableIntro> createState() => _DisposableIntroState();
}

class _DisposableIntroState extends State<_DisposableIntro> {
  bool _show = true;

  @override
  Widget build(BuildContext context) => Column(
    children: [
      ElevatedButton(
        onPressed: () => setState(() => _show = false),
        child: const Text('Fechar intro'),
      ),
      if (_show)
        Expanded(
          child: QuizIntroScreen(api: widget.api, quiz: widget.quiz),
        ),
    ],
  );
}

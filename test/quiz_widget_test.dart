// UI-level guards: the risk notice gates the counted attempt, and the final
// confirmation gates the send. Both use sanitized fixtures only.

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:student_portal/app/l10n.dart';
import 'package:student_portal/data/classic/classic.dart';
import 'package:student_portal/features/courses/quiz_attempt_screen.dart';
import 'package:student_portal/features/courses/quiz_intro_screen.dart';
import 'package:student_portal/features/courses/quiz_tile.dart';
import 'package:student_portal/models.dart';

import 'classic_fixtures.dart';
import 'localized_app.dart';

Quiz fixtureQuiz(ClassicApi api, {required bool respond}) => parseQuizzes(
  parseDocument(fixture('quizzes.html')),
  api.origin,
).firstWhere((quiz) => quiz.canRespond == respond);

QuizIntro fixtureIntro(ClassicApi api) =>
    parseQuizIntro(parseDocument(fixture('quiz_intro.html')), api.origin);

void _serveQuizImage(FakeClassicSource fake) {
  // 1x1 transparent PNG; the parser only needs the URL to render a placeholder.
  final bytes = Uint8List.fromList([
    137,
    80,
    78,
    71,
    13,
    10,
    26,
    10,
    0,
    0,
    0,
    13,
    73,
    72,
    68,
    82,
    0,
    0,
    0,
    1,
    0,
    0,
    0,
    1,
    8,
    6,
    0,
    0,
    0,
    31,
    21,
    196,
    137,
    0,
    0,
    0,
    13,
    73,
    68,
    65,
    84,
    8,
    215,
    99,
    248,
    207,
    192,
    240,
    31,
    0,
    5,
    0,
    1,
    255,
    137,
    153,
    61,
    29,
    0,
    0,
    0,
    0,
    73,
    69,
    78,
    68,
    174,
    66,
    96,
    130,
  ]);
  fake.onGetBytes(
    'https://sigaa.ifsc.edu.br/shared/verImagem?salvar=false'
    '&idArquivo=4242&key=synthetic',
    bytes,
  );
}

void main() {
  testWidgets('starting a counted attempt needs risk acceptance', (
    tester,
  ) async {
    final fake = FakeClassicSource();
    final api = ClassicApi(fake);
    final quiz = fixtureQuiz(api, respond: true);
    final intro = fixtureIntro(api);
    fake.onPost(quiz.openAnswersForm!.action.path, fixture('quiz_intro.html'));
    fake.onPost(intro.accessForm!.action.path, fixture('quiz_attempt.html'));
    _serveQuizImage(fake);

    await pumpLocalized(tester, QuizIntroScreen(api: api, quiz: quiz));

    expect(find.text('Continuar tentativa'), findsOneWidget);
    await tester.tap(find.text('Continuar tentativa'));
    await tester.pumpAndSettle();
    expect(find.text('Antes de começar'), findsOneWidget);
    expect(find.textContaining('não se responsabiliza'), findsOneWidget);
    expect(
      fake.log.where((entry) => entry.contains('visualizarQuestionario.jsf')),
      isEmpty,
    );

    await tester.tap(find.text('Cancelar'));
    await tester.pumpAndSettle();
    expect(find.byType(QuizAttemptScreen), findsNothing);
    expect(
      fake.log.where((entry) => entry.contains('visualizarQuestionario.jsf')),
      isEmpty,
    );

    await tester.tap(find.text('Continuar tentativa'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Entendo e aceito'));
    await tester.pumpAndSettle();

    expect(find.byType(QuizAttemptScreen), findsOneWidget);
    expect(fake.log, contains('POST ${intro.accessForm!.action.path}'));
  });

  testWidgets('send needs full answers and a final confirmation', (
    tester,
  ) async {
    final fake = FakeClassicSource();
    final api = ClassicApi(fake);
    final intro = fixtureIntro(api);
    final attemptPath = intro.accessForm!.action.path;
    final submitPath =
        'https://sigaa.ifsc.edu.br/sigaa/ava/QuestionarioTurma/'
        'formResponderQuestionario.jsf';
    fake.onPost(attemptPath, fixture('quiz_attempt.html'));
    fake.onPost(Uri.parse(submitPath).path, fixture('quiz_result.html'));
    _serveQuizImage(fake);

    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('pt'),
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: QuizAttemptScreen(
          api: api,
          intro: intro,
          title: 'Synthetic Quiz',
        ),
      ),
    );
    Future<void> frames() async {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
    }

    await frames();

    final sendButton = find.widgetWithText(FilledButton, 'Enviar respostas');
    expect(sendButton, findsOneWidget);
    expect(tester.widget<FilledButton>(sendButton).onPressed, isNull);

    await tester.tap(sendButton);
    await frames();
    expect(find.text('Enviar questionário?'), findsNothing);
    expect(
      fake.log.where(
        (entry) => entry.contains('formResponderQuestionario.jsf'),
      ),
      isEmpty,
    );

    await tester.ensureVisible(find.text('Synthetic option A'));
    await tester.tap(find.text('Synthetic option A'));
    await frames();
    await tester.ensureVisible(find.text('Synthetic statement A'));
    await tester.tap(find.text('Synthetic statement A'));
    await frames();
    await tester.ensureVisible(find.text('Synthetic statement B'));
    await tester.tap(find.text('Synthetic statement B'));
    await frames();
    await tester.drag(find.byType(ListView), const Offset(0, -900));
    await frames();
    final textField = find.byType(TextField);
    expect(textField, findsOneWidget);
    await tester.enterText(textField, 'Synthetic answer');
    await frames();
    expect(tester.widget<FilledButton>(sendButton).onPressed, isNotNull);

    await tester.tap(sendButton);
    await frames();
    expect(find.text('Enviar questionário?'), findsOneWidget);
    expect(find.textContaining('Você respondeu 3 de 3'), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, 'Cancelar'));
    await frames();
    expect(
      fake.log.where(
        (entry) => entry.contains('formResponderQuestionario.jsf'),
      ),
      isEmpty,
    );

    await tester.tap(sendButton);
    await frames();
    await tester.tap(find.widgetWithText(FilledButton, 'Enviar'));
    await frames();
    await frames();

    expect(find.text('Resultado enviado'), findsOneWidget);
    expect(find.text('100%'), findsOneWidget);
    expect(
      fake.log,
      contains(
        'POST /sigaa/ava/QuestionarioTurma/formResponderQuestionario.jsf',
      ),
    );
  });

  testWidgets('an unconfirmed submission cannot be sent twice', (tester) async {
    final fake = FakeClassicSource();
    final api = ClassicApi(fake);
    final intro = fixtureIntro(api);
    final submitPath =
        '/sigaa/ava/QuestionarioTurma/formResponderQuestionario.jsf';
    fake
      ..onPost(intro.accessForm!.action.path, fixture('quiz_attempt.html'))
      // SIGAA did not confirm: the question page came back again. The send may
      // still have been recorded, so the UI must not offer another POST.
      ..onPost(submitPath, fixture('quiz_attempt.html'));
    _serveQuizImage(fake);

    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('pt'),
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: QuizAttemptScreen(
          api: api,
          intro: intro,
          title: 'Synthetic Quiz',
        ),
      ),
    );
    Future<void> frames() async {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
    }

    await frames();
    await tester.ensureVisible(find.text('Synthetic option A'));
    await tester.tap(find.text('Synthetic option A'));
    await frames();
    await tester.ensureVisible(find.text('Synthetic statement A'));
    await tester.tap(find.text('Synthetic statement A'));
    await frames();
    await tester.ensureVisible(find.text('Synthetic statement B'));
    await tester.tap(find.text('Synthetic statement B'));
    await frames();
    await tester.drag(find.byType(ListView), const Offset(0, -900));
    await frames();
    await tester.enterText(find.byType(TextField), 'Synthetic answer');
    await frames();

    final sendButton = find.widgetWithText(FilledButton, 'Enviar respostas');
    await tester.tap(sendButton);
    await frames();
    await tester.tap(find.widgetWithText(FilledButton, 'Enviar'));
    await frames();

    int submitPosts() =>
        fake.log.where((entry) => entry == 'POST $submitPath').length;
    expect(submitPosts(), 1);
    expect(
      tester.widget<FilledButton>(sendButton).onPressed,
      isNull,
      reason: 'an in-doubt submit must not be offered again',
    );
  });

  testWidgets('an answered row still opens answering while attempts remain', (
    tester,
  ) async {
    final api = ClassicApi(FakeClassicSource());
    final answered = fixtureQuiz(api, respond: false);
    final open = fixtureQuiz(api, respond: true);
    final quiz = Quiz(
      title: answered.title,
      startText: answered.startText,
      endText: answered.endText,
      submitted: true,
      canRespond: true,
      isPastDeadline: false,
      status: QuizStatus.answered,
      viewAnswersForm: answered.viewAnswersForm,
      openAnswersForm: open.openAnswersForm,
    );
    final actions = <String>[];

    await pumpLocalized(
      tester,
      Scaffold(
        body: QuizTile(
          item: quiz,
          onTap: () => actions.add('answer'),
          onSecondaryAction: () => actions.add('result'),
          secondaryLabel: 'Ver resposta submetida',
        ),
      ),
    );

    expect(find.text('Ver resposta submetida'), findsOneWidget);
    await tester.tap(find.text(quiz.title));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Ver resposta submetida'));
    await tester.pumpAndSettle();
    expect(actions, ['answer', 'result']);
  });
}

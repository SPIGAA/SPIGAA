// Classic SIGAA parsers are tested offline with synthetic HTML fixtures.
// Assertions focus on successful parsing and returned-data shape, not on any
// account's current portal values.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:student_portal/data/classic/classic.dart';
import 'package:student_portal/models.dart';

String fixture(String name) =>
    File('test/fixtures/classic/$name').readAsStringSync();

final origin = Uri.parse('https://sigaa.ifsc.edu.br');

void main() {
  group('jsf command links', () {
    test('parses a synthetic portal onclick (typeof-wrapper, empty third arg)', () {
      final doc = parseDocument(fixture('portal.html'));
      const onclick =
          "if(typeof jsfcljs == 'function'){jsfcljs(document.getElementById("
          "'form_acessarTurmaVirtual'),{'form_acessarTurmaVirtual:turmaVirtual'"
          ":'form_acessarTurmaVirtual:turmaVirtual'},'');}return false";
      final form = parseCommandLink(doc, onclick, origin);

      expect(
        form.action.toString(),
        'https://sigaa.ifsc.edu.br/sigaa/portais/discente/discente.jsf',
      );
      expect(form.fields['idTurma'], isNotEmpty);
      expect(form.fields['javax.faces.ViewState'], isNotEmpty);
      expect(form.fields['form_acessarTurmaVirtual:turmaVirtual'], isNotEmpty);
    });

    test('parses the bare jsfcljs(...,false) shape', () {
      final doc = parseDocument(fixture('course_base.html'));
      final form = parseCommandLink(
        doc,
        "jsfcljs(document.getElementById('formMenuTurma'),"
        "{'formMenuTurma:noticias':'formMenuTurma:noticias'},false)",
        origin,
      );
      expect(form.fields['formMenuTurma:noticias'], isNotEmpty);
      expect(form.fields['javax.faces.ViewState'], isNotEmpty);
    });

    test('rejects onclicks without a jsfcljs form id', () {
      final doc = parseDocument(fixture('course_base.html'));
      expect(
        () => parseCommandLink(doc, "alert('hi')", origin),
        throwsA(isA<ClassicFormatException>()),
      );
    });

    test('rejects references to a form that is not on the page', () {
      final doc = parseDocument(fixture('course_base.html'));
      expect(
        () => parseCommandLink(
          doc,
          "jsfcljs(document.getElementById('nope'),{'a':'b'},false)",
          origin,
        ),
        throwsA(isA<ClassicFormatException>()),
      );
    });
  });

  group('portal (synthetic fixture)', () {
    late dynamic doc;

    setUp(() => doc = parseDocument(fixture('portal.html')));

    test('courses table carries every enrolled class', () {
      final courseSections = parseCourseSections(doc);
      expect(courseSections, isNotEmpty);
      expect(
        courseSections.every(
          (section) =>
              section.courseSectionId.trim().isNotEmpty &&
              section.name.trim().isNotEmpty &&
              (section.location == null ||
                  section.location!.trim().isNotEmpty) &&
              (section.scheduleText == null ||
                  section.scheduleText!.trim().isNotEmpty),
        ),
        isTrue,
      );
    });

    test('open form resolves with the selected row id', () {
      final courseSections = parseCourseSections(doc);
      final target = courseSections.last;
      final form = parseCourseSectionOpenForm(
        doc,
        target.courseSectionId,
        origin,
      );

      expect(form.fields['idTurma'], target.courseSectionId);
      expect(
        form.action.toString(),
        'https://sigaa.ifsc.edu.br/sigaa/portais/discente/discente.jsf',
      );
      expect(form.fields.containsKey('javax.faces.ViewState'), isTrue);
    });

    test('selects the requested row when synthetic form IDs repeat', () {
      final duplicateRows = parseDocument('''
        <table><tbody>
          <tr><td><form id="duplicateForm" action="/open">
            <input name="idTurma" value="fixture-section-a" />
            <a onclick="jsfcljs(document.getElementById('duplicateForm'),{'duplicateForm:open':'a'},false)">A</a>
          </form></td></tr>
          <tr><td><form id="duplicateForm" action="/open">
            <input name="idTurma" value="fixture-section-b" />
            <a onclick="jsfcljs(document.getElementById('duplicateForm'),{'duplicateForm:open':'b'},false)">B</a>
          </form></td></tr>
        </tbody></table>
      ''');

      final form = parseCourseSectionOpenForm(
        duplicateRows,
        'fixture-section-b',
        origin,
      );

      expect(form.fields['idTurma'], 'fixture-section-b');
    });

    test(
      'academic summary parses indices, integralization, and detail form',
      () {
        final summary = parseAcademicSummary(doc, origin);

        expect(summary.indices, isNotEmpty);
        expect(
          summary.indices.every(
            (index) =>
                index.acronym.trim().isNotEmpty &&
                index.title.trim().isNotEmpty &&
                index.value.trim().isNotEmpty,
          ),
          isTrue,
        );

        final integralization = summary.integralization;
        expect(integralization, isNotNull);
        expect(integralization!.percentComplete, inInclusiveRange(0, 100));
        expect(integralization.percentText, isNotEmpty);
        expect(integralization.pendingRequiredHours, isNotEmpty);
        expect(integralization.pendingElectiveHours, isNotEmpty);
        expect(integralization.totalCurriculumHours, isNotEmpty);

        final detailForm = summary.indicesDetailForm;
        expect(detailForm, isNotNull);
        expect(
          detailForm!.action,
          origin.replace(path: '/sigaa/portais/discente/discente.jsf'),
        );
        expect(detailForm.fields.values, isNotEmpty);
        expect(detailForm.fields['javax.faces.ViewState'], isNotEmpty);
      },
    );

    test('unknown idTurma is rejected', () {
      expect(
        () => parseCourseSectionOpenForm(
          doc,
          'missing-synthetic-section',
          origin,
        ),
        throwsA(isA<ClassicFormatException>()),
      );
    });

    test('news come from the embedded fcontent arrays', () {
      final items = parsePortalNews(fixture('portal.html'));
      expect(items, isNotEmpty);
      expect(
        items.every(
          (item) =>
              item.id.trim().isNotEmpty &&
              item.title.trim().isNotEmpty &&
              item.description.trim().isNotEmpty,
        ),
        isTrue,
      );
    });

    test('news detail keeps the full story, date and external link', () {
      final detail = parsePortalNewsDetail(
        parseDocument(fixture('portal_news_detail.html')),
      );
      expect(
        detail.content,
        contains('Rest of the story that the preview cut off.'),
      );
      expect(detail.content, isNot(contains('Synthetic portal notice')));
      expect(detail.date, DateTime(2026, 10, 6, 11, 43));
      expect(detail.dateText, contains('06/10/2026'));
      expect(detail.link.toString(), contains('ifsc.edu.br/web/noticias'));
    });

    test('news detail without the news box is rejected', () {
      expect(
        () =>
            parsePortalNewsDetail(parseDocument('<html><body></body></html>')),
        throwsA(isA<ClassicFormatException>()),
      );
    });

    test('activities return structured records from the portal fixture', () {
      final antes = parseActivities(doc, now: DateTime(2026, 9, 1));
      expect(antes, isNotEmpty);
      expect(
        antes.every(
          (activity) =>
              activity.courseName.trim().isNotEmpty &&
              activity.type.trim().isNotEmpty &&
              activity.title.trim().isNotEmpty &&
              activity.dateText.trim().isNotEmpty &&
              activity.date != null,
        ),
        isTrue,
      );
    });
  });

  group('activities (shapes)', () {
    String page(String corpo) =>
        '<html><body><div id="avaliacao-portal" class="simple-panel">'
        '<h4> Minhas atividades </h4><table><thead><tr>'
        '<th></th><th>Data</th><th>Atividade</th></tr></thead>'
        '<tbody>$corpo</tbody></table></div></body></html>';

    String row({
      String date = '05/10/2026 19:00',
      String img = '',
      String small = 'FÍSICA I<br><strong>Tarefa:</strong> Relatório 1',
    }) =>
        '<tr class="odd">'
        '<td style="text-align:center;">$img</td>'
        '<td><font color="gray">$date</font></td>'
        '<td><small><font color="gray">$small</font></small></td>'
        '</tr>';

    test('a check mark means done even with a far-future date', () {
      final doc = parseDocument(
        page(
          row(date: '05/10/2099', img: '<img src="/sigaa/img/check.png" />'),
        ),
      );
      final a = parseActivities(doc, now: DateTime(2000, 1, 1)).single;
      expect(a.completed, isTrue);
      expect(a.date, DateTime(2099, 10, 5));
    });

    test('a cell with a time counts exactly that instant', () {
      final doc = parseDocument(page(row())); // 05/10/2026 19:00
      final antes = parseActivities(doc, now: DateTime(2026, 10, 5, 18, 59));
      expect(antes.single.completed, isFalse);
      expect(antes.single.date, DateTime(2026, 10, 5, 19, 0));

      final naHora = parseActivities(doc, now: DateTime(2026, 10, 5, 19, 0));
      expect(naHora.single.completed, isTrue);
    });

    test('only the first colon separates type from title', () {
      final doc = parseDocument(
        page(
          row(
            small: 'SYNTHETIC COURSE<br><strong>Questionário:</strong> Lista: parte 2',
          ),
        ),
      );
      final a = parseActivities(doc).single;
      expect(a.courseName, 'SYNTHETIC COURSE');
      expect(a.type, 'Questionário');
      expect(a.title, 'Lista: parte 2');
    });

    test(
      'a title on the line after the type keeps both (real Tarefa/Quiz shape)',
      () {
        final doc = parseDocument(
          page(
            row(
                  small:
                      'SYNTHETIC COURSE<br><strong>Questionário:</strong>\n'
                      '<a href="#">Questionário Isomeria</a>',
                ) +
                row(
                  date: '01/12/2026',
                  small:
                      'SYNTHETIC COURSE<br><strong>Tarefa:</strong>\n'
                      '<a href="#">Projeto final</a>',
                ),
          ),
        );
        final activities = parseActivities(doc, now: DateTime(2026, 1, 1));

        expect(activities.map((a) => (a.type, a.title)), [
          ('Questionário', 'Questionário Isomeria'),
          ('Tarefa', 'Projeto final'),
        ]);
      },
    );

    test('malformed rows are skipped, the rest of the box survives', () {
      final doc = parseDocument(
        page(
          '<tr><td></td><td>01/01/2099</td></tr>' // too few cells
          '${row(date: "07/10/2026")}'
          '${row(small: "UMA LINHA SEM CAMPOS")}', // no <br> → one line
        ),
      );
      final itens = parseActivities(doc, now: DateTime(2026, 1, 1));
      expect(itens, hasLength(1));
      expect(itens.single.title, 'Relatório 1');
      expect(itens.single.dateText, '07/10/2026');
    });

    test('a portal without the box parses to nothing', () {
      expect(
        parseActivities(parseDocument('<html><body></body></html>')),
        isEmpty,
      );
    });
  });

  group('course page', () {
    test('validates via #linkCodigoTurma', () {
      final doc = parseDocument(fixture('course_base.html'));
      expect(courseCodeLine(doc), isNotEmpty);
      expect(courseCodeLine(parseDocument(fixture('portal.html'))), isNull);
    });

    test('side menu finds a submenu and rejects a missing one', () {
      final doc = parseDocument(fixture('course_base.html'));
      final form = parseSubmenu(doc, 'Participantes', origin);
      expect(form.action.path, '/sigaa/ensino/turma/consultar_turma.jsf');
      expect(form.fields['formMenuTurma:participantes'], isNotEmpty);
      expect(
        () => parseSubmenu(doc, 'Arquivos', origin),
        throwsA(isA<ClassicSubmenuAbsentException>()),
      );
    });
  });

  group('lessons (Principal)', () {
    test('view type follows the toggle-presence heuristic', () {
      expect(lessonViewType(parseDocument(fixture('lessons.html'))), 'list');
      expect(
        lessonViewType(parseDocument(fixture('paginated_lessons.html'))),
        'paged',
      );
      expect(
        lessonViewType(parseDocument(fixture('course_base.html'))),
        'unknown',
      );
    });

    test('paged pages expose the switch-to-list form', () {
      final form = lessonListToggle(
        parseDocument(fixture('paginated_lessons.html')),
        origin,
      );
      expect(form, isNotNull);
      expect(form!.fields['formAcoesTurma:linkExibirEmLista'], isNotEmpty);
      expect(
        lessonListToggle(parseDocument(fixture('lessons.html')), origin),
        isNull,
      );
    });

    test('returns lessons with valid fields and attachments', () {
      final lessons = parseLessons(
        parseDocument(fixture('lessons.html')),
        origin,
      );
      expect(lessons, isNotEmpty);
      expect(
        lessons.every(
          (lesson) =>
              lesson.title.trim().isNotEmpty &&
              (lesson.start == null ||
                  lesson.end == null ||
                  !lesson.end!.isBefore(lesson.start!)) &&
              lesson.attachments.every(
                (attachment) => attachment.name.trim().isNotEmpty,
              ),
        ),
        isTrue,
      );
      expect(
        lessons
            .expand((lesson) => lesson.attachments)
            .any((attachment) => attachment.command != null),
        isTrue,
      );
      expect(
        lessons
            .expand((lesson) => lesson.attachments)
            .any((attachment) => attachment.link != null),
        isTrue,
      );
      // RichFaces scripts/styles embedded in the body never leak into text.
      expect(
        lessons.every(
          (lesson) =>
              !lesson.content.contains('dragIndicator') &&
              !lesson.content.contains('dndPanel'),
        ),
        isTrue,
      );
      final missingDate = lessons.where((lesson) => lesson.start == null);
      expect(missingDate, isNotEmpty);
      expect(missingDate.every((lesson) => lesson.dateText == null), isTrue);
    });
  });

  group('participants (Participantes)', () {
    test('returns participants separated by role', () {
      final page = parseParticipants(
        parseDocument(fixture('participants.html')),
        origin,
      );

      expect(page.teachers, isNotEmpty);
      expect(page.students, isNotEmpty);
      expect(
        [
          ...page.teachers,
          ...page.students,
        ].every((person) => person.name.trim().isNotEmpty),
        isTrue,
      );
      expect(
        page.students.every((p) => p.role == ParticipantRole.student),
        isTrue,
      );
      expect(
        page.teachers.every((p) => p.role == ParticipantRole.teacher),
        isTrue,
      );
    });
  });

  group('class news (Notícias)', () {
    test('lists rows with opener forms, skipping rows without buttons', () {
      final items = parseCourseNews(
        parseDocument(fixture('news.html')),
        origin,
      );
      expect(items, isNotEmpty);
      expect(
        items.every(
          (item) =>
              item.title.trim().isNotEmpty &&
              item.openForm != null &&
              item.openForm!.fields.values.any((value) => value.isNotEmpty),
        ),
        isTrue,
      );
      expect(
        items[0].openForm!.action.path,
        '/sigaa/ensino/turma/noticia/consultar_noticias.jsf',
      );
    });

    test('detail carries date and body', () {
      final detail = parseCourseNewsDetail(
        parseDocument(fixture('news_detail.html')),
      );
      expect(detail.date, isNotNull);
      expect(detail.content.trim(), isNotEmpty);

      expect(
        () => parseCourseNewsDetail(parseDocument(fixture('course_base.html'))),
        throwsA(isA<ClassicFormatException>()),
      );
    });
  });

  group('tasks (Tarefas)', () {
    test('pairs data/description rows, group legend and statuses', () {
      final tasks = parseTasks(
        parseDocument(fixture('tasks.html')),
        origin,
        now: DateTime(2026, 10, 9, 12),
      );

      expect(tasks, isNotEmpty);
      expect(
        tasks.every(
          (task) =>
              task.title.trim().isNotEmpty && task.dateText.trim().isNotEmpty,
        ),
        isTrue,
      );
      expect(
        tasks.any((task) => task.canSubmit && task.openSubmissionForm != null),
        isTrue,
      );
      expect(
        tasks.any((task) => task.submitted && task.viewSubmissionForm != null),
        isTrue,
      );
    });

    test('a delivered task is kept when the empty send cell is omitted', () {
      final doc = parseDocument('''
        <form id="f" action="/sigaa/ava/TarefaTurma/listar.jsf" method="post">
          <input type="hidden" name="javax.faces.ViewState" id="javax.faces.ViewState" value="v"/>
        </form>
        <table class="listing">
          <tr class="even">
            <td></td><td>Synthetic delivered task</td>
            <td>01/01/2000 08:00 ~ 02/01/2000 23:59</td>
            <td>Sim</td><td>10</td>
            <td><a href="#" onclick="jsfcljs(document.getElementById('f'),{'f:view':'f:view','id':'1'},'')">Visualizar</a></td>
          </tr>
          <tr class="even"><td>Description</td></tr>
        </table>
      ''');

      final tasks = parseTasks(doc, origin);

      expect(tasks, hasLength(1));
      expect(tasks.single.title, 'Synthetic delivered task');
      expect(tasks.single.submitted, isTrue);
      expect(tasks.single.canSubmit, isFalse);
      expect(tasks.single.status, TaskStatus.delivered);
      expect(tasks.single.viewSubmissionForm, isNotNull);
    });

    test('no listing, and a lone trailing row, yield nothing', () {
      expect(
        parseTasks(
          parseDocument(fixture('course_base.html')),
          origin,
          now: DateTime(2026, 10, 9),
        ),
        isEmpty,
      );

      // A date row without its description partner is skipped, not crashed.
      const orfa = '''
        <table class="listing"><tr class="odd"><td></td><td>Órfã</td>
        <td>01/01/2000 08:00 ~ 02/01/2000 23:59</td><td>Não</td><td></td>
        <td></td><td></td></tr></table>''';
      expect(parseTasks(parseDocument(orfa), origin), isEmpty);
    });
  });

  group('quizzes (Questionários)', () {
    test('buttons drive the status; window gives agendada/vencida', () {
      final quizzes = parseQuizzes(
        parseDocument(fixture('quizzes.html')),
        origin,
        now: DateTime(2026, 10, 9, 12),
      );

      expect(quizzes, isNotEmpty);
      expect(quizzes.every((quiz) => quiz.title.trim().isNotEmpty), isTrue);
      expect(
        quizzes.any((quiz) => quiz.canRespond && quiz.openAnswersForm != null),
        isTrue,
      );
      expect(
        quizzes.any((quiz) => quiz.submitted && quiz.viewAnswersForm != null),
        isTrue,
      );
    });

    test('an answered quiz is kept when the empty send cell is omitted', () {
      final doc = parseDocument('''
        <form id="f" action="/sigaa/ava/QuestionarioTurma/listarDiscente.jsf" method="post">
          <input type="hidden" name="javax.faces.ViewState" id="javax.faces.ViewState" value="v"/>
        </form>
        <table class="listing">
          <tr class="even">
            <td>Synthetic answered quiz</td>
            <td>01/01/2000 08:00</td>
            <td>02/01/2000 23:59</td>
            <td><a href="#" onclick="jsfcljs(document.getElementById('f'),{'f:view':'f:view','id':'1'},'')">Visualizar resposta submetida</a></td>
          </tr>
        </table>
      ''');

      final quizzes = parseQuizzes(doc, origin);

      expect(quizzes, hasLength(1));
      expect(quizzes.single.title, 'Synthetic answered quiz');
      expect(quizzes.single.submitted, isTrue);
      expect(quizzes.single.canRespond, isFalse);
      expect(quizzes.single.status, QuizStatus.answered);
      expect(quizzes.single.viewAnswersForm, isNotNull);
    });

    test('a page without the listing yields nothing', () {
      expect(
        parseQuizzes(parseDocument(fixture('course_base.html')), origin),
        isEmpty,
      );
    });
  });

  group('quiz attempt flow', () {
    test('instructions expose start/resume, counters and active attempt', () {
      final intro = parseQuizIntro(
        parseDocument(fixture('quiz_intro.html')),
        origin,
      );

      expect(intro.title, 'Synthetic Quiz');
      expect(intro.hasActiveAttempt, isTrue);
      expect(intro.remainingAttempts, 1);
      expect(intro.windowText, contains('finaliza em 29/11/2026 às 23h59'));
      expect(intro.accessForm, isNotNull);
      expect(
        intro.accessForm!.fields['introForm:acessar'],
        'Acessar Questionário',
      );
      expect(intro.resultForm, isNotNull);
      expect(
        intro.resultForm!.fields['introForm:resultado'],
        'Visualizar Resultado',
      );
    });

    test('answering page keeps question order out of answer identity', () {
      final attempt = parseQuizAttempt(
        parseDocument(fixture('quiz_attempt.html')),
        origin,
      );

      // Nested option-table rows must not become phantom questions.
      expect(attempt.questions, hasLength(3));
      expect(attempt.title, 'Synthetic Quiz');
      expect(attempt.submitField, 'form:enviarRespostas');
      expect(attempt.submitValue, 'Enviar');
      expect(attempt.remainingSeconds, 3600 + 58 * 60 + 15);

      final single = attempt.questions[0];
      expect(single.kind, QuizQuestionKind.singleChoice);
      expect(single.options.map((o) => o.label), [
        'Synthetic option A',
        'Synthetic option B',
      ]);
      expect(single.key, 'options:fixture-option-a|fixture-option-b');
      expect(
        single.content.whereType<QuizImageBlock>().single.uri.path,
        '/shared/verImagem',
      );

      expect(attempt.questions[1].kind, QuizQuestionKind.multipleChoice);
      expect(attempt.questions[2].kind, QuizQuestionKind.text);
      expect(attempt.hasUnsupportedQuestions, isFalse);
    });

    test('result page reads the three summary fields', () {
      final result = parseQuizResult(
        parseDocument(fixture('quiz_result.html')),
      );

      expect(result.title, 'Synthetic Quiz');
      expect(result.fields, hasLength(3));
      expect(result.scoreText, '100%');
      expect(result.feedbackText, contains('Synthetic feedback'));
      expect(result.sentAtText, '29/11/2026 às 13:58');
    });

    test('a page without a question table is rejected', () {
      expect(
        () => parseQuizAttempt(parseDocument(fixture('quizzes.html')), origin),
        throwsA(isA<ClassicFormatException>()),
      );
    });
  });

  group('helpers', () {
    test('parseBrazilianDate accepts the SIGAA date shapes', () {
      expect(parseBrazilianDate('05/10/2026'), DateTime(2026, 10, 5));
      expect(parseBrazilianDate('5/1/26'), DateTime(2026, 1, 5));
      expect(
        parseBrazilianDate('Publicado em 05/10/2026 10:30'),
        DateTime(2026, 10, 5, 10, 30),
      );
      expect(parseBrazilianDate('sem data aqui'), isNull);
      expect(parseBrazilianDate('32/13/2026'), isNull); // impossible date
    });

    test('blockText turns blocks into lines and honors skip', () {
      final doc = parseDocument(
        '<div><p>um</p><p>dois<br/>três</p><div class="x">quatro</div></div>',
      );
      expect(blockText(doc.body), 'um\ndois\ntrês\nquatro');
      expect(cellText(doc.body), 'um dois três quatro');
      expect(
        blockText(doc.body, skip: (e) => e.classes.contains('x')),
        'um\ndois\ntrês',
      );
    });

    test('blockText drops script/style/noscript/svg subtrees', () {
      final doc = parseDocument(
        '<div><p>visível</p>'
        '<script>var elt = dragIndicator();</script>'
        '<style>a { color: red; }</style>'
        '<noscript>ative o js</noscript>'
        '<svg><title>icone</title></svg>'
        '</div>',
      );
      expect(blockText(doc.body), 'visível');
      expect(cellText(doc.body), 'visível');
    });
  });
}

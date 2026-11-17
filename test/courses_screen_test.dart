// Turmas screen + class detail (Principal/Participantes/Notícias tabs),
// driven through fixtures with the WebView transport swapped out.

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:student_portal/data/classic/classic.dart';
import 'package:student_portal/features/courses/class_detail_screen.dart';
import 'package:student_portal/features/courses/class_news_detail_screen.dart';
import 'package:student_portal/features/courses/courses_screen.dart';
import 'package:student_portal/models.dart';
import 'package:student_portal/state/app_state.dart';

import 'classic_fixtures.dart';
import 'localized_app.dart';

/// Plain AppState whose classic pages come from [fake] — never linked to a
/// real WebView (the host widget isn't pumped here).
AppState linkedState(FakeClassicSource fake) {
  final state = AppState(classicSourceOverride: fake);
  state.classicLinked = true;
  return state;
}

CourseSection fixtureCourseSection() =>
    parseCourseSections(parseDocument(fixture('portal.html'))).first;

void main() {
  testWidgets('unlinked shows the link prompt, not the list', (tester) async {
    final state = AppState(classicSourceOverride: FakeClassicSource());
    await pumpLocalized(tester, CoursesScreen(state: state));

    expect(
      find.text('Vincule o site clássico para ver suas turmas.'),
      findsOneWidget,
    );
    expect(find.text('Vincular'), findsOneWidget);
  });

  testWidgets('linked lists the enrolled classes from the portal', (
    tester,
  ) async {
    final fake = FakeClassicSource()
      ..onGet(ClassicApi.portalPath, fixture('portal.html'));
    final state = linkedState(fake);

    await pumpLocalized(tester, CoursesScreen(state: state));
    await tester.pumpAndSettle();

    expect(find.byType(ListTile), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('empty portal shows the empty state', (tester) async {
    final fake = FakeClassicSource()
      ..onGet(ClassicApi.portalPath, '<html><body></body></html>');
    final state = linkedState(fake);

    await pumpLocalized(tester, CoursesScreen(state: state));
    await tester.pumpAndSettle();

    expect(find.text('Nenhuma turma encontrada.'), findsOneWidget);
  });

  testWidgets('expired session offers to link again', (tester) async {
    final fake = FakeClassicSource()
      ..onGet(
        ClassicApi.portalPath,
        '<html><body><a href="expirada.jsp">x</a></body></html>',
      );
    final state = linkedState(fake);

    await pumpLocalized(tester, CoursesScreen(state: state));
    await tester.pumpAndSettle();

    expect(
      find.text('A sessão do site clássico expirou. Vincule novamente.'),
      findsOneWidget,
    );
    expect(find.text('Vincular'), findsOneWidget);
  });

  testWidgets('class detail opens its tabs and a news item', (tester) async {
    final fake = FakeClassicSource()
      ..onGet(ClassicApi.portalPath, fixture('portal.html'))
      ..onPost(
        '/sigaa/portais/discente/discente.jsf',
        fixture('course_base.html'),
      )
      // One submenu POST per visited tab, in order.
      ..onPost(
        '/sigaa/ensino/turma/consultar_turma.jsf',
        fixture('lessons.html'),
      )
      ..onPost(
        '/sigaa/ensino/turma/consultar_turma.jsf',
        fixture('participants.html'),
      )
      ..onPost('/sigaa/ensino/turma/consultar_turma.jsf', fixture('news.html'))
      ..onPost(
        '/sigaa/ensino/turma/noticia/consultar_noticias.jsf',
        fixture('news_detail.html'),
      );
    final state = linkedState(fake);
    final courseSection = fixtureCourseSection();

    await pumpLocalized(
      tester,
      ClassDetailScreen(state: state, courseSection: courseSection),
    );
    await tester.pumpAndSettle();

    expect(find.byType(TabBar), findsOneWidget);
    expect(tester.takeException(), isNull);

    // Participants: teachers first, then classmates.
    await tester.tap(find.text('Participantes'));
    await tester.pumpAndSettle();
    expect(find.text('Docentes'), findsOneWidget);
    expect(find.text('Discentes'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // Class news list → detail. (The tab bar is scrollable; at 390px
    // the later labels need to be brought into view first.)
    await tester.ensureVisible(find.text('Notícias'));
    await tester.tap(find.text('Notícias'));
    await tester.pumpAndSettle();
    final newsItems = parseCourseNews(
      parseDocument(fixture('news.html')),
      Uri.parse('https://sigaa.ifsc.edu.br'),
    );
    expect(newsItems, isNotEmpty);
    expect(find.text(newsItems.first.title), findsOneWidget);

    await tester.tap(find.text(newsItems.first.title));
    await tester.pumpAndSettle();
    expect(find.byType(ClassNewsDetailScreen), findsOneWidget);
    expect(
      fake.log,
      containsAllInOrder([
        'GET ${ClassicApi.portalPath}',
        'POST /sigaa/portais/discente/discente.jsf',
        'POST /sigaa/ensino/turma/consultar_turma.jsf',
        'POST /sigaa/ensino/turma/consultar_turma.jsf',
        'POST /sigaa/ensino/turma/consultar_turma.jsf',
        'POST /sigaa/ensino/turma/noticia/consultar_noticias.jsf',
      ]),
    );
  });

  testWidgets('class detail shows classic SIGAA frequency data', (
    tester,
  ) async {
    final fake = FakeClassicSource()
      ..onGet(ClassicApi.portalPath, fixture('portal.html'))
      ..onPost(
        '/sigaa/portais/discente/discente.jsf',
        fixture('course_base.html'),
      )
      ..onPost(
        '/sigaa/ensino/turma/consultar_turma.jsf',
        fixture('lessons.html'),
      )
      ..onPost(
        '/sigaa/ensino/turma/consultar_turma.jsf',
        fixture('frequency.html'),
      );
    final state = linkedState(fake);
    final courseSection = fixtureCourseSection();

    await pumpLocalized(
      tester,
      ClassDetailScreen(state: state, courseSection: courseSection),
    );
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Frequência'));
    await tester.tap(find.text('Frequência'));
    await tester.pumpAndSettle();

    expect(find.text('Faltas registradas'), findsOneWidget);
    expect(find.text('Máximo permitido'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Tarefas and Questionários tabs list statuses, view-only', (
    tester,
  ) async {
    final fake = FakeClassicSource()
      ..onGet(ClassicApi.portalPath, fixture('portal.html'))
      ..onPost(
        '/sigaa/portais/discente/discente.jsf',
        fixture('course_base.html'),
      )
      // One submenu POST per visited tab, in order: Principal loads with
      // the screen, then the two new tabs on tap.
      ..onPost(
        '/sigaa/ensino/turma/consultar_turma.jsf',
        fixture('lessons.html'),
      )
      ..onPost('/sigaa/ensino/turma/consultar_turma.jsf', fixture('tasks.html'))
      ..onPost(
        '/sigaa/ensino/turma/consultar_turma.jsf',
        fixture('quizzes.html'),
      );
    final state = linkedState(fake);
    final courseSection = fixtureCourseSection();

    await pumpLocalized(
      tester,
      ClassDetailScreen(state: state, courseSection: courseSection),
    );
    await tester.pumpAndSettle();

    expect(find.text('Tarefas'), findsOneWidget);
    expect(find.text('Questionários'), findsOneWidget);

    await tester.ensureVisible(find.text('Tarefas'));
    await tester.tap(find.text('Tarefas'));
    await tester.pumpAndSettle();

    expect(find.byType(ListView), findsWidgets);
    expect(tester.takeException(), isNull);

    await tester.ensureVisible(find.text('Questionários'));
    await tester.tap(find.text('Questionários'));
    await tester.pumpAndSettle();

    expect(find.byType(ListView), findsWidgets);
    expect(tester.takeException(), isNull);

    expect(
      fake.log,
      containsAllInOrder([
        'GET ${ClassicApi.portalPath}',
        'POST /sigaa/portais/discente/discente.jsf',
        'POST /sigaa/ensino/turma/consultar_turma.jsf',
        'POST /sigaa/ensino/turma/consultar_turma.jsf',
        'POST /sigaa/ensino/turma/consultar_turma.jsf',
      ]),
    );
  });

  testWidgets('a failed open keeps the error in the detail screen', (
    tester,
  ) async {
    final fake = FakeClassicSource()
      ..onGet(ClassicApi.portalPath, fixture('portal.html'))
      ..onPost(
        '/sigaa/portais/discente/discente.jsf',
        '<html><body>deu ruim</body></html>',
      );
    final state = linkedState(fake);
    final courseSection = fixtureCourseSection();

    await pumpLocalized(
      tester,
      ClassDetailScreen(state: state, courseSection: courseSection),
    );
    await tester.pumpAndSettle();

    expect(
      find.text('Não foi possível carregar do site clássico. Tente novamente.'),
      findsOneWidget,
    );
    expect(find.text('Tentar novamente'), findsOneWidget);
    expect(find.byType(AppBar), findsOneWidget);
  });
}

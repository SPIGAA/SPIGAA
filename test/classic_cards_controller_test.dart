// Shell-mounted classic consumers: once the AppState-owned controller holds a
// slot, recreating a card/screen (Overview's 1024px branch, shell rebuilds)
// must reuse it instead of issuing another network read.

import 'package:flutter_test/flutter_test.dart';

import 'package:student_portal/data/classic/classic.dart';
import 'package:student_portal/features/activities/activities_card.dart';
import 'package:student_portal/features/attendance/attendance_screen.dart';
import 'package:student_portal/features/classic/classic_content_controller.dart';
import 'package:student_portal/features/courses/courses_screen.dart';
import 'package:student_portal/features/news/portal_news_card.dart';
import 'package:student_portal/features/overview/academic_summary_card.dart';
import 'package:student_portal/state/app_state.dart';

import 'classic_fixtures.dart';
import 'localized_app.dart';

AppState _linkedState(FakeClassicSource fake) {
  final state = AppState(
    classicSourceOverride: fake,
    classicContentOverride: ClassicContentController(source: fake),
  );
  state.classicLinked = true;
  addTearDown(state.dispose);
  return state;
}

int _portalReads(FakeClassicSource fake) =>
    fake.log.where((entry) => entry == 'GET ${ClassicApi.portalPath}').length;

void main() {
  testWidgets('recreated home cards reuse populated controller slots', (
    tester,
  ) async {
    final fake = FakeClassicSource()
      ..onGet(ClassicApi.portalPath, fixture('portal.html'));
    final state = _linkedState(fake);
    final controller = state.classicContent;

    await Future.wait([
      controller.ensureNews(),
      controller.ensureActivities(),
      controller.ensureAcademicSummary(),
    ]);
    final reads = _portalReads(fake);
    expect(reads, 3, reason: 'one portal read per independent slot');

    // Mount, unmount and remount each card; initState asks the controller but
    // the slots are already populated, so nothing is fetched again.
    await pumpLocalized(tester, ActivitiesCard(state: state));
    await pumpLocalized(tester, PortalNewsCard(state: state));
    await pumpLocalized(tester, AcademicSummaryCard(state: state));
    await pumpLocalized(tester, ActivitiesCard(state: state));
    await pumpLocalized(tester, PortalNewsCard(state: state));

    expect(_portalReads(fake), reads);
  });

  testWidgets('recreated courses screen reuses the populated slot', (
    tester,
  ) async {
    final fake = FakeClassicSource()
      ..onGet(ClassicApi.portalPath, fixture('portal.html'));
    final state = _linkedState(fake);
    await state.classicContent.ensureCourses();
    final reads = _portalReads(fake);

    await pumpLocalized(tester, CoursesScreen(state: state));
    await pumpLocalized(tester, CoursesScreen(state: state));

    expect(find.byType(CoursesScreen), findsOneWidget);
    expect(_portalReads(fake), reads);
  });

  testWidgets('recreated attendance screen reuses the populated summary', (
    tester,
  ) async {
    final fake = FakeClassicSource()
      ..onGet(ClassicApi.portalPath, fixture('portal_two_courses.html'))
      ..onPost(
        '/sigaa/portais/discente/discente.jsf',
        fixture('course_base.html'),
      )
      ..onPost(
        '/sigaa/ensino/turma/consultar_turma.jsf',
        fixture('attendance.html'),
      );
    final state = _linkedState(fake);
    await state.classicContent.ensureAttendance();
    final reads = _portalReads(fake);

    await pumpLocalized(tester, AttendanceScreen(state: state, active: true));
    await pumpLocalized(tester, AttendanceScreen(state: state, active: true));

    expect(find.text('Synthetic Course A'), findsOneWidget);
    expect(find.text('Synthetic Course B'), findsOneWidget);
    expect(_portalReads(fake), reads);
  });

  testWidgets('inactive attendance never asks the controller for data', (
    tester,
  ) async {
    final fake = FakeClassicSource()
      ..onGet(ClassicApi.portalPath, fixture('portal_two_courses.html'));
    final state = _linkedState(fake);

    await pumpLocalized(tester, AttendanceScreen(state: state, active: false));

    expect(fake.log, isEmpty);
  });

  testWidgets('an AppState notification reloads a card after invalidation', (
    tester,
  ) async {
    final fake = FakeClassicSource()
      ..onGet(ClassicApi.portalPath, fixture('portal.html'));
    final state = _linkedState(fake);
    final controller = state.classicContent;
    await controller.ensureActivities();

    await pumpLocalized(tester, ActivitiesCard(state: state));
    final reads = _portalReads(fake);

    // Relink/session recovery: AppState invalidates the cache, then notifies.
    controller.invalidateAll();
    state.notifyListeners();
    await tester.pumpAndSettle();

    expect(_portalReads(fake), reads + 1);
    expect(find.text('Minhas atividades'), findsOneWidget);
  });
}

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:student_portal/data/classic/classic.dart';
import 'package:student_portal/features/courses/class_detail_screen.dart';
import 'package:student_portal/features/attendance/attendance_screen.dart';
import 'package:student_portal/state/app_state.dart';

import 'classic_fixtures.dart';
import 'localized_app.dart';

AppState _linkedState(FakeClassicSource fake) {
  final state = AppState(classicSourceOverride: fake);
  state.classicLinked = true;
  return state;
}

FakeClassicSource _twoCourseSource({String? firstAttendance}) {
  return FakeClassicSource()
    ..onGet(ClassicApi.portalPath, fixture('portal_two_courses.html'))
    ..onPost(
      '/sigaa/portais/discente/discente.jsf',
      fixture('course_base.html'),
    )
    ..onPost(
      '/sigaa/portais/discente/discente.jsf',
      fixture('course_base.html'),
    )
    ..onPost(
      '/sigaa/ensino/turma/consultar_turma.jsf',
      firstAttendance ?? fixture('attendance.html'),
    )
    ..onPost(
      '/sigaa/ensino/turma/consultar_turma.jsf',
      fixture('attendance.html'),
    );
}

class _GatedClassicSource extends FakeClassicSource {
  final gate = Completer<void>();

  @override
  Future<String> get(String path) async {
    await gate.future;
    return super.get(path);
  }
}

void main() {
  testWidgets('unlinked shows the classic link prompt', (tester) async {
    final state = AppState();
    await pumpLocalized(tester, AttendanceScreen(state: state, active: true));

    expect(
      find.text('Vincule o site clássico para ver sua frequência.'),
      findsOneWidget,
    );
    expect(find.text('Vincular'), findsOneWidget);
  });

  testWidgets('does not fetch until the destination is active', (tester) async {
    final fake = _twoCourseSource();
    final state = _linkedState(fake);

    await pumpLocalized(tester, AttendanceScreen(state: state, active: false));

    expect(fake.log, isEmpty);
  });

  testWidgets('shows loading progress in a snackbar until the load finishes', (
    tester,
  ) async {
    final fake = _GatedClassicSource()
      ..onGet(ClassicApi.portalPath, fixture('portal_two_courses.html'))
      ..onPost(
        '/sigaa/portais/discente/discente.jsf',
        fixture('course_base.html'),
      )
      ..onPost(
        '/sigaa/portais/discente/discente.jsf',
        fixture('course_base.html'),
      )
      ..onPost(
        '/sigaa/ensino/turma/consultar_turma.jsf',
        fixture('attendance.html'),
      )
      ..onPost(
        '/sigaa/ensino/turma/consultar_turma.jsf',
        fixture('attendance.html'),
      );
    final state = _linkedState(fake);

    await pumpLocalized(
      tester,
      AttendanceScreen(state: state, active: true),
      settle: false,
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 750));

    expect(find.text('Carregando frequência'), findsOneWidget);

    fake.gate.complete();
    await tester.pumpAndSettle();

    expect(find.text('Carregando frequência'), findsNothing);
    expect(find.text('Synthetic Course A'), findsOneWidget);
    expect(find.text('Synthetic Course B'), findsOneWidget);
  });

  testWidgets('lists every subject in one screen', (tester) async {
    final fake = _twoCourseSource();
    final state = _linkedState(fake);

    await pumpLocalized(tester, AttendanceScreen(state: state, active: true));

    expect(find.text('Frequência'), findsOneWidget);
    expect(find.text('Synthetic Course A'), findsOneWidget);
    expect(find.text('Synthetic Course B'), findsOneWidget);
    expect(find.text('1/12'), findsNWidgets(2));
    expect(find.byType(LinearProgressIndicator), findsNWidgets(2));
    expect(tester.takeException(), isNull);
  });

  testWidgets('tapping a subject opens its class on the attendance tab', (
    tester,
  ) async {
    final fake = _twoCourseSource();
    final state = _linkedState(fake);

    await pumpLocalized(tester, AttendanceScreen(state: state, active: true));
    await tester.tap(find.text('Synthetic Course A'));
    await tester.pumpAndSettle();

    final detail = tester.widget<ClassDetailScreen>(
      find.byType(ClassDetailScreen),
    );
    expect(detail.initialTab, ClassDetailScreen.attendanceTabIndex);
    final tabBar = tester.widget<TabBar>(find.byType(TabBar));
    expect(tabBar.controller?.index, ClassDetailScreen.attendanceTabIndex);
  });

  testWidgets('highlights a subject at the absence limit', (tester) async {
    final atLimit = fixture('attendance.html').replaceFirst(
      '<span>Total de Faltas: </span><strong>1</strong>',
      '<span>Total de Faltas: </span><strong>12</strong>',
    );
    final fake = FakeClassicSource()
      ..onGet(ClassicApi.portalPath, fixture('portal.html'))
      ..onPost(
        '/sigaa/portais/discente/discente.jsf',
        fixture('course_base.html'),
      )
      ..onPost('/sigaa/ensino/turma/consultar_turma.jsf', atLimit);
    final state = _linkedState(fake);

    await pumpLocalized(tester, AttendanceScreen(state: state, active: true));

    expect(find.text('12/12'), findsOneWidget);
    expect(find.text('Limite de faltas atingido'), findsOneWidget);
  });

  testWidgets('shows unavailable and failed subjects with a retry', (
    tester,
  ) async {
    final fake = _twoCourseSource(
      firstAttendance: '<html><body>bad attendance page</body></html>',
    );
    final state = _linkedState(fake);

    await pumpLocalized(tester, AttendanceScreen(state: state, active: true));

    expect(
      find.text('Não foi possível carregar a frequência desta turma.'),
      findsOneWidget,
    );
    expect(find.text('Synthetic Course B'), findsOneWidget);
    expect(find.text('1/12'), findsOneWidget);

    await tester.tap(find.text('Tentar novamente'));
    await tester.pumpAndSettle();

    expect(
      find.text('Não foi possível carregar a frequência desta turma.'),
      findsNothing,
    );
    expect(find.text('1/12'), findsNWidgets(2));
    expect(tester.takeException(), isNull);
  });

  testWidgets('shows the unavailable message for a class without attendance', (
    tester,
  ) async {
    final courseWithoutAttendance = fixture('course_base.html').replaceFirst(
      RegExp(
        r'<div class="opcao" onclick="[^\"]*frequencia.*?</div>\s*</div>',
        dotAll: true,
      ),
      '',
    );
    final fake = FakeClassicSource()
      ..onGet(ClassicApi.portalPath, fixture('portal.html'))
      ..onPost('/sigaa/portais/discente/discente.jsf', courseWithoutAttendance);
    final state = _linkedState(fake);

    await pumpLocalized(tester, AttendanceScreen(state: state, active: true));

    expect(
      find.text('A frequência não está disponível nesta turma.'),
      findsOneWidget,
    );
  });
}

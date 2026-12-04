// Horários screen: a recurring weekday strip and an unbounded day pager.

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:student_portal/features/schedule/schedule_screen.dart';
import 'package:student_portal/models.dart';
import 'package:student_portal/state/app_state.dart';

import 'localized_app.dart';

/// API day numbering (1=Sunday..7=Saturday) for the real "today", so the
/// default-tab assertions don't depend on the clock.
int get _todayWeekday => DateTime.now().weekday % 7 + 1;

const _weekdayNames = [
  'Domingo',
  'Segunda',
  'Terça',
  'Quarta',
  'Quinta',
  'Sexta',
  'Sábado',
];

String weekdayName(int weekday) => _weekdayNames[weekday - 1];

ClassSession classSession(String name, String start, String end) =>
    ClassSession(
      courseName: name,
      active: true,
      location: 'Sala 1',
      start: start,
      end: end,
      order: 0,
    );

ScheduleDay scheduleDayWithClasses(int weekday, List<ClassSession> classes) =>
    ScheduleDay(
      weekday: weekday,
      weekdayLabel: weekdayName(weekday),
      classes: classes,
    );

/// A weekday that is never the real today (so "the other tab" stays stable
/// whatever day the suite runs on).
int get _otherWeekday => _todayWeekday == 2 ? 3 : 2;

/// Scrolls the recurring strip until [label] is visible, then taps it.
///
/// The strip only builds the tabs near the current scroll offset, so a
/// weekday such as Saturday may not exist in the tree after an arbitrary
/// drag. The strip repeats every seven tabs, so scrolling forward always
/// reaches the requested day.
Future<void> tapDayTab(WidgetTester tester, String label) async {
  final strip = find.byKey(const ValueKey('schedule-day-strip'));
  for (var attempt = 0; attempt < 10; attempt++) {
    final visible = find.text(label).hitTestable();
    if (visible.evaluate().isNotEmpty) {
      await tester.tap(visible.first);
      await tester.pumpAndSettle();
      return;
    }
    await tester.drag(strip, const Offset(-100, 0));
    await tester.pumpAndSettle();
  }
  fail('Could not find the $label day tab');
}

void main() {
  AppState stateWith(List<ScheduleDay> days) => AppState()..schedule = days;

  testWidgets('weekdays render as tabs, opening on today', (tester) async {
    final state = stateWith([
      scheduleDayWithClasses(_otherWeekday, [
        classSession('Synthetic Course B', '10:00', '12:00'),
      ]),
      scheduleDayWithClasses(_todayWeekday, [
        classSession('Synthetic Course A', '08:00', '10:00'),
      ]),
    ]);

    await pumpLocalized(tester, ScheduleScreen(state: state));

    expect(find.byKey(const ValueKey('schedule-day-strip')), findsOneWidget);
    expect(find.text(weekdayName(_otherWeekday)), findsWidgets);
    expect(find.text(weekdayName(_todayWeekday)), findsWidgets);
    // Today's page is open regardless of its position in the returned week.
    expect(find.text('Synthetic Course A'), findsOneWidget);
  });

  testWidgets('tapping another day switches to its classes', (tester) async {
    final state = stateWith([
      scheduleDayWithClasses(_otherWeekday, [
        classSession('Synthetic Course B', '10:00', '12:00'),
      ]),
      scheduleDayWithClasses(_todayWeekday, [
        classSession('Synthetic Course A', '08:00', '10:00'),
      ]),
    ]);

    await pumpLocalized(tester, ScheduleScreen(state: state));

    await tester.tap(find.text(weekdayName(_otherWeekday)).first);
    await tester.pumpAndSettle();

    expect(find.text('Synthetic Course B'), findsOneWidget);
    expect(find.text('Sala 1'), findsWidgets);
  });

  testWidgets('swiping past the last and first days wraps around', (
    tester,
  ) async {
    final state = stateWith([
      for (var weekday = 1; weekday <= 7; weekday++)
        scheduleDayWithClasses(weekday, [
          classSession('Aula $weekday', '08:00', '10:00'),
        ]),
    ]);
    await pumpLocalized(tester, ScheduleScreen(state: state));

    await tapDayTab(tester, weekdayName(7));
    expect(find.text('Aula 7'), findsOneWidget);

    await tester.drag(find.byType(PageView), const Offset(-500, 0));
    await tester.pumpAndSettle();
    expect(find.text('Aula 1'), findsOneWidget);

    await tester.drag(find.byType(PageView), const Offset(500, 0));
    await tester.pumpAndSettle();
    expect(find.text('Aula 7'), findsOneWidget);
  });

  testWidgets('tapping recurring day tabs animates to that weekday', (
    tester,
  ) async {
    final state = stateWith([
      for (var weekday = 1; weekday <= 7; weekday++)
        scheduleDayWithClasses(weekday, [
          classSession('Aula $weekday', '08:00', '10:00'),
        ]),
    ]);
    await pumpLocalized(tester, ScheduleScreen(state: state));

    await tapDayTab(tester, weekdayName(7));
    await tapDayTab(tester, weekdayName(1));
    expect(find.text('Aula 1'), findsOneWidget);
  });

  testWidgets('a weekday without classes shows the empty state', (
    tester,
  ) async {
    final state = stateWith([
      scheduleDayWithClasses(_todayWeekday, const []),
      scheduleDayWithClasses(_otherWeekday, [
        classSession('Synthetic Course B', '10:00', '12:00'),
      ]),
    ]);

    await pumpLocalized(tester, ScheduleScreen(state: state));

    expect(find.text('Nenhuma aula neste dia.'), findsOneWidget);
  });

  testWidgets('no weekdays at all shows the empty state without tabs', (
    tester,
  ) async {
    final state = stateWith(const []);

    await pumpLocalized(tester, ScheduleScreen(state: state));

    expect(find.byKey(const ValueKey('schedule-day-strip')), findsNothing);
    expect(find.text('Nenhuma aula neste dia.'), findsOneWidget);
  });

  testWidgets('a refresh that drops a weekday resets the recurring tabs', (
    tester,
  ) async {
    final state = stateWith([
      scheduleDayWithClasses(_todayWeekday, [
        classSession('Synthetic Course A', '08:00', '10:00'),
      ]),
      scheduleDayWithClasses(_otherWeekday, [
        classSession('Synthetic Course B', '10:00', '12:00'),
      ]),
    ]);

    await pumpLocalized(tester, ScheduleScreen(state: state));
    expect(find.byKey(const ValueKey('schedule-day-strip')), findsOneWidget);

    // Login/logout churn rewrites the list in place: one fewer weekday.
    state.schedule = [
      scheduleDayWithClasses(_todayWeekday, [
        classSession('Synthetic Course A', '08:00', '10:00'),
      ]),
    ];
    // Any AppState notification reaches the screen's listener.
    state.classicDataStateChanged();
    await tester.pumpAndSettle();

    expect(find.text('Synthetic Course A'), findsOneWidget);
  });

  testWidgets(
    'the recurring day strip scrolls continuously in both directions',
    (tester) async {
      final state = stateWith([
        for (var weekday = 1; weekday <= 7; weekday++)
          scheduleDayWithClasses(weekday, [
            classSession('Aula $weekday', '08:00', '10:00'),
          ]),
      ]);

      await pumpLocalized(tester, ScheduleScreen(state: state));

      final strip = tester.state<ScrollableState>(
        find.descendant(
          of: find.byKey(const ValueKey('schedule-day-strip')),
          matching: find.byType(Scrollable),
        ),
      );
      final position = strip.position;
      expect(position.maxScrollExtent, double.infinity);
      final initial = position.pixels;
      final stripRect = tester.getRect(
        find.byKey(const ValueKey('schedule-day-strip')),
      );
      await tester.dragFrom(stripRect.center, const Offset(-600, 0));
      await tester.pumpAndSettle();
      final afterForward = position.pixels;
      expect(afterForward, greaterThan(initial));
      expect(find.text('Aula $_todayWeekday'), findsOneWidget);

      await tester.dragFrom(stripRect.center, const Offset(600, 0));
      await tester.pumpAndSettle();
      expect(position.pixels, lessThan(afterForward));
      expect(find.text('Aula $_todayWeekday'), findsOneWidget);
    },
  );
}

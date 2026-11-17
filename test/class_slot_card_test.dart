// Highlighting of the in-progress class on the shared ClassSlotCard.

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:student_portal/app/theme.dart';
import 'package:student_portal/domain/schedule_merge.dart';
import 'package:student_portal/widgets/class_slot_card.dart';

import 'localized_app.dart';

ScheduleSlot slot({String start = '10:00', String end = '12:00'}) =>
    ScheduleSlot(
      start: start,
      end: end,
      courseName: 'SYNTHETIC COURSE',
      location: 'Synthetic Room',
      count: 1,
    );

void main() {
  testWidgets('the class in progress is highlighted', (tester) async {
    await pumpLocalized(
      tester,
      Scaffold(body: ClassSlotCard(slot: slot(), isCurrent: true)),
      theme: AppTheme.light,
    );

    // The card itself is tinted, outlined and lifted.
    final card = tester.widget<Card>(find.byType(Card));
    expect(card.color, AppTheme.light.colorScheme.primaryContainer);
    expect(card.elevation, 6);
    final shape = card.shape;
    expect(shape, isA<RoundedRectangleBorder>());
    expect((shape! as RoundedRectangleBorder).side.width, 2.5);
  });

  testWidgets('any other class keeps the plain card', (tester) async {
    await pumpLocalized(
      tester,
      Scaffold(body: ClassSlotCard(slot: slot())),
      theme: AppTheme.light,
    );

    final card = tester.widget<Card>(find.byType(Card));
    expect(card.color, isNull);
    expect(card.elevation, isNull);
    expect(card.shape, isNull);
  });
}

// Ordering rule for the Minhas activities lists: pending first by deadline
// (dateless last), then the done ones the same way — stable throughout, so
// equal keys keep the portal's own order.

import 'package:flutter_test/flutter_test.dart';

import 'package:student_portal/domain/activity_ordering.dart';
import 'package:student_portal/models.dart';

Activity atv(String title, {DateTime? date, bool completed = false}) =>
    Activity(
      courseName: 'DISCIPLINA',
      type: 'Avaliação',
      title: title,
      dateText: '—',
      date: date,
      completed: completed,
    );

void main() {
  test('pending (earliest first) lead, dateless after them, done last', () {
    final sortedItems = orderActivities([
      atv('done-soon', date: DateTime(2026, 10, 1), completed: true),
      atv('pending-late', date: DateTime(2026, 10, 9)),
      atv('pending-soon', date: DateTime(2026, 10, 5)),
      atv('pending-nodate-a'),
      atv('pending-nodate-b'),
      atv('done-earlier', date: DateTime(2026, 9, 30), completed: true),
    ]);

    expect(sortedItems.map((a) => a.title), [
      'pending-soon',
      'pending-late',
      'pending-nodate-a',
      'pending-nodate-b', // stable: portal order among dateless ties
      'done-earlier',
      'done-soon',
    ]);
  });

  test('an empty list stays empty', () {
    expect(orderActivities(const []), isEmpty);
  });
}

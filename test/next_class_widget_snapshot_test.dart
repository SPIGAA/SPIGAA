import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:student_portal/domain/next_class_widget_snapshot.dart';
import 'package:student_portal/models.dart';

void main() {
  test('snapshot contains only active schedule data and update state', () {
    final snapshot = jsonDecode(
      buildNextClassWidgetJson(
        schedule: [
          ScheduleDay(
            weekday: 6,
            weekdayLabel: 'Friday',
            classes: [
              _session('Synthetic Course', active: true),
              _session('Inactive class', active: false),
            ],
          ),
        ],
        loggedIn: true,
        offline: true,
        updatedAt: DateTime(2026, 10, 23, 18, 42),
      ),
    ) as Map<String, dynamic>;

    expect(snapshot['loggedIn'], isTrue);
    expect(snapshot['offline'], isTrue);
    expect(
      snapshot['updatedAt'],
      DateTime(2026, 10, 23, 18, 42).millisecondsSinceEpoch,
    );
    expect(snapshot['days'], [
      {
        'weekday': 6,
        'classes': [
          {
            'start': '19:00',
            'end': '20:30',
            'name': 'Synthetic Course',
            'location': 'Sala 12',
          },
        ],
      },
    ]);
  });

  test('logged-out snapshot has no cached schedule data', () {
    final snapshot = jsonDecode(
      buildNextClassWidgetJson(schedule: const [], loggedIn: false),
    ) as Map<String, dynamic>;

    expect(snapshot['loggedIn'], isFalse);
    expect(snapshot['days'], isEmpty);
  });
}

ClassSession _session(String name, {required bool active}) => ClassSession(
  courseName: ' $name ',
  active: active,
  location: ' Sala 12 ',
  start: '19:00',
  end: '20:30',
  order: 1,
);

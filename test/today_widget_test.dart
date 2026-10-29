import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import 'package:student_portal/models.dart';
import 'package:student_portal/domain/today_widget_snapshot.dart';

ClassSession classSession({
  String name = 'DISCIPLINA',
  String location = 'Sala 1',
  String start = '08:00',
  String end = '09:00',
  bool active = true,
}) => ClassSession(
  courseName: name,
  active: active,
  location: location,
  start: start,
  end: end,
  order: 0,
);

ScheduleDay weekday(
  int weekday,
  List<ClassSession> classes, {
  String extenso = 'Segunda-feira',
}) => ScheduleDay(weekday: weekday, weekdayLabel: extenso, classes: classes);

Map<String, dynamic> decode(String json) =>
    jsonDecode(json) as Map<String, dynamic>;

void main() {
  group('buildTodayWidgetJson', () {
    test('sorts and merges today classes like the app does', () {
      final json = decode(
        buildTodayWidgetJson(
          title: 'Aulas de hoje',
          schedule: [
            weekday(4, [
              classSession(
                name: 'Synthetic Course A',
                start: '10:00',
                end: '11:00',
                location: 'Sala 1',
              ),
              classSession(
                name: 'Synthetic Course A',
                start: '10:30',
                end: '11:30',
                location: 'Sala 2',
              ),
              classSession(
                name: 'Synthetic Course B',
                start: '08:00',
                end: '09:00',
                location: 'Lab 3',
              ),
            ]),
          ],
          todayWeekday: 4,
          userName: 'Synthetic User',
          now: DateTime(2026, 10, 8, 14, 32),
        ),
      );

      expect(json['title'], 'Aulas de hoje');
      expect(json['day'], 'Segunda-feira');
      expect(json['userName'], 'Synthetic User');
      expect(json['updated'], '08/10 14:32');
      expect(json['message'], '');

      final classes = (json['classes'] as List).cast<Map<String, dynamic>>();
      expect(classes, hasLength(2));
      expect(classes.first, {
        'start': '08:00',
        'end': '09:00',
        'name': 'Synthetic Course B',
        'location': 'Lab 3',
      });
      // Same subject + real collision merged into the full span.
      expect(classes.last, {
        'start': '10:00',
        'end': '11:30',
        'name': 'Synthetic Course A',
        'location': 'Sala 1 / Sala 2',
      });
    });

    test('skips inactive classes and other days', () {
      final json = decode(
        buildTodayWidgetJson(
          title: 'Aulas de hoje',
          schedule: [
            weekday(4, [
              classSession(name: 'INATIVA', active: false),
              classSession(name: 'OUTRO DIA', start: '10:00', end: '11:00'),
            ], extenso: 'Quinta-feira - X'),
            weekday(5, [
              classSession(name: 'SEXTA', start: '07:00', end: '08:00'),
            ]),
          ],
          todayWeekday: 4,
          now: DateTime(2026, 10, 8, 14, 32),
        ),
      );

      expect(json['day'], 'Quinta-feira');
      expect(json['classes'], [
        {
          'start': '10:00',
          'end': '11:00',
          'name': 'OUTRO DIA',
          'location': 'Sala 1',
        },
      ]);
    });

    test('weekend / no data yields an empty list', () {
      final json = decode(
        buildTodayWidgetJson(
          title: 'Aulas de hoje',
          schedule: const [],
          todayWeekday: 1,
          now: DateTime(2026, 10, 11, 9, 0),
        ),
      );

      expect(json['day'], '');
      expect(json['classes'], isEmpty);
      expect(json['message'], '');
    });

    test('explicit message (logged out) is carried to the widget', () {
      final json = decode(
        buildTodayWidgetJson(
          title: 'Aulas de hoje',
          schedule: const [],
          todayWeekday: 0,
          message: 'Faça login no app.',
          now: DateTime(2026, 10, 8, 14, 32),
        ),
      );

      expect(json['message'], 'Faça login no app.');
      expect(json['classes'], isEmpty);
    });
  });
}

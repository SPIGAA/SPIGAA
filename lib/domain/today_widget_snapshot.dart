/// Builds the launcher widget's today-schedule snapshot.
///
/// No Flutter imports so the logic stays unit-testable. The localized title
/// and any message are passed in by the caller (see
/// `features/launcher/today_widget.dart`), keeping this file locale-agnostic.
library;

import 'dart:convert';

import 'package:spigaa/domain/schedule_merge.dart';
import 'package:spigaa/models.dart';

/// Builds the snapshot the launcher widget renders.
///
/// Uses the same rules as the app's today list: only active classes for
/// [todayWeekday] (API numbering, 1 = Sunday ... 7 = Saturday), sorted by
/// start time and merged with [mergeClassSessions] when the same subject overlaps.
///
/// [title] is the localized widget heading; [message] (e.g. the logged-out
/// prompt) replaces the list when non-empty.
String buildTodayWidgetJson({
  required String title,
  required List<ScheduleDay> schedule,
  required int todayWeekday,
  String userName = '',
  String message = '',
  String emptyText = 'No classes today.',
  String updatedPrefix = 'Updated',
  DateTime? now,
}) {
  final day = schedule.where((d) => d.weekday == todayWeekday);
  final classes = day.isEmpty
      ? const <ClassSession>[]
      : day.first.classes.where((a) => a.active);

  final slots = mergeClassSessions(classes.toList());
  final t = now ?? DateTime.now();

  return jsonEncode({
    'title': title,
    // Real payloads are plain ("Quinta-feira"); tolerate "X - 08/10" too.
    'day': day.isEmpty ? '' : day.first.weekdayLabel.split(' - ').first.trim(),
    'userName': userName,
    'message': message,
    'emptyText': emptyText,
    'updatedPrefix': updatedPrefix,
    'updated':
        '${t.day.toString().padLeft(2, '0')}/'
        '${t.month.toString().padLeft(2, '0')} '
        '${t.hour.toString().padLeft(2, '0')}:'
        '${t.minute.toString().padLeft(2, '0')}',
    'classes': [
      for (final s in slots)
        {
          'start': s.start,
          'end': s.end,
          'name': s.courseName,
          'location': s.location,
        },
    ],
  });
}

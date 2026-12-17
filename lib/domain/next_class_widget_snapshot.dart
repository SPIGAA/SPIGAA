/// Serialized schedule snapshot used by the native "Next class" widgets.
///
/// The native widget selects the current/next class from this cached weekly
/// schedule so it can redraw at class boundaries without starting Flutter or
/// making a network request.
library;

import 'dart:convert';

import 'package:spigaa/models.dart';

String buildNextClassWidgetJson({
  required List<ScheduleDay> schedule,
  required bool loggedIn,
  bool offline = false,
  DateTime? updatedAt,
}) => jsonEncode({
  'loggedIn': loggedIn,
  'offline': offline,
  'updatedAt': (updatedAt ?? DateTime.now()).millisecondsSinceEpoch,
  'days': [
    for (final day in schedule)
      {
        'weekday': day.weekday,
        'classes': [
          for (final session in day.classes.where((session) => session.active))
            {
              'start': session.start,
              'end': session.end,
              'name': session.courseName.trim(),
              'location': session.location.trim(),
            },
        ],
      },
  ],
});

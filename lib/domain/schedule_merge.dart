/// Chronological ordering and collision merging for the schedule list.
///
/// Pure Dart on purpose: no Flutter imports, so the logic stays unit-testable
/// and `tool/` scripts can reuse it.
library;

import 'package:spigaa/models.dart';

/// One row of the schedule list: a single class, or several entries of the
/// same subject whose time ranges are continuous (overlapping *or* touching)
/// collapsed into one block.
class ScheduleSlot {
  const ScheduleSlot({
    required this.start,
    required this.end,
    required this.courseName,
    required this.location,
    required this.count,
  });

  /// Original "HH:MM" strings from the API (no re-formatting applied).
  final String start;
  final String end;
  final String courseName;

  /// Distinct rooms of the merged block, joined by `' / '`; a single room
  /// when nothing merged (empty string when the API sent none).
  final String location;

  /// How many API entries this slot stands for (1 when nothing merged).
  final int count;

  /// Whether [now] falls inside this block: start inclusive, end exclusive.
  ///
  /// So back-to-back classes hand the highlight over exactly at the boundary
  /// (10:00–11:00 stops matching at 11:00, when 11:00–12:00 starts). A
  /// malformed range (end at or before start) never matches, instead of
  /// lighting up all day. Time of day only — the caller decides whether the
  /// list shown is even today's (see `ClassSlotCard.isCurrent`).
  bool isRunningAt(DateTime now) {
    final nowMinutes = now.hour * 60 + now.minute;
    final startMinutes = _minutes(start);
    final endMinutes = _minutes(end);
    return startMinutes <= nowMinutes && nowMinutes < endMinutes;
  }
}

/// Sorts [classes] by start time (then end time, then subject) and collapses
/// entries of the same subject whose ranges are continuous — overlapping
/// *or* touching.
///
/// Two ranges are continuous when one starts at or before the other ends
/// (`start <= otherEnd`). Back-to-back classes such as 10:00–11:00 followed by
/// 11:00–12:00 merge into a single 10:00–12:00 block (a class that runs from
/// the first period's start to the last period's end with no break), as do
/// duplicates or partially overlapping blocks (10:00–11:00 + 10:30–11:30 →
/// 10:00–11:30). Continuity is followed transitively, so a chain of pairwise
/// collisions collapses into one block. Different subjects never merge, even
/// when they collide.
///
/// Malformed/missing times count as 00:00 (they sort first).
List<ScheduleSlot> mergeClassSessions(List<ClassSession> classes) {
  final bySubject = <String, List<ClassSession>>{};
  for (final a in classes) {
    bySubject.putIfAbsent(a.courseName.trim(), () => <ClassSession>[]).add(a);
  }

  final slots = <ScheduleSlot>[];
  for (final entry in bySubject.entries) {
    final sorted = entry.value.toList()
      ..sort((a, b) {
        final byStart = _minutes(a.start).compareTo(_minutes(b.start));
        if (byStart != 0) return byStart;
        final byEnd = _minutes(a.end).compareTo(_minutes(b.end));
        if (byEnd != 0) return byEnd;
        return a.location.compareTo(b.location);
      });

    var startTime = sorted.first.start;
    var endTime = sorted.first.end;
    var endMinutes = _minutes(sorted.first.end);
    var locais = <String>[
      if (sorted.first.location.isNotEmpty) sorted.first.location,
    ];
    var count = 1;

    void push() => slots.add(
      ScheduleSlot(
        start: startTime,
        end: endTime,
        courseName: entry.key,
        location: locais.join(' / '),
        count: count,
      ),
    );

    for (final a in sorted.skip(1)) {
      // Sorted by start, so only the end of the block being built matters:
      // a start at or before the block's end means the class is continuous
      // with it (touching counts), so it joins the same block.
      if (_minutes(a.start) <= endMinutes) {
        if (_minutes(a.end) > endMinutes) {
          endMinutes = _minutes(a.end);
          endTime = a.end;
        }
        if (a.location.isNotEmpty && !locais.contains(a.location)) {
          locais.add(a.location);
        }
        count++;
      } else {
        push();
        startTime = a.start;
        endTime = a.end;
        endMinutes = _minutes(a.end);
        locais = [if (a.location.isNotEmpty) a.location];
        count = 1;
      }
    }
    push();
  }

  return slots..sort((a, b) {
    final byStart = _minutes(a.start).compareTo(_minutes(b.start));
    if (byStart != 0) return byStart;
    final byEnd = _minutes(a.end).compareTo(_minutes(b.end));
    if (byEnd != 0) return byEnd;
    return a.courseName.compareTo(b.courseName);
  });
}

/// `"HH:MM"` (or `"HH:MM:SS"`) -> minutes since midnight.
/// Malformed values count as 0 so they sort first instead of crashing.
int _minutes(String hhmm) {
  final parts = hhmm.split(':');
  if (parts.length < 2) return 0;
  final h = int.tryParse(parts[0].trim());
  final m = int.tryParse(parts[1].trim());
  if (h == null || m == null) return 0;
  return h * 60 + m;
}

/// Ordering rules for the "Minhas activities" lists.
///
/// Pure Dart on purpose: no Flutter imports, so the rule stays
/// unit-testable alongside the other domain helpers.
library;

import 'package:spigaa/core/models/classic.dart';

/// Pending activities first (earliest deadline first, dateless last inside
/// each group), then the completed ones the same way — the Home card takes the
/// head of this run and the full screen shows all of it, so what the student
/// still has to prepare for never sits below finished items.
List<Activity> orderActivities(List<Activity> items) {
  // Decorated with the original position so equal keys keep the portal's
  // order (`List.sort` itself is not stable).
  final indexed = [for (var i = 0; i < items.length; i++) (items[i], i)];
  indexed.sort((a, b) {
    final (x, ix) = a;
    final (y, iy) = b;
    if (x.completed != y.completed) return x.completed ? 1 : -1;
    final dx = x.date;
    final dy = y.date;
    if (dx != null && dy != null) {
      final c = dx.compareTo(dy);
      if (c != 0) return c;
    } else if (dx != null) {
      return -1;
    } else if (dy != null) {
      return 1;
    }
    return ix.compareTo(iy);
  });
  return [for (final (x, _) in indexed) x];
}

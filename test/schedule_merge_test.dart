import 'package:flutter_test/flutter_test.dart';

import 'package:student_portal/models.dart';
import 'package:student_portal/domain/schedule_merge.dart';

ClassSession classSession({
  String name = 'DISCIPLINA',
  String location = 'Sala 1',
  String start = '08:00',
  String end = '09:00',
  int order = 0,
}) => ClassSession(
  courseName: name,
  active: true,
  location: location,
  start: start,
  end: end,
  order: order,
);

void main() {
  group('mergeClassSessions', () {
    test('sorts by start time, ignoring the API ordem', () {
      final slots = mergeClassSessions([
        classSession(name: 'C', start: '14:00', end: '15:00', order: 1),
        classSession(name: 'A', start: '06:00', end: '07:00', order: 9),
        classSession(name: 'B', start: '10:00', end: '11:00', order: 4),
      ]);

      expect(slots.map((s) => s.courseName), ['A', 'B', 'C']);
      expect(slots.map((s) => s.start), ['06:00', '10:00', '14:00']);
    });

    test('ties on start break by end time', () {
      final slots = mergeClassSessions([
        classSession(name: 'Longo', start: '08:00', end: '10:00'),
        classSession(name: 'Curto', start: '08:00', end: '09:00'),
      ]);

      expect(slots.map((s) => s.courseName), ['Curto', 'Longo']);
    });

    test('same subject + exact duplicate times collapse into one', () {
      final slots = mergeClassSessions([
        classSession(start: '10:00', end: '11:00', location: 'Sala 1'),
        classSession(start: '10:00', end: '11:00', location: 'Sala 1'),
      ]);

      expect(slots, hasLength(1));
      expect(slots.single.start, '10:00');
      expect(slots.single.end, '11:00');
      expect(slots.single.count, 2);
      expect(slots.single.location, 'Sala 1');
    });

    test('same subject + partial overlap merges into the full span', () {
      final slots = mergeClassSessions([
        classSession(start: '10:00', end: '11:00'),
        classSession(start: '10:30', end: '11:30'),
      ]);

      expect(slots, hasLength(1));
      expect(slots.single.start, '10:00');
      expect(slots.single.end, '11:30');
      expect(slots.single.count, 2);
    });

    test('overlaps chain transitively into a single block', () {
      final slots = mergeClassSessions([
        classSession(start: '08:00', end: '09:00'),
        classSession(start: '08:30', end: '10:00'),
        classSession(start: '09:45', end: '11:00'),
      ]);

      expect(slots, hasLength(1));
      expect(slots.single.start, '08:00');
      expect(slots.single.end, '11:00');
      expect(slots.single.count, 3);
    });

    test('back-to-back classes of the same subject merge into one block', () {
      final slots = mergeClassSessions([
        classSession(start: '10:00', end: '11:00'),
        classSession(start: '11:00', end: '12:00'),
      ]);

      expect(slots, hasLength(1));
      expect(slots.single.start, '10:00');
      expect(slots.single.end, '12:00');
      expect(slots.single.count, 2);
    });

    test('different subjects never merge, even while colliding', () {
      final slots = mergeClassSessions([
        classSession(name: 'SYNTHETIC SUBJECT A', start: '10:00', end: '11:30'),
        classSession(name: 'SYNTHETIC SUBJECT B', start: '10:30', end: '11:00'),
      ]);

      expect(slots, hasLength(2));
      expect(slots.map((s) => s.courseName), [
        'SYNTHETIC SUBJECT A',
        'SYNTHETIC SUBJECT B',
      ]);
    });

    test('merged rooms are deduplicated and joined, in block order', () {
      final slots = mergeClassSessions([
        classSession(start: '10:00', end: '11:00', location: 'Sala 1'),
        classSession(start: '10:30', end: '11:30', location: 'Sala 2'),
        classSession(start: '11:00', end: '12:00', location: 'Sala 1'),
      ]);

      expect(slots.single.location, 'Sala 1 / Sala 2');
      expect(slots.single.end, '12:00');
    });

    test('a touching chain of the same subject merges into one block', () {
      // First block ends at 10:00, second starts at 10:00 (touching -> merges),
      // third overlaps the second. The whole chain becomes one continuous slot.
      final slots = mergeClassSessions([
        classSession(start: '08:00', end: '10:00'),
        classSession(start: '10:00', end: '11:00'),
        classSession(start: '10:45', end: '12:00'),
      ]);

      expect(slots, hasLength(1));
      expect(slots.single.start, '08:00');
      expect(slots.single.end, '12:00');
      expect(slots.single.count, 3);
    });

    test('malformed times do not crash and sort first', () {
      final slots = mergeClassSessions([
        classSession(name: 'OK', start: '10:00', end: '11:00'),
        classSession(name: 'QUEBRADA', start: 'amanhece', end: '???'),
      ]);

      expect(slots, hasLength(2));
      expect(slots.first.courseName, 'QUEBRADA');
    });

    test('empty input stays empty', () {
      expect(mergeClassSessions([]), isEmpty);
    });
  });

  group('ScheduleSlot.isRunningAt', () {
    const slot = ScheduleSlot(
      start: '10:00',
      end: '12:00',
      courseName: 'DISCIPLINA',
      location: 'Sala 1',
      count: 1,
    );

    DateTime at(int hour, [int minute = 0]) =>
        DateTime(2026, 10, 8, hour, minute);

    test('start counts, end does not (exclusive boundary)', () {
      expect(slot.isRunningAt(at(9, 59)), isFalse);
      expect(slot.isRunningAt(at(10, 0)), isTrue);
      expect(slot.isRunningAt(at(11, 59)), isTrue);
      expect(slot.isRunningAt(at(12, 0)), isFalse);
      expect(slot.isRunningAt(at(13, 0)), isFalse);
    });

    test('back-to-back classes hand over exactly at the boundary', () {
      const before = ScheduleSlot(
        start: '10:00',
        end: '11:00',
        courseName: 'A',
        location: '',
        count: 1,
      );
      const after = ScheduleSlot(
        start: '11:00',
        end: '12:00',
        courseName: 'B',
        location: '',
        count: 1,
      );

      // At 11:00 only the next class is "now", never both.
      expect([before, after].where((s) => s.isRunningAt(at(11, 0))), [after]);
    });

    test('malformed or empty ranges never match', () {
      const broken = ScheduleSlot(
        start: 'amanhece',
        end: '???',
        courseName: 'X',
        location: '',
        count: 1,
      );
      expect(broken.isRunningAt(at(0)), isFalse);
      expect(broken.isRunningAt(at(12)), isFalse);

      // End before start is nonsense: never "now" instead of all day.
      const inverted = ScheduleSlot(
        start: '12:00',
        end: '10:00',
        courseName: 'X',
        location: '',
        count: 1,
      );
      expect(inverted.isRunningAt(at(11)), isFalse);
    });

    test('only the clock time matters, not the calendar date', () {
      expect(slot.isRunningAt(DateTime(2020, 1, 1, 11, 30)), isTrue);
      expect(slot.isRunningAt(DateTime(2030, 6, 30, 11, 30)), isTrue);
    });
  });
}

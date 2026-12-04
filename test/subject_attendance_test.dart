import 'package:flutter_test/flutter_test.dart';
import 'package:student_portal/core/models/classic.dart';

SubjectAttendance _subject(int absences, {int max = 12}) {
  return SubjectAttendance(
    courseSection: const CourseSection(courseSectionId: 'a', name: 'Subject A'),
    absences: AbsenceList(
      list: const [],
      totalAbsences: absences,
      maxAbsences: max,
    ),
  );
}

void main() {
  test('a subject at or above its maximum counts as at limit', () {
    expect(_subject(12).isAtLimit, isTrue);
    expect(_subject(13).isAtLimit, isTrue);
    expect(_subject(11).isAtLimit, isFalse);
  });

  test('zero allowed absences counts as at limit', () {
    expect(_subject(0, max: 0).isAtLimit, isTrue);
    expect(_subject(0).isAtLimit, isFalse);
  });
}

// Reconciliation of the per-subject grade rows: `courseSectionId` is the only
// identity, `description` is presentation data, and `retrying` must reflect a
// retry that is actually in flight (docs/recovery-contract.md).

import 'package:flutter_test/flutter_test.dart';

import 'package:spigaa/core/models/grade_subjects.dart';
import 'package:spigaa/core/models/grades.dart';

GradeComponent _comp(String name, num average) => GradeComponent(
  description: name,
  officialAverage: average,
  finalResult: null,
  year: 2026,
  term: 2,
  units: const [],
);

void main() {
  const id = 'section-1';

  test(
    'duplicates with conflicting retry state collapse to one truthful row',
    () {
      // Record A: has the grade but still carries a stale retry flag (the
      // duplicate was left behind by an operation that already finished).
      // Record B: same subject, carries the error of the failed reload.
      final rows = [
        GradeSubjectState(
          courseSectionId: id,
          description: 'Synthetic Course',
          component: _comp('Synthetic Course', 8),
          retrying: true,
          retryAttempt: 2,
        ),
        GradeSubjectState(
          courseSectionId: id,
          description: 'Synthetic Course',
          error: 'boom',
        ),
      ];

      // No retry is in flight for this subject.
      final reconciled = reconcileGradeSubjectRows(rows, activeRetries: {});

      final row = reconciled.single;
      expect(row.courseSectionId, id);
      // Nothing visible is discarded...
      expect(row.hasGrade, isTrue);
      expect(row.component!.officialAverage, 8);
      expect(row.error, 'boom');
      // ...but the stale retry state is not inherited from the duplicate.
      expect(row.retrying, isFalse);
      expect(row.retryAttempt, 0);
    },
  );

  test('a retry that is actually in flight is preserved', () {
    final rows = [
      GradeSubjectState(
        courseSectionId: id,
        description: 'Synthetic Course',
        component: _comp('Synthetic Course', 8),
        retrying: false,
      ),
      GradeSubjectState(
        courseSectionId: id,
        description: 'Synthetic Course',
        retrying: true,
        retryAttempt: 2,
      ),
    ];

    final reconciled = reconcileGradeSubjectRows(rows, activeRetries: {id});

    final row = reconciled.single;
    expect(row.retrying, isTrue);
    // The highest known attempt wins, per the existing lifecycle semantics.
    expect(row.retryAttempt, 2);
    expect(row.hasGrade, isTrue);
  });

  test('an error-only retry stays visible while it is in flight', () {
    final row = GradeSubjectState(
      courseSectionId: id,
      description: 'Synthetic Course',
      error: 'boom',
      retrying: true,
      retryAttempt: 1,
    );

    expect(reconcileGradeSubjectRows([row], activeRetries: {}), hasLength(1));
    final active = reconcileGradeSubjectRows([row], activeRetries: {id}).single;
    expect(active.retrying, isTrue);
    expect(active.retryAttempt, 1);
    expect(active.error, 'boom');
  });

  test('status residue is dropped once no retry is active', () {
    final residue = GradeSubjectState(
      courseSectionId: id,
      description: 'Synthetic Course',
      retrying: true,
      retryAttempt: 1,
    );

    expect(reconcileGradeSubjectRows([residue], activeRetries: {}), isEmpty);
    expect(
      reconcileGradeSubjectRows([residue], activeRetries: {id}),
      hasLength(1),
    );
  });

  test('two sections sharing a description are never merged', () {
    final rows = [
      GradeSubjectState(
        courseSectionId: 'section-a',
        description: 'Synthetic Course',
        component: _comp('Synthetic Course', 3),
      ),
      GradeSubjectState(
        courseSectionId: 'section-b',
        description: 'Synthetic Course',
        component: _comp('Synthetic Course', 7),
      ),
    ];

    final reconciled = reconcileGradeSubjectRows(rows, activeRetries: {});

    expect(reconciled, hasLength(2));
    expect(reconciled.map((s) => s.courseSectionId), [
      'section-a',
      'section-b',
    ]);
    expect(reconciled[0].component!.officialAverage, 3);
    expect(reconciled[1].component!.officialAverage, 7);
  });

  test('first-occurrence order is preserved', () {
    final rows = [
      GradeSubjectState(
        courseSectionId: 'b',
        description: 'B',
        component: _comp('B', 1),
      ),
      GradeSubjectState(
        courseSectionId: 'a',
        description: 'A',
        component: _comp('A', 2),
      ),
      GradeSubjectState(
        courseSectionId: 'b',
        description: 'B placeholder',
        error: 'boom',
      ),
    ];

    final reconciled = reconcileGradeSubjectRows(rows, activeRetries: {});

    expect(reconciled.map((s) => s.courseSectionId), ['b', 'a']);
    // The display name keeps the real name, never the id placeholder.
    expect(reconciled.first.description, 'B');
  });
  test('provenance is preserved by copyWith and row merging', () {
    final provisionalComponent = _comp('Synthetic Course', 8);
    final classicComponent = _comp('Synthetic Course', 3);
    final provisional = GradeSubjectState(
      courseSectionId: id,
      description: 'Synthetic Course',
      component: provisionalComponent,
      source: GradeSource.apiProvisional,
    );

    expect(provisional.isProvisional, isTrue);
    // Omitting source keeps it; passing null clears it explicitly.
    expect(provisional.copyWith(retrying: true).source, GradeSource.apiProvisional);
    expect(provisional.copyWith(source: null).source, isNull);
    expect(
      provisional.copyWith(source: GradeSource.sigaaClassic).source,
      GradeSource.sigaaClassic,
    );

    final merged = reconcileGradeSubjectRows([
      provisional,
      GradeSubjectState(
        courseSectionId: id,
        description: 'Synthetic Course',
        error: 'boom',
      ),
    ], activeRetries: {}).single;
    expect(merged.source, GradeSource.apiProvisional);
    expect(merged.error, 'boom');

    final verified = GradeSubjectState(
      courseSectionId: id,
      description: 'Synthetic Course',
      component: classicComponent,
      source: GradeSource.sigaaClassic,
    );
    expect(verified, isNot(provisional));
  });

}

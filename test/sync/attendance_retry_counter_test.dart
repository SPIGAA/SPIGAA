// Step 8 remediation — attendance retry reporting (plan §6.3).
//
// A retry that fails with a missing `.listing` scaffold is an incomplete
// result: the previous cached row is kept and the streak is counted for that
// section only. A malformed page is a format error and must not be counted.

import 'package:flutter_test/flutter_test.dart';

import 'package:student_portal/core/models/classic.dart';
import 'package:student_portal/data/cache/cache_repository.dart';
import 'package:student_portal/data/classic/classic.dart';
import 'package:student_portal/data/sync/resource_spec.dart';
import 'package:student_portal/data/sync/sync_coordinator.dart';
import 'package:student_portal/data/sync/sync_engine.dart';
import 'package:student_portal/data/sync/sync_notice.dart';
import 'package:student_portal/data/sync/sync_state.dart';
import 'package:student_portal/features/classic/classic_content_controller.dart';

import '../cache/fake_cache_store.dart';
import '../classic_fixtures.dart';

const _portalPath = ClassicApi.portalPath;
const _courseOpenPath = '/sigaa/portais/discente/discente.jsf';
const _attendancePath = '/sigaa/ensino/turma/consultar_turma.jsf';

/// The class marker every attendance response carries.
const _courseHeader =
    '<div id="linkCodigoTurma">TEST101 - SYNTHETIC COURSE - 2026/2</div>';

/// A response without the `.listing` scaffold: the parser rejects it as
/// incomplete, so the section keeps its previous cached row.
const _incompleteAttendancePage = '<html><body>$_courseHeader</body></html>';

/// A response with the scaffold but without the totals: malformed, not
/// incomplete — it must not count toward the incomplete streak.
const _malformedAttendancePage =
    '<html><body>$_courseHeader<table class="listing"></table></body></html>';

/// The same class page with a different total, so a recovered row differs
/// from the cached one.
String _changedAttendancePage() =>
    fixture('attendance.html')
        .replaceFirst('<strong>1</strong>', '<strong>3</strong>');

List<CourseSection> _sections() =>
    parseCourseSections(parseDocument(fixture('portal_two_courses.html')));

/// A source that answers the attendance page with the given pages, in order.
FakeClassicSource _attendanceSource(List<String> attendancePages) {
  final source = FakeClassicSource()
    ..onGet(_portalPath, fixture('portal_two_courses.html'))
    ..onPost(_courseOpenPath, fixture('course_base.html'));
  for (final page in attendancePages) {
    source.onPost(_attendancePath, page);
  }
  return source;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakeCacheStore store;
  late CacheRepository repository;
  late SyncCoordinator coordinator;
  late DateTime now;

  setUp(() {
    now = DateTime.utc(2026, 1, 1, 12);
    store = FakeCacheStore();
    repository = CacheRepository(
      store: store,
      accountKey: () => 'test_account',
      clock: () => now,
    );
    coordinator = SyncCoordinator(
      engine: SyncEngine(repository: repository),
      repository: repository,
      clock: () => now,
    );
  });

  test('an incomplete retry increments the counter of that section', () async {
    final source = _attendanceSource([
      fixture('attendance.html'),
      fixture('attendance.html'),
      _incompleteAttendancePage,
    ]);
    final controller = ClassicContentController(
      source: source,
      coordinator: coordinator,
    );
    addTearDown(controller.dispose);

    await controller.ensureAttendance();
    final sections = _sections();
    expect(controller.attendance, hasLength(2));

    await controller.retryAttendance(sections.first);

    final state = coordinator.stateFor(
      'attendance',
      scope: sections.first.courseSectionId,
    );
    expect(state.consecutiveIncomplete, 1);
    expect(state.lastOutcome, SyncOutcome.incomplete);
    // The untouched section keeps its own state.
    expect(
      coordinator
          .stateFor('attendance', scope: sections.last.courseSectionId)
          .consecutiveIncomplete,
      0,
    );
    // The previous valid row is still cached and unchanged.
    final records = await coordinator.readAllCached(ResourceCatalog.attendance);
    final kept = records.firstWhere(
      (r) => r.scope == sections.first.courseSectionId,
    );
    expect(kept.value.absences, isNotNull);
  });

  test('repeated incomplete retries reach the escalation threshold', () async {
    final source = _attendanceSource([
      fixture('attendance.html'),
      fixture('attendance.html'),
      _incompleteAttendancePage,
      _incompleteAttendancePage,
      _incompleteAttendancePage,
    ]);
    final controller = ClassicContentController(
      source: source,
      coordinator: coordinator,
    );
    addTearDown(controller.dispose);

    await controller.ensureAttendance();
    final section = _sections().first;

    for (var i = 0; i < 3; i++) {
      await controller.retryAttendance(section);
    }

    final state = coordinator.stateFor(
      'attendance',
      scope: section.courseSectionId,
    );
    expect(state.consecutiveIncomplete, 3);
    expect(
      coordinator.notices.where(
        (n) => n.kind == SyncNoticeKind.failed && n.resource == 'attendance',
      ),
      isNotEmpty,
    );
  });

  test('a malformed retry does not increment the counter', () async {
    final source = _attendanceSource([
      fixture('attendance.html'),
      fixture('attendance.html'),
      _malformedAttendancePage,
    ]);
    final controller = ClassicContentController(
      source: source,
      coordinator: coordinator,
    );
    addTearDown(controller.dispose);

    await controller.ensureAttendance();
    final section = _sections().first;

    await controller.retryAttendance(section);

    final state = coordinator.stateFor(
      'attendance',
      scope: section.courseSectionId,
    );
    expect(state.consecutiveIncomplete, 0);
    expect(state.lastOutcome, isNot(SyncOutcome.incomplete));
  });

  test('a successful retry persists the row and resets the counter', () async {
    final source = _attendanceSource([
      fixture('attendance.html'),
      fixture('attendance.html'),
      _incompleteAttendancePage,
      _changedAttendancePage(),
    ]);
    final controller = ClassicContentController(
      source: source,
      coordinator: coordinator,
    );
    addTearDown(controller.dispose);

    await controller.ensureAttendance();
    final section = _sections().first;

    await controller.retryAttendance(section);
    expect(
      coordinator
          .stateFor('attendance', scope: section.courseSectionId)
          .consecutiveIncomplete,
      1,
    );

    await controller.retryAttendance(section);

    final state = coordinator.stateFor(
      'attendance',
      scope: section.courseSectionId,
    );
    expect(state.consecutiveIncomplete, 0);
    expect(state.lastOutcome, SyncOutcome.success);

    final records = await coordinator.readAllCached(ResourceCatalog.attendance);
    final recovered = records.firstWhere(
      (r) => r.scope == section.courseSectionId,
    );
    expect(recovered.value.absences, isNotNull);
    expect(recovered.value.absences!.totalAbsences, 3);
  });

  test('concurrent retries of one section count a single attempt', () async {
    final source = _attendanceSource([
      fixture('attendance.html'),
      fixture('attendance.html'),
      _incompleteAttendancePage,
    ]);
    final controller = ClassicContentController(
      source: source,
      coordinator: coordinator,
    );
    addTearDown(controller.dispose);

    await controller.ensureAttendance();
    final section = _sections().first;

    final first = controller.retryAttendance(section);
    final second = controller.retryAttendance(section);
    await Future.wait(<Future<void>>[first, second]);

    final state = coordinator.stateFor(
      'attendance',
      scope: section.courseSectionId,
    );
    expect(state.consecutiveIncomplete, 1);
  });
}

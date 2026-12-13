// Step 9 — the attendance composite activity bracket (outline §9.1 row 3, R-4).
//
// The attendance batch and each row retry are composite operations over many
// scoped reads, so their progress is reported on the unscoped `attendance`
// key: the attendance screen reads exactly that key for its
// `SyncStatusIndicator` (`attendance_screen.dart:186`), which shows the
// spinner while `activity == syncing`.
//
// The bracket must begin before the operation, end on every terminal path,
// never clear the activity of a newer operation, and never outlive the
// operations it describes.

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';

import 'package:student_portal/core/models/classic.dart';
import 'package:student_portal/data/cache/cache_repository.dart';
import 'package:student_portal/data/classic/classic.dart';
import 'package:student_portal/data/sync/sync_coordinator.dart';
import 'package:student_portal/data/sync/sync_engine.dart';
import 'package:student_portal/data/sync/sync_state.dart';
import 'package:student_portal/features/classic/classic_content_controller.dart';

import '../cache/fake_cache_store.dart';
import '../classic_fixtures.dart';

const _portalPath = ClassicApi.portalPath;
const _courseOpenPath = '/sigaa/portais/discente/discente.jsf';
const _attendancePath = '/sigaa/ensino/turma/consultar_turma.jsf';

/// The attendance source with gates on the portal read and on the absences
/// read, so a test can hold an operation mid-flight.
class _GatedAttendanceSource extends FakeClassicSource {
  // The gate a held request waits on, and the flag that says the next read
  // must wait for it. The gate stays reachable after a request took it, so
  // the test can always release it.
  Completer<void>? _portalGate;
  bool _portalArmed = false;
  Completer<void>? _portalEntered;
  Completer<void>? _attendanceGate;
  bool _attendanceArmed = false;
  Completer<void>? _attendanceEntered;

  /// Holds the next portal read.
  void holdPortalRead() {
    _portalGate = Completer<void>();
    _portalArmed = true;
    _portalEntered = Completer<void>();
  }

  /// Completes when a portal read reaches the gate.
  Future<void> portalEntered() => _portalEntered!.future;

  void releasePortalRead() => _portalGate?.complete();

  /// Holds the next absences read (the last request of a row read).
  void holdAbsencesRead() {
    _attendanceGate = Completer<void>();
    _attendanceArmed = true;
    _attendanceEntered = Completer<void>();
  }

  /// Completes when an absences read reaches the gate.
  Future<void> absencesEntered() => _attendanceEntered!.future;

  void releaseAbsencesRead() => _attendanceGate?.complete();

  @override
  Future<String> get(String path) async {
    if (path == _portalPath && _portalArmed) {
      _portalArmed = false;
      final gate = _portalGate!;
      _portalEntered!.complete();
      await gate.future;
    }
    return super.get(path);
  }

  @override
  Future<String> post(Uri action, Map<String, String> fields) async {
    if (action.path == _attendancePath && _attendanceArmed) {
      _attendanceArmed = false;
      final gate = _attendanceGate!;
      _attendanceEntered!.complete();
      await gate.future;
    }
    return super.post(action, fields);
  }
}

_GatedAttendanceSource _attendanceSource() => _GatedAttendanceSource()
  ..onGet(_portalPath, fixture('portal_two_courses.html'))
  ..onPost(_courseOpenPath, fixture('course_base.html'))
  ..onPost(_attendancePath, fixture('attendance.html'));

List<CourseSection> _sections() =>
    parseCourseSections(parseDocument(fixture('portal_two_courses.html')));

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

  ClassicContentController controllerFor(ClassicHtmlSource source) {
    final controller = ClassicContentController(
      source: source,
      coordinator: coordinator,
    );
    addTearDown(controller.dispose);
    return controller;
  }

  test('the attendance batch publishes syncing on the unscoped key', () async {
    final source = _attendanceSource();
    final controller = controllerFor(source);

    source.holdPortalRead();
    final pending = controller.ensureAttendance();
    await source.portalEntered();

    expect(coordinator.stateFor('attendance').activity, SyncActivity.syncing);

    source.releasePortalRead();
    await pending;

    expect(coordinator.stateFor('attendance').activity, SyncActivity.idle);
    expect(controller.attendance, hasLength(2));
  });

  test('a failed attendance load ends the activity', () async {
    // A source without fixtures: the portal read fails.
    final controller = controllerFor(FakeClassicSource());

    await controller.ensureAttendance();

    expect(controller.attendanceError, isNotNull);
    expect(coordinator.stateFor('attendance').activity, SyncActivity.idle);
  });

  test('invalidateAll releases the activity of an in-flight load', () async {
    final source = _attendanceSource();
    final controller = controllerFor(source);

    source.holdPortalRead();
    final pending = controller.ensureAttendance();
    await source.portalEntered();
    expect(coordinator.stateFor('attendance').activity, SyncActivity.syncing);

    // A relink or logout drops every operation: the activity must not
    // outlive them.
    controller.invalidateAll();
    expect(coordinator.stateFor('attendance').activity, SyncActivity.idle);

    source.releasePortalRead();
    await pending;
    await pumpEventQueue();

    // The late completion must not resurrect the activity.
    expect(coordinator.stateFor('attendance').activity, SyncActivity.idle);
  });

  test('a retry publishes syncing on the unscoped key', () async {
    final source = _attendanceSource();
    final controller = controllerFor(source);
    await controller.ensureAttendance();
    expect(coordinator.stateFor('attendance').activity, SyncActivity.idle);

    final sections = _sections();
    source.holdAbsencesRead();
    final retry = controller.retryAttendance(sections.first);
    await source.absencesEntered();

    expect(coordinator.stateFor('attendance').activity, SyncActivity.syncing);

    source.releaseAbsencesRead();
    await retry;

    expect(coordinator.stateFor('attendance').activity, SyncActivity.idle);
  });

  test(
    'a finished retry does not clear the activity of a running batch',
    () async {
      final source = _attendanceSource();
      final controller = controllerFor(source);
      await controller.ensureAttendance();

      final sections = _sections();
      source.holdAbsencesRead();
      final retry = controller.retryAttendance(sections.first);
      await source.absencesEntered();
      expect(coordinator.stateFor('attendance').activity, SyncActivity.syncing);

      // The refresh is queued behind the retry, but it already owns an
      // activity of its own.
      final refresh = controller.refreshAttendance();

      // Release the retry and hold the refresh's absences read instead.
      source.releaseAbsencesRead();
      source.holdAbsencesRead();
      await source.absencesEntered();
      await retry;

      // The retry ended, but the batch is still running: the activity must
      // not fall back to idle.
      expect(coordinator.stateFor('attendance').activity, SyncActivity.syncing);

      source.releaseAbsencesRead();
      await refresh;

      expect(coordinator.stateFor('attendance').activity, SyncActivity.idle);
    },
  );
}

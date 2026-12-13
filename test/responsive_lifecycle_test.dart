// Responsive lifecycle regression matrix A-F.
//
// A responsive SIGAA shell must not re-scrape when only the layout changes.
// These tests mount the real HomeShell over an AppState whose transport is an
// in-memory fixture source (never a WebView), then compare transport logs and
// controller value identities across rebuilds, resize transitions, relinks,
// session recovery and logout.

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:webview_all/webview_all.dart';

import 'package:student_portal/app/navigation.dart';
import 'package:student_portal/data/classic/classic.dart';
import 'package:student_portal/features/attendance/attendance_screen.dart';
import 'package:student_portal/features/classic/classic_data_controller.dart';
import 'package:student_portal/features/courses/courses_screen.dart';
import 'package:student_portal/features/home/home_shell.dart';
import 'package:student_portal/state/app_state.dart';
import 'package:student_portal/state/classic_credentials.dart';

import 'classic_fixtures.dart';
import 'localized_app.dart';

const _portalPath = ClassicApi.portalPath;
const _courseOpenPath = '/sigaa/portais/discente/discente.jsf';
const _attendancePath = '/sigaa/ensino/turma/consultar_turma.jsf';

/// One suspended portal read. A test waits on [entered] to know the request is
/// actually in flight, then completes [release] to answer it.
class _Hold {
  final entered = Completer<void>();
  final release = Completer<void>();
}

/// Fixture transport with two test hooks:
/// - `holdNext` suspends the next portal GET; `holdAll` suspends every portal
///   GET started after it is set;
/// - a mutable portal page (`portalHtml`) so a test can simulate a relink to a
///   different account without editing the shared fixtures.
///
/// Portal GETs are logged before the gate is awaited, so the transport log
/// proves a request was started even while it is still suspended.
class _TestSource extends FakeClassicSource {
  _TestSource(this.portalHtml);

  String portalHtml;
  bool holdAll = false;
  Object? nextPortalError;

  int portalGets = 0;
  final _queuedHolds = <_Hold>[];
  final _activeHolds = <_Hold>[];

  _Hold holdNext() {
    final hold = _Hold();
    _queuedHolds.add(hold);
    return hold;
  }

  void releaseAll() {
    holdAll = false;
    for (final hold in [..._activeHolds, ..._queuedHolds]) {
      if (!hold.release.isCompleted) hold.release.complete();
    }
    _activeHolds.clear();
    _queuedHolds.clear();
  }

  @override
  Future<String> get(String path) async {
    if (path != _portalPath) return super.get(path);

    portalGets++;
    log.add('GET $path');

    final error = nextPortalError;
    nextPortalError = null;
    if (error != null) throw error;

    final html = portalHtml;
    _Hold? hold;
    if (_queuedHolds.isNotEmpty) {
      hold = _queuedHolds.removeAt(0);
    } else if (holdAll) {
      hold = _Hold();
    }
    if (hold != null) {
      _activeHolds.add(hold);
      if (!hold.entered.isCompleted) hold.entered.complete();
      await hold.release.future;
      _activeHolds.remove(hold);
    }
    return html;
  }
}

/// The production portal is one page feeding every card. The fixtures split
/// that page in two (summary/news/activities in `portal.html`, two classes in
/// `portal_two_courses.html`), so tests serve a merged document with the
/// two-class table replacing the single-class one.
String _combinedPortal() {
  final two = fixture('portal_two_courses.html');
  final one = fixture('portal.html');
  const open = '<section id="turmas-portal">';
  const close = '</section>';
  final twoStart = two.indexOf(open);
  final twoEnd = two.indexOf(close, twoStart) + close.length;
  final oneStart = one.indexOf(open);
  final oneEnd = one.indexOf(close, oneStart) + close.length;
  return one.replaceRange(oneStart, oneEnd, two.substring(twoStart, twoEnd));
}

_TestSource _twoCourseSource() => _TestSource(_combinedPortal())
  ..onPost(_courseOpenPath, fixture('course_base.html'))
  ..onPost(_attendancePath, fixture('attendance.html'));

/// Avoids the secure-storage plugin (which never answers in the test binding).
class _StubCredentials extends ClassicCredentialsStore {
  @override
  Future<void> save(String username, String password) async {}

  @override
  Future<ClassicCredentials?> read() async => null;

  @override
  Future<void> clear() async {}
}

AppState _linkedState(_TestSource source) {
  SharedPreferences.setMockInitialValues({});
  // Deliberately not registered as a tear-down: `testWidgets` may unmount the
  // shell after tear-downs run, and `ClassicDataHost.dispose` then touches a
  // disposed controller. The plain (non-widget) test disposes explicitly.
  final state = AppState(
    classicSourceOverride: source,
    classicCredentials: _StubCredentials(),
  );
  state.classicLinked = true;
  return state;
}

/// Populates every controller slot directly. HomeShell mounts cards lazily (the
/// Overview list scrolls), so the matrix must not depend on which cards happen
/// to be on screen when it snapshots.
Future<void> _loadAll(AppState state) {
  final content = state.classicContent;
  return Future.wait([
    content.ensureCourses(),
    content.ensureNews(),
    content.ensureActivities(),
    content.ensureAcademicSummary(),
    content.ensureAttendance(),
  ]);
}

/// Resizes the test viewport; `pumpLocalized` pins DPR to 1 and registers
/// `tester.view.reset` on teardown.
Future<void> _resize(WidgetTester tester, double width) async {
  tester.view.physicalSize = Size(width, 900);
  await tester.pumpAndSettle();
}

Future<void> _selectTab(WidgetTester tester, AppState state, int tab) async {
  state.selectHomeTab(tab);
  await tester.pumpAndSettle();
}

/// Scopes a text assertion to the destination the test actually selected,
/// because IndexedStack keeps the other screens mounted in the same tree.
Finder _inCourses(String text) =>
    find.descendant(of: find.byType(CoursesScreen), matching: find.text(text));

Finder _inAttendance(String text) => find.descendant(
  of: find.byType(AttendanceScreen),
  matching: find.text(text),
);

void main() {
  group('responsive lifecycle', () {
    testWidgets('A: loaded data survives a full shell reconstruction', (
      tester,
    ) async {
      final fake = _twoCourseSource();
      final state = _linkedState(fake);
      final content = state.classicContent;

      await pumpLocalized(tester, HomeShell(state: state));
      await _loadAll(state);
      await tester.pumpAndSettle();

      expect(find.byType(WebViewWidget), findsNothing);
      expect(content.courses, isNotNull);
      expect(content.news, isNotNull);
      expect(content.activities, isNotNull);
      expect(content.academicSummary, isNotNull);

      await _selectTab(tester, state, HomeTabs.courses);
      expect(_inCourses('Synthetic Course A'), findsOneWidget);

      final logBefore = List<String>.of(fake.log);
      final coursesBefore = content.courses;
      final newsBefore = content.news;
      final activitiesBefore = content.activities;
      final summaryBefore = content.academicSummary;
      final attendanceBefore = content.attendance;

      // Destroy the shell, then rebuild it over the same AppState/controller.
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      await pumpLocalized(tester, HomeShell(state: state));
      await tester.pumpAndSettle();

      expect(fake.log, logBefore);
      expect(identical(content.courses, coursesBefore), isTrue);
      expect(identical(content.news, newsBefore), isTrue);
      expect(identical(content.activities, activitiesBefore), isTrue);
      expect(identical(content.academicSummary, summaryBefore), isTrue);
      expect(identical(content.attendance, attendanceBefore), isTrue);
      expect(find.byType(WebViewWidget), findsNothing);
      expect(_inCourses('Synthetic Course A'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'B: reconstruction and resize while in flight do not duplicate',
      (tester) async {
        final fake = _twoCourseSource()..holdAll = true;
        final state = _linkedState(fake);
        final content = state.classicContent;

        await pumpLocalized(tester, HomeShell(state: state), settle: false);
        await tester.pump();
        await tester.pump();

        expect(fake.portalGets, greaterThan(0));
        expect(content.coursesLoading, isTrue);

        final requestsBefore = fake.portalGets;
        final logBefore = List<String>.of(fake.log);

        // Reconstructing the shell while the read is suspended must join the
        // controller's in-flight operation, not start another one.
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        await pumpLocalized(tester, HomeShell(state: state), settle: false);
        await tester.pump();
        await tester.pump();

        expect(fake.portalGets, requestsBefore);
        expect(fake.log, logBefore);
        expect(content.coursesLoading, isTrue);

        // A resize mid-flight is likewise not a new logical operation.
        tester.view.physicalSize = const Size(800, 900);
        await tester.pump();
        expect(fake.portalGets, requestsBefore);
        expect(fake.log, logBefore);

        fake.releaseAll();
        await tester.pumpAndSettle();

        expect(content.courses, hasLength(2));
        expect(content.coursesLoading, isFalse);
        expect(find.byType(WebViewWidget), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('C: repeated width transitions never refetch', (tester) async {
      final fake = _twoCourseSource();
      final state = _linkedState(fake);
      final content = state.classicContent;

      await pumpLocalized(tester, HomeShell(state: state));
      await _loadAll(state);
      await _selectTab(tester, state, HomeTabs.attendance);
      expect(content.attendance, hasLength(2));
      expect(_inAttendance('Synthetic Course A'), findsOneWidget);

      final logBefore = List<String>.of(fake.log);
      final coursesBefore = content.courses;
      final newsBefore = content.news;
      final activitiesBefore = content.activities;
      final summaryBefore = content.academicSummary;
      final attendanceBefore = content.attendance;

      for (final width in <double>[
        599,
        600,
        800,
        1024,
        1100,
        1200,
        1440,
        390,
      ]) {
        await _resize(tester, width);

        expect(fake.log, logBefore, reason: 'width $width');
        expect(identical(content.courses, coursesBefore), isTrue);
        expect(identical(content.news, newsBefore), isTrue);
        expect(identical(content.activities, activitiesBefore), isTrue);
        expect(identical(content.academicSummary, summaryBefore), isTrue);
        expect(identical(content.attendance, attendanceBefore), isTrue);
        expect(_inAttendance('Synthetic Course A'), findsOneWidget);
        expect(tester.takeException(), isNull, reason: 'width $width');
      }
    });

    testWidgets('D: explicit refresh is one operation and survives a resize', (
      tester,
    ) async {
      final fake = _twoCourseSource();
      final state = _linkedState(fake);
      final content = state.classicContent;

      await pumpLocalized(tester, HomeShell(state: state));
      await _loadAll(state);
      await _selectTab(tester, state, HomeTabs.courses);

      final logBefore = List<String>.of(fake.log);
      final oldCourses = content.courses;

      final hold = fake.holdNext();
      final refresh = content.refreshCourses();
      await tester.pump();

      expect(fake.log.length, logBefore.length + 1);
      expect(content.coursesLoading, isTrue);
      expect(identical(content.courses, oldCourses), isTrue);
      expect(_inCourses('Synthetic Course A'), findsOneWidget);

      // A concurrent ensure joins the refresh instead of starting another one.
      final joined = content.ensureCourses();
      expect(identical(joined, refresh), isTrue);
      expect(fake.log.length, logBefore.length + 1);

      // A layout change while the refresh is in flight adds no request.
      tester.view.physicalSize = const Size(800, 900);
      await tester.pump();
      expect(fake.log.length, logBefore.length + 1);

      hold.release.complete();
      await refresh;
      await tester.pumpAndSettle();

      expect(fake.log.length, logBefore.length + 1);
      expect(content.coursesLoading, isFalse);
      expect(content.coursesError, isNull);
      expect(identical(content.courses, oldCourses), isFalse);
      expect(_inCourses('Synthetic Course A'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'D: failed refresh keeps stale data and ensure never auto-retries',
      (tester) async {
        final fake = _twoCourseSource();
        final state = _linkedState(fake);
        final content = state.classicContent;

        await pumpLocalized(tester, HomeShell(state: state));
        await _loadAll(state);
        await _selectTab(tester, state, HomeTabs.courses);
        expect(content.courses, isNotNull);

        fake.nextPortalError = const ClassicFormatException(
          'synthetic refresh',
        );
        await content.refreshCourses();
        await tester.pumpAndSettle();

        // A failed refresh never blanks a usable list: the previous data stays
        // visible and the failure is not surfaced as an empty/error state.
        expect(content.courses, isNotNull);
        expect(content.coursesError, isNull);
        expect(content.coursesLoading, isFalse);

        final requestsAfterError = fake.log.length;
        await content.ensureCourses();
        await tester.pumpAndSettle();
        expect(
          fake.log.length,
          requestsAfterError,
          reason: 'ensure must not auto-retry while data is already shown',
        );

        await content.refreshCourses();
        await tester.pumpAndSettle();
        expect(content.coursesError, isNull);
        expect(content.courses, isNotNull);
        expect(_inCourses('Synthetic Course A'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('E: relink invalidates, reloads and ignores the stale read', (
      tester,
    ) async {
      final fake = _twoCourseSource();
      final state = _linkedState(fake);
      final content = state.classicContent;

      await pumpLocalized(tester, HomeShell(state: state));
      await _loadAll(state);
      await _selectTab(tester, state, HomeTabs.courses);
      expect(content.courses, hasLength(2));

      // Hold a refresh against the old account while the relink happens.
      final hold = fake.holdNext();
      final stale = content.refreshCourses();
      await tester.pump();
      expect(content.coursesLoading, isTrue);

      fake.portalHtml = fixture('portal.html');
      await state.markClassicLinked(rewarm: true);
      await tester.pump();

      // The relink invalidated the data. The reload it triggers waits for the
      // stale read to settle: the shared transport carries one logical
      // operation at a time.
      expect(content.courses, isNull);

      // Let the superseded transport finish; it must not overwrite the relink.
      hold.release.complete();
      await stale;
      await tester.pumpAndSettle();

      expect(content.courses, isNotNull);
      expect(content.courses, hasLength(1));
      expect(content.courses!.single.name, 'Synthetic Course');
      expect(_inCourses('Synthetic Course A'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    test('E: needsRelink->warming->ready invalidates once; rewarm:false keeps a load', () async {
      final fake = _twoCourseSource();
      final state = _linkedState(fake);
      final content = state.classicContent;

      await content.ensureCourses();
      expect(content.courses, isNotNull);

      state.classicData.status = ClassicDataStatus.needsRelink;
      state.classicData.notifyListeners();
      expect(
        content.courses,
        isNotNull,
        reason: 'needsRelink keeps data visible',
      );

      // Automatic re-authentication passes through warming; recovery must not
      // depend on a direct needsRelink -> ready edge.
      state.classicData.status = ClassicDataStatus.warming;
      state.classicData.notifyListeners();
      expect(
        content.courses,
        isNotNull,
        reason: 'warming keeps data visible until the session is ready',
      );

      state.classicData.status = ClassicDataStatus.ready;
      state.classicData.notifyListeners();
      expect(content.courses, isNull, reason: 'ready after relink invalidates');

      // A load started after the invalidation must survive automatic recovery;
      // `rewarm: false` must not invalidate a second time.
      final hold = fake.holdNext();
      final load = content.ensureCourses();
      await hold.entered.future;
      expect(content.coursesLoading, isTrue);

      await state.markClassicLinked(rewarm: false);
      expect(
        content.coursesLoading,
        isTrue,
        reason: 'rewarm:false must not discard the in-flight load',
      );

      hold.release.complete();
      await load;
      expect(content.courses, isNotNull);
      expect(content.courses, hasLength(2));
      state.dispose();
    });

    testWidgets(
      'E: logout clears the cache and late completions cannot restore',
      (tester) async {
        final fake = _twoCourseSource();
        final state = _linkedState(fake);
        final content = state.classicContent;

        await pumpLocalized(tester, HomeShell(state: state));
        await _loadAll(state);
        await _selectTab(tester, state, HomeTabs.attendance);
        expect(content.attendance, hasLength(2));

        final hold = fake.holdNext();
        final stale = content.refreshCourses();
        await tester.pump();
        expect(content.coursesLoading, isTrue);

        // The logout fences the transport: it waits for the in-flight read to
        // settle before it purges the session.
        final logout = state.logout();
        hold.release.complete();
        await stale;
        await logout;
        await tester.pumpAndSettle();

        expect(content.courses, isNull);
        expect(content.news, isNull);
        expect(content.activities, isNull);
        expect(content.academicSummary, isNull);
        expect(content.attendance, isNull);
        expect(content.coursesError, isNull);
        expect(content.attendanceError, isNull);
        expect(state.classicLinked, isFalse);
        expect(find.text('Synthetic Course A'), findsNothing);
        // Logout resets the destination to Overview; open Attendance again so
        // its unlinked prompt is on screen.
        await _selectTab(tester, state, HomeTabs.attendance);
        expect(
          _inAttendance('Vincule o SIGAA para ver sua frequência.'),
          findsOneWidget,
        );

        await tester.pumpAndSettle();

        expect(content.courses, isNull);
        expect(content.attendance, isNull);
        expect(find.text('Synthetic Course A'), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('F: retrying one class leaves the other row untouched', (
      tester,
    ) async {
      final fake = _twoCourseSource();
      final state = _linkedState(fake);
      final content = state.classicContent;

      await pumpLocalized(tester, HomeShell(state: state));
      await _selectTab(tester, state, HomeTabs.attendance);

      final rows = content.attendance!;
      expect(rows, hasLength(2));
      final firstBefore = rows[0];
      final secondBefore = rows[1];
      final firstId = firstBefore.courseSection.courseSectionId;
      final secondId = secondBefore.courseSection.courseSectionId;
      expect(firstId, isNot(secondId));

      final requestsBefore = fake.log.length;
      final retry = content.retryAttendance(firstBefore.courseSection);

      // The retry set is populated synchronously, before the read completes.
      expect(content.attendanceRetrying, {firstId});
      await retry;
      await tester.pumpAndSettle();

      expect(content.attendance, hasLength(2));
      expect(identical(content.attendance![1], secondBefore), isTrue);
      expect(content.attendance![1].courseSection.courseSectionId, secondId);
      expect(content.attendance![0].error, isNull);
      expect(content.attendance![0].absences, isNotNull);
      expect(content.attendanceRetrying, isEmpty);
      expect(fake.log.length, greaterThan(requestsBefore));

      // A relink to a different account must replace, not merge, the old rows.
      fake.portalHtml = fixture('portal.html');
      await state.markClassicLinked(rewarm: true);
      await tester.pumpAndSettle();

      expect(content.attendance, isNotNull);
      expect(content.attendance, hasLength(1));
      expect(content.attendance!.single.courseSection.name, 'Synthetic Course');
      expect(_inAttendance('Synthetic Course A'), findsNothing);
      expect(_inAttendance('Synthetic Course B'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });
}

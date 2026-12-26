// Shell: the five destinations and the off-screen SIGAA host staying out
// of the way while unlinked.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:spigaa/core/models/classic.dart';
import 'package:spigaa/core/navigation.dart';
import 'package:spigaa/data/cache/academic_cache.dart';
import 'package:spigaa/features/grades/grades_screen.dart';
import 'package:spigaa/features/home/home_shell.dart';
import 'package:spigaa/features/schedule/schedule_screen.dart';
import 'package:spigaa/integration/classic/classic_data_host.dart';
import 'package:spigaa/state/app_state.dart';
import 'package:spigaa/state/classic_credentials.dart';
import 'package:spigaa/widgets/user_avatar.dart';
import 'package:webview_all/webview_all.dart';

import 'classic_fixtures.dart';
import 'localized_app.dart';

/// Credential store keeping the linked account stable across the restore.
class _FixedCreds extends ClassicCredentialsStore {
  _FixedCreds(this.credentials);

  final ClassicCredentials? credentials;

  @override
  Future<ClassicCredentials?> read() async => credentials;

  @override
  Future<void> save(String username, String password) async {}

  @override
  Future<void> clear() async {}
}

/// Builds an [AppState] in [AppStatus.restoreError] with hydratable cached
/// classic data, mirroring the offline-restore flow end to end.
Future<AppState> _restoreErrorState() async {
  final temp = await Directory.systemTemp.createTemp('spigaa-shell-banner-');
  addTearDown(() => temp.delete(recursive: true));
  final cache = ClassicAcademicCache(rootDirectory: temp);
  final sync = ClassicAcademicSyncService(cache: cache);
  final scope = classicCacheAccountScope('alice');
  await sync.recordCourseSections(scope, const [
    CourseSection(courseSectionId: 'A', name: 'Cached Course'),
  ]);
  // Seed a fresh completed grades pass so restore's unawaited
  // stale-while-revalidate load cannot race the test's temp-dir teardown.
  await sync.finishGradesRefresh(scope, succeededAll: true);
  SharedPreferences.setMockInitialValues({
    'session_json': 'saved-access|saved-refresh|1900000000000',
    classicLinkedPreferenceKey: true,
  });
  final client = MockClient((_) async => http.Response('Unavailable', 503));
  final state = AppState(
    client: client,
    classicSourceOverride: FakeClassicSource(),
    classicCredentials: _FixedCreds(
      const ClassicCredentials(username: 'alice', password: 'pw'),
    ),
    classicCache: cache,
    classicSync: sync,
  );
  addTearDown(state.dispose);
  await state.restore();
  return state;
}

void main() {
  testWidgets('renders the five icon-only navigation destinations', (
    tester,
  ) async {
    final state = AppState();
    await pumpLocalized(tester, HomeShell(state: state));

    final nav = find.byType(NavigationBar);
    expect(
      find.descendant(of: nav, matching: find.byType(NavigationDestination)),
      findsNWidgets(5),
    );
    for (final icon in [
      Icons.home,
      Icons.schedule_outlined,
      Icons.grading_outlined,
      Icons.fact_check_outlined,
      Icons.school_outlined,
    ]) {
      expect(
        find.descendant(of: nav, matching: find.byIcon(icon)),
        findsOneWidget,
      );
    }
    // Labels are hidden; destinations keep them only for accessibility.
    expect(
      tester.widget<NavigationBar>(nav).labelBehavior,
      NavigationDestinationLabelBehavior.alwaysHide,
    );
    // Enlarged icons for the compact, icon-only bar.
    expect(
      tester.getSize(find.descendant(of: nav, matching: find.byIcon(Icons.home))).width,
      28,
    );
    // No selected-pill highlight; active state is the filled icon only.
    expect(
      tester.widget<NavigationBar>(nav).indicatorColor,
      Colors.transparent,
    );
    // Taps must not paint a ripple/overlay either.
    expect(
      tester.widget<NavigationBar>(nav).overlayColor?.resolve({}),
      Colors.transparent,
    );
    expect(find.byType(WebViewWidget), findsNothing);
  });

  testWidgets('switching to Courses shows the link prompt', (tester) async {
    final state = AppState();
    await pumpLocalized(tester, HomeShell(state: state));

    await tester.tap(
      find.descendant(
        of: find.byType(NavigationBar),
        matching: find.byIcon(Icons.school_outlined),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Vincule o SIGAA para ver suas turmas.'), findsOneWidget);
  });

  testWidgets('an external schedule request selects the Schedule destination', (
    tester,
  ) async {
    final state = AppState();
    await pumpLocalized(tester, HomeShell(state: state));

    state.selectHomeTab(1);
    await tester.pump();

    expect(
      tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
      1,
    );
  });

  testWidgets('the Attendance destination opens its unlinked prompt', (
    tester,
  ) async {
    final state = AppState();
    await pumpLocalized(tester, HomeShell(state: state));

    await tester.tap(
      find.descendant(
        of: find.byType(NavigationBar),
        matching: find.byIcon(Icons.fact_check_outlined),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.text('Vincule o SIGAA para ver sua frequência.'),
      findsOneWidget,
    );
  });

  testWidgets(
    'selectHomeTab accepts Attendance and ignores out-of-range values',
    (tester) async {
      final state = AppState();
      await pumpLocalized(tester, HomeShell(state: state));

      state.selectHomeTab(HomeTabs.attendance);
      await tester.pump();
      expect(
        tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
        HomeTabs.attendance,
      );

      state.selectHomeTab(HomeTabs.count);
      await tester.pump();
      expect(
        tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
        HomeTabs.attendance,
      );
    },
  );

  testWidgets('the phone bar floats inset from the screen edges', (
    tester,
  ) async {
    final state = AppState();
    await pumpLocalized(tester, HomeShell(state: state));

    final nav = find.byType(NavigationBar);
    final rect = tester.getRect(nav);
    final screen = tester.view.physicalSize / tester.view.devicePixelRatio;

    // Inset on both sides and lifted off the bottom edge.
    expect(rect.left, greaterThan(0));
    expect(rect.right, lessThan(screen.width));
    expect(rect.bottom, lessThan(screen.height));
  });

  testWidgets('wide sidebar profile card lays out at the top of the rail', (
    tester,
  ) async {
    final state = AppState();
    await pumpLocalized(tester, HomeShell(state: state));

    tester.view.physicalSize = const Size(1440, 900);
    await tester.pumpAndSettle();

    expect(find.byType(NavigationRail), findsOneWidget);
    expect(find.byType(NavigationBar), findsNothing);
    expect(find.byType(UserAvatar), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('navigation chrome matches each width', (tester) async {
    final state = AppState();
    await pumpLocalized(tester, HomeShell(state: state));

    // Phone: floating bottom bar only.
    expect(find.byType(NavigationBar), findsOneWidget);
    expect(find.byType(NavigationRail), findsNothing);
    expect(find.byKey(const ValueKey('home-content')), findsOneWidget);
    expect(tester.takeException(), isNull);

    // Tablet/desktop: rail only, labels next to icons.
    tester.view.physicalSize = const Size(800, 900);
    await tester.pumpAndSettle();
    expect(find.byType(NavigationBar), findsNothing);
    expect(find.byType(NavigationRail), findsOneWidget);
    final rail800 = tester.widget<NavigationRail>(find.byType(NavigationRail));
    expect(rail800.extended, isFalse);
    expect(rail800.labelType, NavigationRailLabelType.all);
    expect(find.byKey(const ValueKey('home-content')), findsOneWidget);
    expect(tester.takeException(), isNull);

    // Large desktop: extended rail.
    tester.view.physicalSize = const Size(1440, 900);
    await tester.pumpAndSettle();
    expect(find.byType(NavigationBar), findsNothing);
    expect(find.byType(NavigationRail), findsOneWidget);
    final rail1440 = tester.widget<NavigationRail>(find.byType(NavigationRail));
    expect(rail1440.extended, isTrue);
    expect(find.byKey(const ValueKey('home-content')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('crossing the breakpoint keeps content and host state', (
    tester,
  ) async {
    final state = AppState();
    await pumpLocalized(tester, HomeShell(state: state));

    // Plain (unlinked) AppState: the hidden host still builds a State, but no
    // WebView/platform view is created.
    // Non-selected IndexedStack children are offstage, so the finders must
    // include offstage widgets to reach their State objects.
    final scheduleFinder = find.byType(ScheduleScreen, skipOffstage: false);
    final gradesFinder = find.byType(GradesScreen, skipOffstage: false);
    final hostFinder = find.byType(ClassicDataHost, skipOffstage: false);
    final indexedStackFinder = find.byType(IndexedStack, skipOffstage: false);

    final scheduleBefore = tester.state(scheduleFinder);
    final gradesBefore = tester.state(gradesFinder);
    final hostBefore = tester.state(hostFinder);
    final indexedStackBefore = tester.element(indexedStackFinder);

    // Phone → desktop: the rail is inserted around the same content element.
    tester.view.physicalSize = const Size(800, 900);
    await tester.pumpAndSettle();

    expect(tester.state(scheduleFinder), same(scheduleBefore));
    expect(tester.state(gradesFinder), same(gradesBefore));
    expect(tester.state(hostFinder), same(hostBefore));
    expect(tester.element(indexedStackFinder), same(indexedStackBefore));
    expect(tester.takeException(), isNull);

    // Desktop → phone: removing the rail must not recreate the subtree.
    tester.view.physicalSize = const Size(390, 844);
    await tester.pumpAndSettle();

    expect(tester.state(scheduleFinder), same(scheduleBefore));
    expect(tester.state(gradesFinder), same(gradesBefore));
    expect(tester.state(hostFinder), same(hostBefore));
    expect(tester.element(indexedStackFinder), same(indexedStackBefore));
    expect(tester.takeException(), isNull);
  });

  testWidgets('restore banner owns the top; phone content starts below it', (
    tester,
  ) async {
    // The offline-restore seeding does real file I/O, which must run in a
    // real async zone (FakeAsync would never complete it).
    final state = (await tester.runAsync(_restoreErrorState))!;
    await pumpLocalized(tester, HomeShell(state: state));

    expect(state.status, AppStatus.restoreError);
    final banner = find.byKey(const ValueKey('offline-cache-banner'));
    expect(banner, findsOneWidget);

    final bannerRect = tester.getRect(banner);
    // The banner owns the very top of the screen.
    expect(bannerRect.top, 0);
    // The shell content lays out BELOW the banner instead of being overlaid.
    final scaffoldRect = tester.getRect(
      find.byKey(const ValueKey('home-shell-scaffold')),
    );
    expect(scaffoldRect.top, bannerRect.bottom);
    // The Overview app bar (and its profile control) is not covered.
    final avatarRect = tester.getRect(find.byType(UserAvatar).first);
    expect(avatarRect.top, greaterThanOrEqualTo(bannerRect.bottom));
    expect(tester.takeException(), isNull);

    // On a narrow phone the banner actions wrap instead of overflowing.
    tester.view.physicalSize = const Size(320, 640);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    final narrowBannerRect = tester.getRect(banner);
    final narrowScaffoldRect = tester.getRect(
      find.byKey(const ValueKey('home-shell-scaffold')),
    );
    expect(narrowScaffoldRect.top, narrowBannerRect.bottom);
  });

  testWidgets('restore banner keeps the desktop rail and profile clear', (
    tester,
  ) async {
    final state = (await tester.runAsync(_restoreErrorState))!;
    await pumpLocalized(tester, HomeShell(state: state));
    tester.view.physicalSize = const Size(1440, 900);
    await tester.pumpAndSettle();

    expect(find.byType(NavigationRail), findsOneWidget);
    final bannerRect = tester.getRect(
      find.byKey(const ValueKey('offline-cache-banner')),
    );
    expect(bannerRect.top, 0);
    final scaffoldRect = tester.getRect(
      find.byKey(const ValueKey('home-shell-scaffold')),
    );
    expect(scaffoldRect.top, bannerRect.bottom);
    // The rail's profile card stays below the banner.
    final avatarRect = tester.getRect(find.byType(UserAvatar).first);
    expect(avatarRect.top, greaterThanOrEqualTo(bannerRect.bottom));
    expect(tester.takeException(), isNull);
  });
}

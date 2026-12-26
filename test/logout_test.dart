import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:spigaa/app/l10n.dart';
import 'package:spigaa/data/session_record_store.dart';
import 'package:spigaa/features/login/login_screen.dart';
import 'package:spigaa/features/profile/logout_button.dart';
import 'package:spigaa/features/profile/profile_screen.dart';
import 'package:spigaa/integration/classic/classic_data_controller.dart';
import 'package:spigaa/state/app_state.dart';
import 'package:spigaa/state/classic_credentials.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() {
    SessionRecordStore.fileLockEnabled = false;
  });

  test('logout preserves link ownership until browser cleanup succeeds', () async {
    SharedPreferences.setMockInitialValues({
      classicLinkedPreferenceKey: true,
      classicLinkOwnerPreferenceKey: 'student',
    });
    final prefs = await SharedPreferences.getInstance();
    final classicData = _NoopClassicDataController(
      onClear: () async {
        expect(prefs.getBool(classicLinkedPreferenceKey), isTrue);
        expect(classicLinkOwnerFor(prefs), 'student');
      },
    )..failClear = true;
    final state = AppState(
      classicCredentials: _NoopClassicCredentialsStore(),
      classicDataOverride: classicData,
    )..status = AppStatus.ready;
    addTearDown(state.dispose);

    await state.logout();
    expect(state.credentialCleanupStatus, CredentialCleanupStatus.failed);
    expect(state.status, AppStatus.logoutCleanupFailed);
    expect(classicLinkOwnerFor(prefs), 'student');
    expect(prefs.getBool(classicLinkedPreferenceKey), isTrue);

    classicData.failClear = false;
    await state.retryCredentialCleanup();
    expect(state.credentialCleanupStatus, CredentialCleanupStatus.idle);
    expect(state.status, AppStatus.loggedOut);
    expect(classicLinkOwnerFor(prefs), isNull);
    expect(prefs.containsKey(classicLinkedPreferenceKey), isFalse);
  });

  testWidgets('logging out from profile returns to the login screen', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({'session_json': 'saved-session'});
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    var failTodaySave = true;
    const homeWidgetChannel = MethodChannel('home_widget');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      homeWidgetChannel,
      (call) async {
        if (failTodaySave &&
            call.method == 'saveWidgetData' &&
            (call.arguments as Map)['id'] == 'today_widget_json') {
          throw PlatformException(code: 'save_failed');
        }
        return true;
      },
    );
    addTearDown(() {
      debugDefaultTargetPlatformOverride = null;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        homeWidgetChannel,
        null,
      );
    });
    final credentials = _NoopClassicCredentialsStore();
    final classicData = _NoopClassicDataController();
    final state = AppState(
      classicCredentials: credentials,
      classicDataOverride: classicData,
    )..status = AppStatus.ready;
    addTearDown(state.dispose);
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('pt'),
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: _LogoutTestRoot(state: state),
      ),
    );

    await tester.tap(find.text('Open profile'));
    await tester.pumpAndSettle();
    expect(find.byType(ProfileScreen), findsOneWidget);

    await tester.scrollUntilVisible(
      find.byType(LogoutButton),
      500,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.runAsync(() async {
      await tester.tap(find.byType(LogoutButton));
    });
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    final logoutLabel = AppLocalizations.of(
      tester.element(find.byType(AlertDialog)),
    ).logoutButton;
    await tester.tap(find.widgetWithText(FilledButton, logoutLabel));
    await state.logout();
    Navigator.of(tester.element(find.byType(ProfileScreen))).popUntil((route) => route.isFirst);
    await tester.pumpAndSettle();

    expect(state.status, AppStatus.loggedOut);
    expect(find.byType(LoginScreen), findsOneWidget);
    expect(find.byType(ProfileScreen), findsNothing);
    expect(
      (await SharedPreferences.getInstance()).getString('session_json'),
      isNull,
    );
    expect(state.widgetCleanupStatus, WidgetCleanupStatus.failed);

    failTodaySave = false;
    final retryLabel = AppLocalizations.of(
      tester.element(find.byType(LoginScreen)),
    ).retryButton;
    await tester.tap(find.widgetWithText(TextButton, retryLabel));
    for (
      var attempt = 0;
      attempt < 500 && state.widgetCleanupStatus != WidgetCleanupStatus.idle;
      attempt++
    ) {
      await tester.pump(const Duration(milliseconds: 10));
    }
    expect(state.widgetCleanupStatus, WidgetCleanupStatus.idle);
    expect(
      (await SharedPreferences.getInstance()).getString('session_json'),
      isNull,
    );
  });

  testWidgets(
    'credential cleanup failure is visible, retryable, and not cleared by '
    'widget retry',
    (tester) async {
      SharedPreferences.setMockInitialValues({
        'session_json': 'saved-session',
        'classic_linked': true,
        'classic_photo': 'https://example.invalid/photo',
      });
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      var failTodaySave = true;
      const homeWidgetChannel = MethodChannel('home_widget');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        homeWidgetChannel,
        (call) async {
          if (failTodaySave &&
              call.method == 'saveWidgetData' &&
              (call.arguments as Map)['id'] == 'today_widget_json') {
            throw PlatformException(code: 'save_failed');
          }
          return true;
        },
      );
      addTearDown(() {
        debugDefaultTargetPlatformOverride = null;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
          homeWidgetChannel,
          null,
        );
      });
      final credentials = _FailingClassicCredentialsStore();
      final classicData = _NoopClassicDataController();
      final state = AppState(
        classicCredentials: credentials,
        classicDataOverride: classicData,
      )..status = AppStatus.ready;
      addTearDown(state.dispose);
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('pt'),
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: _LogoutTestRoot(state: state),
        ),
      );

      await state.logout();
      await tester.pumpAndSettle();

      expect(state.status, AppStatus.logoutCleanupFailed);
      expect(state.widgetCleanupStatus, WidgetCleanupStatus.failed);
      expect(
        state.credentialCleanupStatus,
        CredentialCleanupStatus.failed,
      );
      expect(find.byType(LoginScreen), findsOneWidget);
      final l10n = AppLocalizations.of(
        tester.element(find.byType(LoginScreen)),
      );
      expect(find.text(l10n.credentialCleanupFailedTitle), findsOneWidget);
      expect(find.text(l10n.widgetCleanupFailedTitle), findsOneWidget);
      expect(
        (await SharedPreferences.getInstance()).getString('session_json'),
        isNull,
      );
      expect(
        (await SharedPreferences.getInstance()).getBool('classic_linked'),
        isNull,
      );
      expect(
        (await SharedPreferences.getInstance()).getString('classic_photo'),
        isNull,
      );

      failTodaySave = false;
      final retryWidget = find.byKey(const Key('retryWidgetCleanup'));
      await tester.ensureVisible(retryWidget);
      await tester.pumpAndSettle();
      await tester.tap(retryWidget);
      for (
        var attempt = 0;
        attempt < 500 && state.widgetCleanupStatus != WidgetCleanupStatus.idle;
        attempt++
      ) {
        await tester.pump(const Duration(milliseconds: 10));
      }
      expect(state.widgetCleanupStatus, WidgetCleanupStatus.idle);
      expect(state.status, AppStatus.logoutCleanupFailed);
      expect(
        state.credentialCleanupStatus,
        CredentialCleanupStatus.failed,
      );

      credentials.failClear = false;
      final retryCredentials = find.byKey(const Key('retryCredentialCleanup'));
      await tester.ensureVisible(retryCredentials);
      await tester.pumpAndSettle();
      await tester.tap(retryCredentials);
      for (var attempt = 0; attempt < 500 && state.status != AppStatus.loggedOut; attempt++) {
        await tester.pump(const Duration(milliseconds: 10));
      }
      expect(state.status, AppStatus.loggedOut);
      expect(state.credentialCleanupStatus, CredentialCleanupStatus.idle);
      await tester.pumpAndSettle();
      expect(find.text(l10n.credentialCleanupFailedTitle), findsNothing);
    },
  );
}

class _NoopClassicCredentialsStore extends ClassicCredentialsStore {
  @override
  Future<ClassicCredentials?> read() async => null;

  @override
  Future<void> clear() async {}
}

class _FailingClassicCredentialsStore extends ClassicCredentialsStore {
  bool failClear = true;

  @override
  Future<ClassicCredentials?> read() async => null;

  @override
  Future<void> clear() async {
    if (failClear) throw StateError('secure storage unavailable');
  }
}

class _NoopClassicDataController extends ClassicDataController {
  _NoopClassicDataController({this.onClear});

  final Future<void> Function()? onClear;
  bool failClear = false;

  @override
  Future<void> clearSession() async {
    await onClear?.call();
    if (failClear) throw StateError('cookie store unavailable');
  }
}

class _LogoutTestRoot extends StatelessWidget {
  const _LogoutTestRoot({required this.state});

  final AppState state;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: state,
    builder: (context, _) =>
        state.status == AppStatus.loggedOut || state.status == AppStatus.logoutCleanupFailed
        ? LoginScreen(state: state)
        : Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () => Navigator.push(
                  context,
                  MaterialPageRoute<void>(
                    builder: (_) => ProfileScreen(state: state),
                  ),
                ),
                child: const Text('Open profile'),
              ),
            ),
          ),
  );
}

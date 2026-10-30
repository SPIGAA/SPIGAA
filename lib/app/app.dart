import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../features/home/home_shell.dart';
import '../features/login/login_screen.dart';
import '../features/login/session_restore_screen.dart';
import '../state/app_state.dart';
import 'l10n.dart';
import 'theme.dart';

/// Root widget: wires theme + localization + the session-driven root screen.
class StudentPortalApp extends StatefulWidget {
  const StudentPortalApp({super.key, this.locale, this.state});

  /// Overrides the device locale (used by tests to pin a language).
  final Locale? locale;

  /// Optional state injection for startup-flow tests.
  final AppState? state;

  @override
  State<StudentPortalApp> createState() => _StudentPortalAppState();
}

class _StudentPortalAppState extends State<StudentPortalApp> {
  static const _widgetNavigationChannel = MethodChannel(
    'student_portal/widget_navigation',
  );

  late final AppState _state;

  @override
  void initState() {
    super.initState();
    _state = widget.state ?? AppState();
    _state.restore();
    _state.loadThemeMode();
    _state.loadThemeColor();
    _state.loadLocalePreference();
    _state.loadClassicStatus();
    if (defaultTargetPlatform == TargetPlatform.android) {
      _widgetNavigationChannel.setMethodCallHandler(_onWidgetNavigationCall);
      unawaited(_consumeInitialWidgetNavigation());
    }
  }

  Future<Object?> _onWidgetNavigationCall(MethodCall call) async {
    if (call.method == 'openSchedule') _state.selectHomeTab(1);
    return null;
  }

  Future<void> _consumeInitialWidgetNavigation() async {
    try {
      final openSchedule = await _widgetNavigationChannel.invokeMethod<bool>(
        'consumeScheduleRequest',
      );
      if (openSchedule == true && mounted) _state.selectHomeTab(1);
    } on MissingPluginException {
      // Test hosts and non-Android embeddings do not install the bridge.
    } on PlatformException {
      // The app should still start normally if widget navigation is unavailable.
    }
  }

  @override
  void dispose() {
    if (defaultTargetPlatform == TargetPlatform.android) {
      _widgetNavigationChannel.setMethodCallHandler(null);
    }
    _state.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // ListenableBuilder wraps MaterialApp (not just `home`) so appearance
    // changes rebuild the whole app, not only the routed screen.
    return ListenableBuilder(
      listenable: _state,
      builder: (context, _) => MaterialApp(
        onGenerateTitle: (context) => context.l10n.appTitle,
        debugShowCheckedModeBanner: false,
        locale: widget.locale ?? _state.localePreference,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: AppTheme.lightFor(_state.themeColor),
        darkTheme: AppTheme.darkFor(_state.themeColor),
        themeMode: _state.themeMode,
        home: _root(_state.status),
      ),
    );
  }

  /// The login screen stays mounted for every non-[AppStatus.ready] status so
  /// the failure reason is visible where the user is looking.
  /// Routing `error` to HomeShell — as this used to do — swallowed every
  /// error and showed an empty shell instead.
  Widget _root(AppStatus status) => switch (status) {
    AppStatus.restoring ||
    AppStatus.restoreError => SessionRestoreScreen(state: _state),
    AppStatus.ready || AppStatus.refreshing => HomeShell(state: _state),
    AppStatus.error when _state.hasSession => SessionRestoreScreen(
      state: _state,
    ),
    _ => LoginScreen(state: _state),
  };
}

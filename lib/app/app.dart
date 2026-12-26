import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:spigaa/app/l10n.dart';
import 'package:spigaa/app/theme.dart';
import 'package:spigaa/data/logging.dart';
import 'package:spigaa/features/home/home_shell.dart';
import 'package:spigaa/features/login/login_screen.dart';
import 'package:spigaa/features/login/session_restore_screen.dart';
import 'package:spigaa/features/profile/update_dialog.dart';
import 'package:spigaa/state/app_state.dart';
import 'package:spigaa/state/update_controller.dart';

/// Root widget: wires theme + localization + the session-driven root screen.
class SPIGAAApp extends StatefulWidget {
  const SPIGAAApp({super.key, this.locale, this.state});

  /// Overrides the device locale (used by tests to pin a language).
  final Locale? locale;

  /// Optional state injection for startup-flow tests.
  final AppState? state;

  @override
  State<SPIGAAApp> createState() => _SPIGAAAppState();
}

class _SPIGAAAppState extends State<SPIGAAApp> with WidgetsBindingObserver {
  static const _widgetNavigationChannel = MethodChannel(
    'spigaa/widget_navigation',
  );

  late final AppState _state;
  final navigatorKey = GlobalKey<NavigatorState>();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _state = widget.state ?? AppState();
    unawaited(_state.restore());
    unawaited(_state.loadThemeMode());
    unawaited(_state.loadThemeColor());
    unawaited(_state.loadLocalePreference());
    unawaited(_state.loadClassicStatus());
    if (_state.updateController.supported) {
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        if (!mounted) return;
        await _state.updateController.loadInstalledInfo();
        await _state.updateController.cleanupOldApks();
        unawaited(_state.updateController.check(force: true));
      });
    }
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
    WidgetsBinding.instance.removeObserver(this);
    if (defaultTargetPlatform == TargetPlatform.android) {
      _widgetNavigationChannel.setMethodCallHandler(null);
    }
    _state.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      // Returning from the Android "install unknown apps" settings page.
      unawaited(_state.updateController.handleAppResumed());
    }
  }

  @override
  Widget build(BuildContext context) {
    // ListenableBuilder wraps MaterialApp (not just `home`) so appearance
    // changes rebuild the whole app, not only the routed screen.
    return ListenableBuilder(
      listenable: _state,
      builder: (context, _) => MaterialApp(
        navigatorKey: navigatorKey,
        onGenerateTitle: (context) => context.l10n.appTitle,
        debugShowCheckedModeBanner: false,
        locale: widget.locale ?? _state.localePreference,
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: AppTheme.lightFor(_state.themeColor),
        darkTheme: AppTheme.darkFor(_state.themeColor),
        themeMode: _state.themeMode,
        builder: (context, child) => _UpdateDialogListener(
          state: _state,
          navigatorKey: navigatorKey,
          child: child!,
        ),
        home: _root(_state.status),
      ),
    );
  }

  /// The login screen stays mounted for every non-[AppStatus.ready] status so
  /// the failure reason is visible where the user is looking.
  /// Routing `error` to HomeShell — as this used to do — swallowed every
  /// error and showed an empty shell instead.
  ///
  /// A transient restore failure keeps the saved session and its cached data,
  /// so returning users land on the home shell with the offline banner
  /// instead of a full-screen retry prompt.
  Widget _root(AppStatus status) {
    if (_state.viewingCachedData) return HomeShell(state: _state);
    return switch (status) {
      AppStatus.restoring => SessionRestoreScreen(state: _state),
      AppStatus.restoreError when _state.hasSession => HomeShell(state: _state),
      AppStatus.restoreError => SessionRestoreScreen(state: _state),
      AppStatus.ready || AppStatus.refreshing => HomeShell(state: _state),
      AppStatus.error when _state.hasSession => SessionRestoreScreen(
        state: _state,
      ),
      _ => LoginScreen(state: _state),
    };
  }
}

class _UpdateDialogListener extends StatefulWidget {
  const _UpdateDialogListener({
    required this.state,
    required this.navigatorKey,
    required this.child,
  });

  final AppState state;
  final GlobalKey<NavigatorState> navigatorKey;
  final Widget child;

  @override
  State<_UpdateDialogListener> createState() => _UpdateDialogListenerState();
}

class _UpdateDialogListenerState extends State<_UpdateDialogListener> {
  UpdateStatus? _lastStatus;
  bool _dialogVisible = false;

  @override
  void initState() {
    super.initState();
    _lastStatus = widget.state.updateController.status;
    widget.state.updateController.addListener(_onUpdateStatusChanged);
  }

  @override
  void dispose() {
    widget.state.updateController.removeListener(_onUpdateStatusChanged);
    super.dispose();
  }

  void _onUpdateStatusChanged() {
    final update = widget.state.updateController;
    final issue = update.permissionIssue;
    if (issue != null) {
      // Consume the one-shot issue so later notifications do not repeat it.
      update.clearPermissionIssue();
      _showPermissionIssue(issue);
    }
    if (update.status == UpdateStatus.downloading || update.status == UpdateStatus.installing) {
      // The user granted access and the flow resumed; drop any stale
      // permission-denied snackbar so it does not sit over the progress UI.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final context = widget.navigatorKey.currentContext;
        if (context != null) {
          ScaffoldMessenger.maybeOf(context)?.hideCurrentSnackBar();
        }
      });
    }
    if (_lastStatus != UpdateStatus.available &&
        update.status == UpdateStatus.available &&
        update.manifest != null &&
        !_dialogVisible) {
      // Show dialog after a short delay to ensure context is ready
      Future.delayed(const Duration(milliseconds: 100), () async {
        if (!mounted || _dialogVisible) return;
        final navigatorState = widget.navigatorKey.currentState;
        if (navigatorState != null) {
          _dialogVisible = true;
          try {
            await showUpdateDialog(
              navigatorState.context,
              widget.state,
            );
          } finally {
            _dialogVisible = false;
          }
        } else {
          appLog('_UpdateDialogListener: navigator not ready');
        }
      });
    }
    _lastStatus = update.status;
  }

  void _showPermissionIssue(InstallPermissionIssue issue) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final context = widget.navigatorKey.currentContext;
      if (context == null) return;
      final messenger = ScaffoldMessenger.maybeOf(context);
      if (messenger == null) return;
      final l10n = context.l10n;
      final message = switch (issue) {
        InstallPermissionIssue.denied => l10n.updatePermissionDenied,
        InstallPermissionIssue.settingsUnavailable => l10n.updatePermissionSettingsFailed,
      };
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(message),
            action: SnackBarAction(
              label: l10n.updateOpenSettings,
              onPressed: () => unawaited(widget.state.updateController.requestInstall()),
            ),
          ),
        );
    });
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

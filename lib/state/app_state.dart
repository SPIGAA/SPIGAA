import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/scheduler.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../app/theme.dart';
import '../models.dart';
import '../data/classic/classic.dart';
import '../data/services.dart';
import '../features/classic/classic_data_controller.dart';
import '../features/launcher/today_widget.dart';
import '../features/launcher/today_widget_background.dart';
import 'classic_credentials.dart';

enum AppStatus {
  restoring,
  restoreError,
  loggedOut,
  loading,
  refreshing,
  ready,
  error,
}

/// Single source of truth for the session and data loaded from both backends.
class AppState extends ChangeNotifier {
  AppState({
    AuthService? auth,
    http.Client? client,
    ClassicCredentialsStore? classicCredentials,
    ClassicHtmlSource? classicSourceOverride,
  }) : _client = client ?? http.Client(),
       _classicCredentials = classicCredentials ?? ClassicCredentialsStore(),
       classicSourceOverride = classicSourceOverride {
    if (classicSourceOverride != null &&
        classicSourceOverride is! ClassicSessionHost) {
      throw ArgumentError(
        'a classic source override must own its session coordinator',
      );
    }
    _auth = auth ?? AuthService(client: _client);
    classicData.addListener(classicDataStateChanged);
  }

  bool _notificationPending = false;
  bool _isDisposed = false;

  /// Native/WebView callbacks can arrive while Flutter is laying out a frame
  /// (notably during desktop window resizing). Defer those notifications so
  /// listeners such as the root ListenableBuilder aren't rebuilt while the
  /// widget tree is locked.
  @override
  void notifyListeners() {
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      if (_notificationPending || _isDisposed) return;
      _notificationPending = true;
      SchedulerBinding.instance.addPostFrameCallback((_) {
        _notificationPending = false;
        if (!_isDisposed) super.notifyListeners();
      });
      return;
    }
    if (!_isDisposed) super.notifyListeners();
  }

  final http.Client _client;
  late final AuthService _auth;
  final ClassicCredentialsStore _classicCredentials;

  /// Hidden classic-session WebView: the production transport for classic
  /// pages (attached by `ClassicDataHost` while the site is linked).
  final ClassicDataController classicData = ClassicDataController();

  /// Tests inject fixture-backed sources here instead of the WebView.
  final ClassicHtmlSource? classicSourceOverride;

  /// Where classic pages are fetched from: the live WebView, or the
  /// override supplied at construction (tests). Both must be session hosts so
  /// every `ClassicApi` in this app shares one queue for this session.
  ClassicHtmlSource get classicSource => classicSourceOverride ?? classicData;

  /// Forwards WebView state changes (warming → ready → needsRelink) to the
  /// widget tree, so screens can retry or offer a re-link.
  void classicDataStateChanged() {
    notifyListeners();
    if (classicLinked && classicData.ready) unawaited(refreshGrades());
  }

  AppStatus status = AppStatus.loggedOut;

  /// Home destination selected by the app and Android widget launch intents.
  int homeTabIndex = 0;

  void selectHomeTab(int index) {
    if (index < 0 || index > 3 || homeTabIndex == index) return;
    homeTabIndex = index;
    notifyListeners();
  }

  /// Structured failure reason, so the UI can localize the message.
  ///
  /// Always non-null when [status] is [AppStatus.error]. The user-facing
  /// wording is rendered in the widget layer (see `lib/app/l10n.dart`), not
  /// stored here, so it follows the active locale.
  AuthFailure? failure;

  /// Sanitized diagnostic detail for the expandable error disclosure.
  String detail = '';

  /// Whether the last failure was a bad-credentials rejection.
  bool get credentialsRejected => failure == AuthFailure.badCredentials;

  Session? _session;
  ApiClient? _api;
  bool get hasSession => _session != null;

  UserProfile? userProfile;
  List<Enrollment> enrollments = const [];
  List<ScheduleDay> schedule = const [];
  List<GradeComponent> grades = const [];
  bool gradesLoading = false;

  /// Per-subject progress while [gradesLoading] is true.
  GradesLoadProgress? gradesProgress;

  Object? gradesError;
  int _gradesRequest = 0;

  Enrollment? get enrollment => enrollments.isEmpty ? null : enrollments.first;
  int? get studentId => enrollment?.studentId;

  static const _kToken = 'session_json';
  static const _kThemeMode = 'theme_mode';
  static const _kThemeColor = 'theme_color';
  static const _kLocale = 'locale';
  static const _kClassicLinked = 'classic_linked';
  static const _kClassicPhoto = 'classic_photo';

  /// Whether the classic SIGAA website is linked, and the photo URL
  /// (verFoto id+key) found on its portal, if any.
  bool classicLinked = false;
  String? classicPhotoUrl;

  /// Light/dark preference; [ThemeMode.system] (the default) follows the OS.
  ThemeMode themeMode = ThemeMode.system;

  /// Accent color preference; green is the default.
  AppThemeColor themeColor = AppThemeColor.green;

  /// Explicit language choice; null follows the device's preferred locale.
  Locale? localePreference;

  /// Reads the persisted appearance preference (safe to call at startup).
  Future<void> loadThemeMode() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      themeMode = ThemeMode.values.firstWhere(
        (m) => m.name == prefs.getString(_kThemeMode),
        orElse: () => ThemeMode.system,
      );
      notifyListeners();
    } catch (e) {
      appLog('loadThemeMode: could not read preference (${e.runtimeType})');
    }
  }

  /// Switches between system/light/dark and persists the choice.
  Future<void> setThemeMode(ThemeMode mode) async {
    themeMode = mode;
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_kThemeMode, mode.name);
    } catch (e) {
      appLog('setThemeMode: could not save preference (${e.runtimeType})');
    }
  }

  /// Reads the persisted accent color preference (safe to call at startup).
  Future<void> loadThemeColor() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      themeColor = AppThemeColor.values.firstWhere(
        (color) => color.name == prefs.getString(_kThemeColor),
        orElse: () => AppThemeColor.green,
      );
      notifyListeners();
    } catch (e) {
      appLog('loadThemeColor: could not read preference (${e.runtimeType})');
    }
  }

  /// Selects and persists the accent color.
  Future<void> setThemeColor(AppThemeColor color) async {
    themeColor = color;
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_kThemeColor, color.name);
    } catch (e) {
      appLog('setThemeColor: could not save preference (${e.runtimeType})');
    }
  }

  /// Reads the persisted language preference. Missing/unknown values keep the
  /// app on system locale selection.
  Future<void> loadLocalePreference() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final languageCode = prefs.getString(_kLocale);
      localePreference = switch (languageCode) {
        'pt' => const Locale('pt'),
        'en' => const Locale('en'),
        _ => null,
      };
      notifyListeners();
    } catch (e) {
      appLog(
        'loadLocalePreference: could not read preference (${e.runtimeType})',
      );
    }
  }

  /// Selects Portuguese, English, or null to follow the device locale.
  Future<void> setLocalePreference(Locale? locale) async {
    final supported = switch (locale?.languageCode) {
      'pt' => const Locale('pt'),
      'en' => const Locale('en'),
      _ => null,
    };
    localePreference = supported;
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_kLocale, supported?.languageCode ?? 'system');
    } catch (e) {
      appLog(
        'setLocalePreference: could not save preference (${e.runtimeType})',
      );
    }
  }

  /// Reads the persisted classic-link status (safe to call at startup).
  Future<void> loadClassicStatus() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      classicLinked = prefs.getBool(_kClassicLinked) ?? false;
      final photo = prefs.getString(_kClassicPhoto) ?? '';
      classicPhotoUrl = photo.isEmpty ? null : photo;
      notifyListeners();
    } catch (e) {
      appLog(
        'loadClassicStatus: could not read link status (${e.runtimeType})',
      );
    }
  }

  /// Stored credentials for the classic website login, or null when absent.
  Future<ClassicCredentials?> classicCredentials() async {
    try {
      return await _classicCredentials.read();
    } catch (e) {
      appLog(
        'classicCredentials: could not read credentials (${e.runtimeType})',
      );
      return null;
    }
  }

  /// Remembers the credentials the user just typed, so the classic login
  /// can reuse them later. Never throws: a storage failure only means the
  /// classic link stays unavailable.
  Future<void> _saveClassicCredentials(String username, String password) async {
    try {
      await _classicCredentials.save(username, password);
    } catch (e) {
      appLog(
        '_saveClassicCredentials: could not save credentials '
        '(${e.runtimeType})',
      );
    }
  }

  /// Called by the classic link screen once the portal was reached.
  Future<void> markClassicLinked({String? photoUrl, bool rewarm = true}) async {
    classicLinked = true;
    classicPhotoUrl = photoUrl;
    // Clears any stale cache and re-warms an already-attached WebView (a
    // no-op before the first attach, which warms by itself).
    if (rewarm) classicData.rewarm();
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_kClassicLinked, true);
      await prefs.setString(_kClassicPhoto, photoUrl ?? '');
    } catch (e) {
      appLog(
        'markClassicLinked: could not save link status (${e.runtimeType})',
      );
    }
  }

  /// Restore a previously persisted session, if any.
  Future<void> restore() async {
    status = AppStatus.restoring;
    failure = null;
    detail = '';
    notifyListeners();

    late final SharedPreferences prefs;
    try {
      prefs = await SharedPreferences.getInstance();
    } catch (e) {
      _restoreFailed(e);
      return;
    }
    final raw = prefs.getString(_kToken);
    if (raw == null) {
      appLog('restore: no saved session; showing sign-in');
      _session = null;
      _api = null;
      status = AppStatus.loggedOut;
      notifyListeners();
      unawaited(clearTodayWidget());
      return;
    }
    appLog('restore: saved session found; validating');
    try {
      final parts = raw.split('|');
      if (parts.length != 3) {
        throw const FormatException('Invalid session record');
      }
      _session = Session(
        accessToken: parts[0],
        refreshToken: parts[1],
        expiresAt: DateTime.fromMillisecondsSinceEpoch(int.parse(parts[2])),
      );
      _api = ApiClient(auth: _auth, session: _session!, client: _client);
    } catch (e) {
      appLog(
        'restore: malformed saved session; requesting sign-in '
        '(${e.runtimeType})',
      );
      try {
        await prefs.remove(_kToken);
      } catch (storageError) {
        appLog(
          'restore: could not remove malformed session '
          '(${storageError.runtimeType})',
        );
      }
      _session = null;
      _api = null;
      status = AppStatus.loggedOut;
      notifyListeners();
      unawaited(clearTodayWidget());
      return;
    }

    try {
      await _loadAll();
      appLog('restore: session revalidated');
    } on AuthException catch (e) {
      if (e.kind == AuthFailure.sessionExpired) {
        appLog('restore: saved session expired; requesting sign-in');
        try {
          await logout();
        } catch (storageError) {
          _restoreFailed(storageError);
        }
      } else {
        // Preserve a valid token when the API is temporarily unavailable.
        unawaited(markNextClassWidgetOffline());
        _restoreFailed(e);
      }
    } catch (e) {
      // Keep the token and offer retry instead of sending a returning user to
      // the sign-in form for transient API or storage failures.
      unawaited(markNextClassWidgetOffline());
      _restoreFailed(e);
    }
  }

  void _restoreFailed(Object error) {
    status = AppStatus.restoreError;
    if (error is AuthException) {
      failure = error.kind;
      detail = error.message;
    } else {
      failure = AuthFailure.unknown;
      detail = error.runtimeType.toString();
    }
    notifyListeners();
  }

  /// Clears a session that could not be restored and returns to sign-in.
  Future<void> signInInstead() async {
    try {
      await logout();
    } catch (error) {
      appLog(
        'signInInstead: could not clear the saved session '
        '(${error.runtimeType})',
      );
      _session = null;
      _api = null;
      status = AppStatus.loggedOut;
      failure = null;
      detail = '';
      notifyListeners();
    }
  }

  Future<void> login(String username, String password) async {
    status = AppStatus.loading;
    detail = '';
    failure = null;
    notifyListeners();
    try {
      _session = await _auth.login(username, password);
      await _persist();
      await _saveClassicCredentials(username, password);
      _api = ApiClient(auth: _auth, session: _session!, client: _client);
      await _loadAll();
      appLog('LOGIN OK — profile/enrollment/schedule data loaded');
    } on AuthException catch (e) {
      appLog('LOGIN FAILED [${e.kind.name}]');
      _fail(e.kind, e.message);
    } catch (e) {
      appLog('LOGIN FAILED [unexpected] ${e.runtimeType}');
      _fail(AuthFailure.unknown, e.runtimeType.toString());
    }
  }

  Future<void> refresh() async {
    if (_api == null) return;
    status = AppStatus.refreshing;
    notifyListeners();
    try {
      await _loadAll();
      await refreshGrades();
      appLog('refresh: data updated');
    } on AuthException catch (e) {
      appLog('refresh FAILED [${e.kind.name}]');
      unawaited(markNextClassWidgetOffline());
      _fail(e.kind, e.message);
    } catch (e) {
      appLog('refresh FAILED [unexpected] ${e.runtimeType}');
      unawaited(markNextClassWidgetOffline());
      _fail(AuthFailure.unknown, e.runtimeType.toString());
    }
  }

  Future<void> _loadAll() async {
    final api = _api!;
    userProfile = await api.getUserProfile();
    enrollments = await api.getEnrollments();
    final id = studentId;
    if (id != null) {
      // Same sequence the traced app used.
      schedule = await api.getSchedule(id);
      _session = api.session; // token may have been refreshed
      await _persist();
    }
    status = AppStatus.ready;
    notifyListeners();
    // Keep the launcher widget in sync; never blocks the UI.
    unawaited(
      pushTodayWidget(
        schedule: schedule,
        todayWeekday: DateTime.now().weekday % 7 + 1,
        userName: userProfile?.fullName ?? '',
      ),
    );
    unawaited(synchronizeTodayWidgetBackgroundRefresh());
  }

  /// Refreshes grades from the linked classic SIGAA WebView. Meu IFSC's
  /// `/v1/notas` endpoint is deliberately not used because it omits some grades.
  /// Grade errors stay local to the grades screen and do not fail sign-in or
  /// the other Meu IFSC datasets.
  Future<void> refreshGrades() async {
    if (_api == null || !classicLinked) return;
    if (classicSourceOverride == null && !classicData.ready) return;

    // A new automatic refresh supersedes any not-yet-started grade job. The
    // generation check below discards stale results; this avoids also sending
    // their requests later. Screens with active interactions can still defer
    // this refresh through the shared coordinator.
    final source = classicSource;
    if (source is ClassicSessionHost) {
      (source as ClassicSessionHost).sessionCoordinator.cancelPendingBackground();
    }

    final request = ++_gradesRequest;
    gradesLoading = true;
    gradesProgress = null;
    gradesError = null;
    appLog('refreshGrades: started');
    notifyListeners();
    final loaded = <GradeComponent>[];
    try {
      final result = await ClassicApi(classicSource).gradeComponents(
        onProgress: (progress) {
          if (request != _gradesRequest || _isDisposed) return;
          gradesProgress = progress;
          notifyListeners();
        },
        onGradeLoaded: (grade) {
          if (request != _gradesRequest || _isDisposed) return;
          loaded.add(grade);
          grades = List<GradeComponent>.unmodifiable(loaded);
          notifyListeners();
        },
      );
      if (request != _gradesRequest || _isDisposed) return;
      grades = result;
      appLog('refreshGrades: loaded ${result.length} class reports');
    } on ClassicNeedsRelinkException catch (error) {
      if (request != _gradesRequest || _isDisposed) return;
      gradesError = error;
      appLog('refreshGrades: classic session expired');
    } catch (error) {
      if (request != _gradesRequest || _isDisposed) return;
      gradesError = error;
      appLog('refreshGrades: failed (${error.runtimeType})');
    } finally {
      if (request == _gradesRequest && !_isDisposed) {
        gradesLoading = false;
        gradesProgress = null;
        notifyListeners();
      }
    }
  }

  Future<void> _persist() async {
    final s = _session;
    if (s == null) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _kToken,
      '${s.accessToken}|${s.refreshToken}|${s.expiresAt.millisecondsSinceEpoch}',
    );
  }

  void _fail(AuthFailure kind, String technicalDetail) {
    status = AppStatus.error;
    failure = kind;
    detail = technicalDetail;
    notifyListeners();
  }

  Future<void> logout() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_kToken);
    await prefs.remove(_kClassicLinked);
    await prefs.remove(_kClassicPhoto);
    try {
      await _classicCredentials.clear();
    } catch (e) {
      appLog('logout: could not clear portal credentials (${e.runtimeType})');
    }
    appLog('logout: session ended');
    _session = null;
    _api = null;
    userProfile = null;
    enrollments = const [];
    schedule = const [];
    grades = const [];
    _gradesRequest++;
    gradesLoading = false;
    gradesProgress = null;
    gradesError = null;
    classicLinked = false;
    classicPhotoUrl = null;
    await classicData.clearSession();
    homeTabIndex = 0;
    status = AppStatus.loggedOut;
    detail = '';
    failure = null;
    notifyListeners();
    unawaited(clearTodayWidget());
    unawaited(synchronizeTodayWidgetBackgroundRefresh());
  }

  @override
  void dispose() {
    _isDisposed = true;
    classicData.removeListener(classicDataStateChanged);
    classicData.dispose();
    super.dispose();
  }
}

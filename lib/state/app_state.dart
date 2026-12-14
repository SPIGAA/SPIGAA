import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/scheduler.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../app/navigation.dart';
import '../app/theme.dart';
import '../core/contracts/classic_source.dart';
import '../core/contracts/classic_status.dart';
import '../core/contracts/grade_recovery.dart';
import '../core/models/grade_subjects.dart';
import '../models.dart';
import '../data/classic/classic.dart';
import '../data/services.dart';
import '../integration/classic/classic_content_controller.dart';
import '../integration/classic/classic_data_controller.dart';
import '../integration/classic/classic_session_recovery.dart';
import '../features/launcher/today_widget.dart';
import '../features/launcher/today_widget_background.dart';
import 'classic_credentials.dart';
import 'update_controller.dart';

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
    UpdateController? updateController,
    this.classicSourceOverride,
    ClassicContentController? classicContentOverride,
    this.classicRecoveryOverride,
  }) : _client = client ?? http.Client(),
       _classicCredentials = classicCredentials ?? ClassicCredentialsStore(),
       updateController = updateController ?? UpdateController() {
    _auth = auth ?? AuthService(client: _client);
    classicContent =
        classicContentOverride ??
        ClassicContentController(source: classicSource);
    classicData.addListener(classicDataStateChanged);
    this.updateController.addListener(notifyListeners);
    _initRecovery();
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

  /// Injected session recovery (tests); the default one drives the WebView.
  final ClassicSessionRecovery? classicRecoveryOverride;
  late final ClassicSessionRecovery _classicRecovery;

  /// Hidden SIGAA session WebView: the production transport for SIGAA
  /// pages (attached by `ClassicDataHost` while linked).
  final ClassicDataController classicData = ClassicDataController();

  /// Android in-app update checks/downloads from GitHub Releases.
  final UpdateController updateController;

  /// Tests inject fixture-backed sources here instead of the WebView.
  final ClassicHtmlSource? classicSourceOverride;

  /// Where SIGAA pages are fetched from: the live WebView, or the
  /// override supplied at construction (tests).
  ClassicHtmlSource get classicSource => classicSourceOverride ?? classicData;

  /// App-owned cache for the SIGAA data behind the home cards and Courses /
  /// Attendance. It survives widget rebuilds and is cleared by a (re)link,
  /// session recovery, or logout.
  late final ClassicContentController classicContent;

  /// Last observed [ClassicDataStatus], so a notification storm (the WebView
  /// emits several updates around warm-up) is only acted on at transitions.
  ClassicDataStatus _lastClassicDataStatus = ClassicDataStatus.idle;

  /// Whether the session was observed as expired since its last successful
  /// portal page. Automatic re-authentication goes
  /// `needsRelink -> warming -> ready`, so waiting for a direct
  /// `needsRelink -> ready` transition would miss the recovery entirely.
  bool _needsRelinkSeen = false;

  /// Episode budget: at most 3 automatic recovery cycles per expiry episode.
  /// Reset when a recovery succeeds or the user manually relinks.
  int _recoveryEpisodeBudget = 0;

  /// The recovery cycle currently running (or joining), so concurrent
  /// detections share one operation — and one post-recovery sequence.
  Future<ClassicRecoveryOutcome>? _recoveryInFlight;

  /// Bumped on logout: a recovery that was still starting must not resurrect
  /// the session after the user signed out.
  int _sessionEpoch = 0;

  /// True while the post-recovery sequence runs. The `ready` transition it
  /// causes must not start a second, full grades reload.
  bool _recoveryPostProcessing = false;

  /// Map from courseSectionId to CourseSection, captured before invalidation
  /// so we can resume specific failed subjects after recovery.
  final Map<String, CourseSection> _failedSubjectSections = {};

  /// Forwards WebView state changes (warming → ready → needsRelink) to the
  /// widget tree, so screens can retry or offer a re-link.
  void classicDataStateChanged() {
    final previous = _lastClassicDataStatus;
    final current = classicData.status;
    _lastClassicDataStatus = current;

    if (current == ClassicDataStatus.needsRelink &&
        previous != ClassicDataStatus.needsRelink) {
      _needsRelinkSeen = true;
      // The session died: recover it automatically. Concurrent detections
      // (this transition + a grade failure) join the same cycle.
      unawaited(requestSessionRecovery());
    }

    if (current == ClassicDataStatus.ready && previous != current) {
      if (_needsRelinkSeen) {
        // Session recovery: whatever was loaded belongs to the dead session.
        // Invalidate both caches so stale completions can never write and the
        // consumers refetch. Grades stay visible until the reload replaces
        // them, avoiding a flash on screen.
        _needsRelinkSeen = false;
        classicContent.invalidateAll();
        _invalidateGrades();
      }
      // Normal initial warm-up (e.g. warming → ready) or a recovered session.
      // `ensureGradesLoaded` no-ops when unlinked, not ready, already loaded,
      // or a load is in flight. During the post-recovery sequence the reload
      // is owned by `_onRecoverySuccess` (it resumes only the failed
      // subjects), so a full batch load is not started here.
      if (classicLinked && !_recoveryPostProcessing) {
        unawaited(ensureGradesLoaded());
      }
    }

    // Notify after invalidation. Screens listen to AppState for link/session
    // transitions and call their controllers' idempotent ensure methods.
    notifyListeners();
  }

  /// Initializes the session recovery and listens for state changes.
  void _initRecovery() {
    _classicRecovery =
        classicRecoveryOverride ??
        ClassicSessionRecovery(
          credentials: _classicCredentials,
          relink: (username, password) => classicData.relinkWithCredentials(
            username: username,
            password: password,
          ),
          validateSession: classicData.validateSession,
        );
    _classicRecovery.addListener(_onRecoveryStateChanged);
  }

  /// Called when the recovery state changes; forwards to AppState listeners.
  void _onRecoveryStateChanged() {
    notifyListeners();
  }

  /// Current session recovery lifecycle state.
  ClassicRecoveryState get recoveryState => _classicRecovery.state;

  /// Outcome of the last completed recovery operation.
  ClassicRecoveryOutcome? get recoveryOutcome => _classicRecovery.lastOutcome;

  /// Whether a recovery operation is currently in flight.
  bool get isRecovering => _classicRecovery.isRecovering;

  /// Requests a session recovery. Returns the outcome.
  ///
  /// One cycle at a time: concurrent callers join the running cycle and get
  /// the same outcome. Automatic cycles are capped by the episode budget
  /// (3 per expiry episode); a user-initiated retry ([manual] = true) is
  /// always allowed because the user explicitly asked for it.
  Future<ClassicRecoveryOutcome> requestSessionRecovery({bool manual = false}) {
    final inFlight = _recoveryInFlight;
    if (inFlight != null) return inFlight;

    final completer = Completer<ClassicRecoveryOutcome>();
    final future = completer.future;
    _recoveryInFlight = future;
    unawaited(_runRecoveryCycle(completer, manual: manual));
    return future;
  }

  /// Runs one recovery cycle: attach → relink → validate → post-recovery.
  Future<void> _runRecoveryCycle(
    Completer<ClassicRecoveryOutcome> completer, {
    required bool manual,
  }) async {
    var outcome = ClassicRecoveryOutcome.transientFailure;
    final epoch = _sessionEpoch;
    try {
      // Fixture-backed tests have no WebView to relink; an injected recovery
      // (tests) still works because it owns its own transport.
      if (classicSourceOverride != null && classicRecoveryOverride == null) {
        appLog('classicRecovery: no transport to recover (fixture source)');
        outcome = ClassicRecoveryOutcome.transientFailure;
      } else if (!manual && _recoveryEpisodeBudget >= 3) {
        appLog('classicRecovery: episode budget exhausted (3 cycles)');
        outcome = ClassicRecoveryOutcome.transientFailure;
      } else {
        if (classicSourceOverride == null) {
          // The relink needs the hidden WebView; make sure it exists.
          await classicData.ensureAttached();
          if (epoch != _sessionEpoch) {
            appLog('classicRecovery: cancelled (signed out)');
            outcome = ClassicRecoveryOutcome.cancelled;
            return;
          }
        }
        if (!manual) {
          _recoveryEpisodeBudget++;
          appLog('classicRecovery: starting cycle $_recoveryEpisodeBudget/3');
        }
        outcome = await _classicRecovery.recover();
        if (outcome == ClassicRecoveryOutcome.success) {
          await _onRecoverySuccess();
        } else if (outcome == ClassicRecoveryOutcome.credentialsMissing ||
            outcome == ClassicRecoveryOutcome.credentialsRejected ||
            outcome == ClassicRecoveryOutcome.humanVerificationRequired) {
          // User interaction required — keep the stored credentials and stop
          // the automatic cycles until the user acts.
          _recoveryEpisodeBudget = 3;
        } else if (outcome == ClassicRecoveryOutcome.cancelled) {
          // Cancelled (e.g. logout) — don't count it against the budget.
          _recoveryEpisodeBudget = 0;
        }
      }
    } catch (error) {
      appLog('classicRecovery: cycle failed (${error.runtimeType})');
      outcome = ClassicRecoveryOutcome.transientFailure;
    } finally {
      if (!completer.isCompleted) completer.complete(outcome);
      if (identical(_recoveryInFlight, completer.future)) {
        _recoveryInFlight = null;
      }
    }
  }

  /// Runs the post-recovery sequence in the exact contract order.
  Future<void> _onRecoverySuccess() async {
    appLog('classicRecovery: success — running post-recovery sequence');
    final epoch = _sessionEpoch;
    _recoveryPostProcessing = true;
    try {
      // 1. confirmSessionReady() — only after successful validation. It
      // publishes `ready`, which invalidates the stale caches (the
      // needsRelink → ready path) and must not start a second reload.
      classicData.confirmSessionReady();

      // 2. Invalidate stale academic caches (the ready transition above did
      // it; keep it idempotent for a recovery that started from a grade
      // failure instead of a status transition).
      classicContent.invalidateAll();
      _invalidateGrades();

      // 3. markClassicLinked with refreshed photo, rewarm: false. The reload
      // is owned by step 4, so the automatic reload inside markClassicLinked
      // is suppressed.
      final photoUrl = await classicData.readClassicPhotoUrl();
      if (epoch != _sessionEpoch) {
        // The user signed out while the recovery was running: drop the
        // result instead of resurrecting the session.
        appLog('classicRecovery: success ignored (signed out)');
        return;
      }
      await markClassicLinked(
        photoUrl: photoUrl,
        rewarm: false,
        reloadGrades: false,
      );

      // 4. Reload: resume ONLY the subjects that failed before the recovery
      // when their CourseSection is known, otherwise a full reload.
      final pending = _failedSubjectSections.entries
          .where(
            (entry) =>
                _gradeSubjects
                    .where((s) => s.courseSectionId == entry.key)
                    .firstOrNull
                    ?.hasError ==
                true,
          )
          .toList();
      _failedSubjectSections.clear();
      if (pending.isNotEmpty) {
        await Future.wait([
          for (final entry in pending)
            retryGradeSubject(entry.key, section: entry.value),
        ]);
      } else {
        // Fallback: full reload.
        await ensureGradesLoaded();
      }
      // The academic data is as complete as it can be: a full reload would
      // only repeat the same requests.
      _gradesLoaded = true;

      // 5. Notify listeners (markClassicLinked already does, but ensure).
      notifyListeners();

      // The episode is over: a new expiry starts a new budget.
      _recoveryEpisodeBudget = 0;
    } finally {
      _recoveryPostProcessing = false;
    }
  }

  AppStatus status = AppStatus.loggedOut;

  /// Home destination selected by the app and Android widget launch intents.
  int homeTabIndex = 0;

  void selectHomeTab(int index) {
    if (index < 0 || index >= HomeTabs.count || homeTabIndex == index) return;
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

  /// Whether the current [grades] list came from a successful load (including
  /// an empty result). Used to dedupe warm-up notifications.
  bool _gradesLoaded = false;

  /// Generation token for the current grades operation. Every new logical
  /// operation (forced refresh or a fresh ensure) bumps it; a completion whose
  /// token no longer matches must not write anything.
  int _gradesRequest = 0;

  /// Session/invalidation epoch. Bumped on logout, relink, and invalidation so
  /// even a request that later reuses the same generation token (impossible
  /// today, but cheap insurance) cannot write into a different session.
  int _gradesEpoch = 0;

  /// The in-flight grades operation, if any, so [ensureGradesLoaded] joins the
  /// SAME future instead of starting a duplicate flow.
  Future<void>? _gradesInFlight;

  /// Per-subject grade states for the recovery/retry UI.
  final List<GradeSubjectState> _gradeSubjects = [];

  /// Subjects with a retry in flight.
  final Set<String> _gradesRetrying = {};

  /// In-flight retry completers per subject (for deduplication).
  final Map<String, Completer<void>> _gradeRetryCompleters = {};

  Enrollment? get enrollment => enrollments.isEmpty ? null : enrollments.first;
  int? get studentId => enrollment?.studentId;

  static const _kToken = 'session_json';
  static const _kThemeMode = 'theme_mode';
  static const _kThemeColor = 'theme_color';
  static const _kLocale = 'locale';
  static const _kClassicLinked = 'classic_linked';
  static const _kClassicPhoto = 'classic_photo';

  /// Whether the SIGAA website is linked, and the photo URL
  /// (verFoto id+key) found on its portal, if any.
  bool classicLinked = false;
  String? classicPhotoUrl;

  /// Light/dark preference; [ThemeMode.system] (the default) follows the OS.
  ThemeMode themeMode = ThemeMode.system;

  /// Accent color preference; green is the default.
  AppThemeColor themeColor = AppThemeColor.green;

  /// Explicit language choice; null follows the device's preferred locale.
  Locale? localePreference;

  /// Per-subject grade states exposed to the UI.
  List<GradeSubjectState> get gradeSubjects =>
      List<GradeSubjectState>.unmodifiable(_gradeSubjects);

  /// Subjects currently being retried.
  Set<String> get gradesRetrying => Set<String>.unmodifiable(_gradesRetrying);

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

  /// Reads the persisted SIGAA link status (safe to call at startup).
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

  /// Stored credentials for the SIGAA login, or null when absent.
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

  /// Remembers the credentials the user just typed, so the SIGAA login
  /// can reuse them later. Never throws: a storage failure only means the
  /// SIGAA link stays unavailable.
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

  /// Called by the SIGAA link screen once the portal was reached.
  Future<void> markClassicLinked({
    String? photoUrl,
    bool rewarm = true,
    bool reloadGrades = true,
  }) async {
    classicLinked = true;
    classicPhotoUrl = photoUrl;
    // A user-visible (re)link may point at a different account. The cached
    // cards and grades are invalid, and the old grade rows are cleared because
    // showing another session's data would be misleading. Automatic recovery
    // (`rewarm: false`) already invalidated both caches on the
    // needsRelink -> ready transition, so it must not invalidate a second time
    // or the just-refreshed data would be discarded and fetched again.
    if (rewarm) {
      _needsRelinkSeen = false;
      classicContent.invalidateAll();
      _invalidateGrades(clearGrades: true);
      // Clears any stale cache and re-warms an already-attached WebView (a
      // no-op before the first attach, which warms by itself).
      classicData.rewarm();
    }
    notifyListeners();
    // The automatic recovery resumes only the failed subjects, so it asks for
    // no full reload here.
    if (classicLinked && reloadGrades) unawaited(ensureGradesLoaded());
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

  /// Refreshes grades from the linked SIGAA WebView. Meu IFSC's
  /// `/v1/notas` endpoint is deliberately not used because it omits some grades.
  /// Grade errors stay local to the grades screen and do not fail sign-in or
  /// the other Meu IFSC datasets.
  ///
  /// This is the explicit/forced path: it always starts a new logical
  /// operation, even when grades are loaded or another load is in flight. The
  /// superseded operation keeps running but can no longer write state.
  Future<void> refreshGrades() async {
    if (!_canLoadGrades) return;
    await _loadGrades(force: true);
  }

  /// Loads grades only when needed.
  ///
  /// - joins an in-flight load instead of starting a duplicate;
  /// - no-ops when the current data was already loaded successfully;
  /// - no-ops while SIGAA is unlinked or its transport is not ready;
  /// - no-ops after an observable [gradesError]: a manual retry
  ///   ([refreshGrades] or the retry button) or an invalidation must clear it
  ///   first, preventing notification storms from auto-retrying forever.
  Future<void> ensureGradesLoaded() {
    if (_isDisposed) return Future<void>.value();
    if (_gradesLoaded) return Future<void>.value();
    final inFlight = _gradesInFlight;
    if (inFlight != null) return inFlight;
    if (gradesError != null) return Future<void>.value();
    if (!_canLoadGrades) return Future<void>.value();
    return _loadGrades(force: false);
  }

  /// Same readiness rules [refreshGrades] has always used.
  bool get _canLoadGrades =>
      _api != null &&
      classicLinked &&
      (classicSourceOverride != null || classicData.ready);

  /// Drops any loaded grades and invalidates every in-flight operation.
  ///
  /// The bump of both tokens makes stale completions unable to write grades,
  /// error, loading, or progress. [clearGrades] is opt-in: invalidation from a
  /// session recovery keeps the previous list on screen (avoiding a flash),
  /// while a fresh link clears it because it may belong to another account.
  void _invalidateGrades({bool clearGrades = false}) {
    _gradesEpoch++;
    _gradesRequest++;
    _gradesLoaded = false;
    gradesError = null;
    gradesLoading = false;
    gradesProgress = null;
    _gradesInFlight = null;
    // Cancel the pending per-subject retries: their results belong to the
    // dead session, and their callers must not wait forever.
    for (final completer in _gradeRetryCompleters.values) {
      if (!completer.isCompleted) completer.complete();
    }
    _gradeRetryCompleters.clear();
    _gradesRetrying.clear();
    if (clearGrades) {
      grades = const [];
      _gradeSubjects.clear();
    }
  }

  Future<void> _loadGrades({required bool force}) {
    final request = ++_gradesRequest;
    final epoch = _gradesEpoch;
    _gradesLoaded = false;
    gradesLoading = true;
    gradesProgress = null;
    gradesError = null;
    appLog('grades: ${force ? 'refresh' : 'ensure'} started');
    final future = _runGradesLoad(request: request, epoch: epoch);
    _gradesInFlight = future;
    notifyListeners();
    return future;
  }

  bool _isCurrentGradesOp(int request, int epoch) =>
      request == _gradesRequest && epoch == _gradesEpoch && !_isDisposed;

  /// Updates a subject's state and notifies. Creates the subject if it doesn't exist.
  ///
  /// The subject's identity is [courseSectionId] (SIGAA's `idTurma`) and nothing
  /// else. [description] is presentation data: two sections may share a name, so
  /// it must never be used to match rows.
  ///
  /// `component` and `error` use the [keepGradeSubjectValue] sentinel: omitting
  /// them keeps the current value, passing `null` clears it.
  void _updateSubjectState(
    String courseSectionId, {
    Object? component = keepGradeSubjectValue,
    Object? error = keepGradeSubjectValue,
    bool? retrying,
    int? retryAttempt,
    String? description,
  }) {
    final index = _gradeSubjects.indexWhere(
      (s) => s.courseSectionId == courseSectionId,
    );
    if (index >= 0) {
      final current = _gradeSubjects[index];
      final updated = current.copyWith(
        component: component,
        error: error,
        retrying: retrying,
        retryAttempt: retryAttempt,
        description: description,
      );
      if (updated != current) {
        _gradeSubjects[index] = updated;
        notifyListeners();
      }
    } else {
      // A status-only update for an unknown id must never invent a subject:
      // that is how invisible "phantom" rows used to be created for every
      // retry event (the API reports the real idTurma, which could differ from
      // the name-keyed row that existed at the time).
      if (description == null &&
          identical(component, keepGradeSubjectValue) &&
          identical(error, keepGradeSubjectValue)) {
        return;
      }
      // Create new subject state
      final newState = GradeSubjectState(
        courseSectionId: courseSectionId,
        description: description ?? courseSectionId,
        component: identical(component, keepGradeSubjectValue)
            ? null
            : component as GradeComponent?,
        error: identical(error, keepGradeSubjectValue) ? null : error,
        retrying: retrying ?? false,
        retryAttempt: retryAttempt ?? 0,
      );
      _gradeSubjects.add(newState);
      notifyListeners();
    }
  }

  /// Collapses [_gradeSubjects] to exactly one row per `courseSectionId`.
  ///
  /// Delegates to [reconcileGradeSubjectRows], which keeps `retrying` truthful:
  /// it is derived from [_gradesRetrying] (the authoritative in-flight set)
  /// instead of being inherited from a merged duplicate, so a finished
  /// operation never leaves a stale spinner behind while a retry that belongs
  /// to another active operation is preserved.
  ///
  /// Identity is `courseSectionId` only: two sections that legitimately share a
  /// name stay two independent rows (see
  /// docs/cross-subject-contamination-audit.md). Only status residue is dropped;
  /// anything already visible survives, including rows absent from the latest
  /// partial result, so a batch interrupted by session expiry cannot lose a
  /// grade (docs/recovery-contract.md: "valid cached grades are never replaced
  /// by an empty or invalid list").
  void _reconcileGradeSubjects() {
    final reconciled = reconcileGradeSubjectRows(
      _gradeSubjects,
      activeRetries: _gradesRetrying,
    );

    var changed = reconciled.length != _gradeSubjects.length;
    for (var i = 0; !changed && i < reconciled.length; i++) {
      changed = reconciled[i] != _gradeSubjects[i];
    }
    if (!changed) return;
    _gradeSubjects
      ..clear()
      ..addAll(reconciled);
  }

  /// The grade currently attached to [courseSectionId], if any.
  GradeComponent? _subjectComponent(String courseSectionId) {
    for (final subject in _gradeSubjects) {
      if (subject.courseSectionId == courseSectionId) return subject.component;
    }
    return null;
  }

  Future<void> _runGradesLoad({
    required int request,
    required int epoch,
  }) async {
    final loaded = <GradeComponent>[];
    try {
      final api = ClassicApi(classicSource);

      // Captured before loading only so a failed subject can be remembered for
      // a single-subject resume. Subject identity never depends on it.
      List<CourseSection>? currentSections;
      if (classicContent.courses != null) {
        currentSections = classicContent.courses;
      }

      final result = await api.gradeComponents(
        onProgress: (progress) {
          if (!_isCurrentGradesOp(request, epoch)) return;
          gradesProgress = progress;
          notifyListeners();
        },
        onGradeLoaded: (courseSectionId, grade) {
          if (!_isCurrentGradesOp(request, epoch)) return;
          loaded.add(grade);

          // The API delivers SIGAA's own idTurma, so the subject is keyed by
          // identity even when the course list has not been loaded yet.
          _updateSubjectState(
            courseSectionId,
            component: grade,
            error: null,
            retrying: false,
            retryAttempt: 0,
            description: grade.description,
          );

          grades = List<GradeComponent>.unmodifiable(loaded);
          notifyListeners();
        },
        onSubjectFailed: (failure) {
          if (!_isCurrentGradesOp(request, epoch)) return;

          // The failure already carries SIGAA's own subject id — use it
          // instead of guessing from the name.
          final courseSectionId = failure.courseSectionId;
          final matchingSection = currentSections
              ?.where((s) => s.courseSectionId == courseSectionId)
              .firstOrNull;
          if (matchingSection != null) {
            // Remember the section so the subject can be resumed alone after
            // a session recovery.
            _failedSubjectSections[courseSectionId] = matchingSection;
          }

          // Keep any grade this subject already has: a failed reload must not
          // destroy valid cached data.
          _updateSubjectState(
            courseSectionId,
            error: failure.error,
            retrying: false,
            retryAttempt: 0,
            description: failure.description,
          );

          // If sessionExpired, trigger session recovery
          if (failure.kind == ClassicGradeFailureKind.sessionExpired &&
              !failure.cancelled) {
            appLog(
              'grades: sessionExpired on subject ${failure.courseSectionId}; requesting recovery',
            );
            unawaited(requestSessionRecovery());
          }

          notifyListeners();
        },
        onRetryEvent: (event) {
          if (!_isCurrentGradesOp(request, epoch)) return;

          // Update retrying state for UI. Only a scheduled retry means the
          // subject is being retried — `started` also fires for the very
          // first attempt of a healthy subject. The event carries the subject
          // name, so a status update for a subject whose grade has not arrived
          // yet targets (and creates) the row under its real id.
          switch (event.stage) {
            case GradeRetryStage.scheduled:
              _gradesRetrying.add(event.courseSectionId);
              _updateSubjectState(
                event.courseSectionId,
                retrying: true,
                retryAttempt: event.attempt,
                description: event.description,
              );
              break;
            case GradeRetryStage.started:
              if (_gradesRetrying.contains(event.courseSectionId)) {
                _updateSubjectState(
                  event.courseSectionId,
                  retrying: true,
                  retryAttempt: event.attempt,
                  description: event.description,
                );
              }
              break;
            case GradeRetryStage.succeeded:
            case GradeRetryStage.failed:
            case GradeRetryStage.exhausted:
            case GradeRetryStage.cancelled:
              _gradesRetrying.remove(event.courseSectionId);
              _updateSubjectState(
                event.courseSectionId,
                retrying: false,
                retryAttempt: 0,
                description: event.description,
              );
              break;
          }
          notifyListeners();
        },
        retryPolicy: const ClassicGradeRetryPolicy(),
        isStale: () => !_isCurrentGradesOp(request, epoch),
      );

      if (!_isCurrentGradesOp(request, epoch)) return;
      grades = result;
      _gradesLoaded = true;
      appLog('grades: loaded ${result.length} class reports');
    } on ClassicNeedsRelinkException catch (error) {
      if (!_isCurrentGradesOp(request, epoch)) return;
      gradesError = error;
      _gradesLoaded = false;
      appLog('grades: SIGAA session expired');

      // Update all subjects without grades to show session expired
      for (final subject in _gradeSubjects) {
        if (subject.component == null && subject.error == null) {
          _updateSubjectState(
            subject.courseSectionId,
            error: error,
            retrying: false,
            retryAttempt: 0,
          );
        }
      }

      // Trigger session recovery
      unawaited(requestSessionRecovery());
    } catch (error) {
      if (!_isCurrentGradesOp(request, epoch)) return;
      gradesError = error;
      _gradesLoaded = false;
      appLog('grades: failed (${error.runtimeType})');
    } finally {
      if (request == _gradesRequest && epoch == _gradesEpoch) {
        _gradesInFlight = null;
        if (!_isDisposed) {
          // Heal any residue from rows created under an earlier key scheme and
          // collapse to one row per courseSectionId. Runs only for the current,
          // non-disposed operation.
          //
          // This operation is finishing, so none of its own retries are in
          // flight anymore: drop their entries first, but keep the entries
          // owned by a single-subject retry that is still running so its
          // spinner and retry attempt survive.
          _gradesRetrying.removeWhere(
            (id) => !_gradeRetryCompleters.containsKey(id),
          );
          // Reconcile against that cleaned set, the authoritative in-flight
          // state at this point, so a finished operation can never leave a
          // stale `retrying` flag behind.
          _reconcileGradeSubjects();
          gradesLoading = false;
          gradesProgress = null;
          notifyListeners();
        }
      }
    }
  }

  /// Retries loading grades for exactly ONE subject.
  ///
  /// Deduplicated per subject (concurrent calls for the same subject join one
  /// operation). Never merges two subjects. Refuses to write into a newer
  /// session (guarded by epoch/generation tokens).
  Future<void> retryGradeSubject(
    String courseSectionId, {
    CourseSection? section,
  }) async {
    // Check if already retrying this subject
    final existingCompleter = _gradeRetryCompleters[courseSectionId];
    if (existingCompleter != null) {
      return existingCompleter.future;
    }

    // Capture epoch/guard tokens at call time
    final request = _gradesRequest;
    final epoch = _gradesEpoch;

    // Resolve the CourseSection
    CourseSection? targetSection = section;
    if (targetSection == null && classicContent.courses != null) {
      targetSection = classicContent.courses!
          .where((s) => s.courseSectionId == courseSectionId)
          .firstOrNull;
    }

    // Register completer early for deduplication (even if section not found)
    final completer = Completer<void>();
    _gradeRetryCompleters[courseSectionId] = completer;
    _gradesRetrying.add(courseSectionId);
    _updateSubjectState(courseSectionId, retrying: true, retryAttempt: 1);
    notifyListeners();

    if (targetSection == null) {
      // Cannot retry without a section — fall back to full reload
      appLog('retryGradeSubject: no section for $courseSectionId; full reload');
      unawaited(refreshGrades());
      _gradesRetrying.remove(courseSectionId);
      _updateSubjectState(courseSectionId, retrying: false, retryAttempt: 0);
      if (identical(_gradeRetryCompleters[courseSectionId], completer)) {
        _gradeRetryCompleters.remove(courseSectionId);
      }
      if (!completer.isCompleted) completer.complete();
      return completer.future;
    }
    _gradesRetrying.add(courseSectionId);
    _updateSubjectState(courseSectionId, retrying: true, retryAttempt: 1);
    notifyListeners();

    unawaited(() async {
      try {
        final api = ClassicApi(classicSource);
        final grade = await api.gradeComponentFor(
          targetSection!,
          retryPolicy: const ClassicGradeRetryPolicy(),
          isStale: () => !_isCurrentGradesOp(request, epoch),
          onRetryEvent: (event) {
            if (!_isCurrentGradesOp(request, epoch)) return;
            switch (event.stage) {
              case GradeRetryStage.scheduled:
              case GradeRetryStage.started:
                _updateSubjectState(
                  courseSectionId,
                  retrying: true,
                  retryAttempt: event.attempt,
                  description: event.description,
                );
                break;
              case GradeRetryStage.succeeded:
              case GradeRetryStage.failed:
              case GradeRetryStage.exhausted:
              case GradeRetryStage.cancelled:
                _updateSubjectState(
                  courseSectionId,
                  retrying: false,
                  retryAttempt: 0,
                  description: event.description,
                );
                break;
            }
            notifyListeners();
          },
        );

        if (!_isCurrentGradesOp(request, epoch)) return;

        // Success: update subject state and grades list. The previous component
        // is captured first so the aggregated list is updated in place by
        // identity — never by display name, which another section may share.
        final previousComponent = _subjectComponent(courseSectionId);
        _updateSubjectState(
          courseSectionId,
          component: grade,
          error: null,
          retrying: false,
          retryAttempt: 0,
        );

        // Update the aggregated grades list
        final existingIndex = previousComponent == null
            ? -1
            : grades.indexWhere((g) => identical(g, previousComponent));
        final newGrades = List<GradeComponent>.of(grades);
        if (existingIndex >= 0) {
          newGrades[existingIndex] = grade;
        } else {
          newGrades.add(grade);
        }
        grades = List<GradeComponent>.unmodifiable(newGrades);

        // Remove from failed subjects map if present
        _failedSubjectSections.remove(courseSectionId);

        notifyListeners();
      } catch (error) {
        if (!_isCurrentGradesOp(request, epoch)) return;

        final kind = classifyClassicGradeFailure(error);
        // Keep the grade this subject already has: a failed retry must not
        // destroy valid cached data.
        _updateSubjectState(
          courseSectionId,
          error: error,
          retrying: false,
          retryAttempt: 0,
        );

        // If sessionExpired, trigger session recovery
        if (kind == ClassicGradeFailureKind.sessionExpired) {
          appLog(
            'retryGradeSubject: sessionExpired on $courseSectionId; requesting recovery',
          );
          unawaited(requestSessionRecovery());
        }

        notifyListeners();
      } finally {
        _gradesRetrying.remove(courseSectionId);
        if (identical(_gradeRetryCompleters[courseSectionId], completer)) {
          _gradeRetryCompleters.remove(courseSectionId);
        }
        if (!completer.isCompleted) completer.complete();
      }
    }());

    return completer.future;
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
    // Cancel any pending recovery so a late completion cannot publish ready
    // or write grades.
    _sessionEpoch++;
    _classicRecovery.cancel();
    _recoveryEpisodeBudget = 0;
    _failedSubjectSections.clear();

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
    _invalidateGrades(clearGrades: true);
    classicContent.invalidateAll();
    _needsRelinkSeen = false;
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
    _classicRecovery.removeListener(_onRecoveryStateChanged);
    updateController.removeListener(notifyListeners);
    updateController.dispose();
    classicContent.dispose();
    classicData.dispose();
    super.dispose();
  }
}

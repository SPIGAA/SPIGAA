import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/scheduler.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../app/navigation.dart';
import '../app/theme.dart';
import '../core/models/grade_subjects.dart';
import '../models.dart';
import '../data/cache/account_store.dart';
import '../data/cache/cache_location.dart';
import '../data/cache/cache_repository.dart';
import '../data/cache/cache_store.dart';
import '../data/classic/classic.dart';
import '../data/classic/classic_grade_recovery.dart';
import '../data/services.dart';
import '../data/sync/classic_operation_queue.dart';
import '../data/sync/classic_operation_runner.dart';
import '../data/sync/classic_transport_fence.dart';
import '../data/sync/resource_spec.dart';
import '../data/sync/sync_coordinator.dart';
import '../data/sync/sync_engine.dart';
import '../data/sync/sync_notice.dart';
import '../data/sync/sync_state.dart';
import '../features/classic/classic_content_controller.dart';
import '../features/classic/classic_data_controller.dart';
import '../features/classic/classic_session_recovery.dart';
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
    ClassicDataController? classicDataOverride,
    this.classicRecoveryOverride,
    AccountStore? accountStore,
    CacheStore? cacheStore,
    ClassicOperationQueue? operationQueue,
  }) : _client = client ?? http.Client(),
       _classicCredentials = classicCredentials ?? ClassicCredentialsStore(),
       _cacheStore = cacheStore ?? _defaultCacheStore(),
       _classicQueue = operationQueue ?? ClassicOperationQueue(),
       classicData = classicDataOverride ?? ClassicDataController(),
       updateController = updateController ?? UpdateController() {
    _auth = auth ?? AuthService(client: _client);
    _accountStore =
        accountStore ??
        AccountStore(hasCachedData: () => _cacheStore.hasAnyData());
    _cacheRepository = CacheRepository(
      store: _cacheStore,
      accountKey: () => accountKey,
    );
    syncCoordinator = SyncCoordinator(
      engine: SyncEngine(repository: _cacheRepository),
      repository: _cacheRepository,
    );
    classicContent =
        classicContentOverride ??
        ClassicContentController(
          source: classicSource,
          operationQueue: _classicQueue,
          coordinator: syncCoordinator,
        );
    classicData.addListener(classicDataStateChanged);
    this.updateController.addListener(notifyListeners);
    _initRecovery();
  }

  bool _notificationPending = false;
  bool _isDisposed = false;

  /// The default file-backed cache.
  ///
  /// The location resolves the root and proves that it is excluded from
  /// platform backups; the store refuses to write while that guarantee does
  /// not hold.
  static CacheStore _defaultCacheStore() {
    final location = CacheLocation();
    return FileCacheStore(
      resolveRoot: location.resolveRoot,
      backupExclusionProbe: location.isBackupExcluded,
    );
  }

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

  /// Canonical account binding (identity + session record).
  late final AccountStore _accountStore;

  /// Persistent cache used to purge an account's data on logout/switch.
  final CacheStore _cacheStore;

  late final CacheRepository _cacheRepository;
  late final SyncCoordinator syncCoordinator;

  /// Queue that serializes the logical operations sharing the SIGAA WebView.
  ///
  /// Owned here and injected into [classicContent], so a content load and a
  /// grade load can never interleave on the same JSF ViewState.
  final ClassicOperationQueue _classicQueue;

  /// Fence used when the session ends: it proves that no logical operation
  /// and no issued WebView call is still running before the session is reset.
  late final ClassicTransportFence _classicFence;

  /// The bound account, or null when no account is bound yet.
  CachedAccount? _account;

  /// Account keys whose cache directory could not be deleted.
  ///
  /// While a key is in this set its cache is unreachable: the directory may
  /// still hold the records of a session that is gone, so it is deleted
  /// before that account's cache is used again.
  final Set<String> _pendingPurges = <String>{};
  // If the durable obligation list cannot be read, no cached account can be
  // trusted during this process. A successful read on a later bind may clear
  // this quarantine; failed marker writes abort account transitions.
  bool _pendingPurgeListUnavailable = false;

  /// Directory-safe identity of the bound account, or null when unbound.
  ///
  /// It is also null while the account's own directory still has to be
  /// purged: the records in it belong to a session that no longer exists, so
  /// the cache stays unreachable for that account until the deletion
  /// succeeds (fail closed, plan §4.2).
  String? get accountKey {
    final account = _account;
    if (account == null) return null;
    if (_pendingPurgeListUnavailable ||
        _pendingPurges.contains(account.accountKey)) {
      return null;
    }
    return account.accountKey;
  }

  /// The logical-operation queue shared with [classicContent].
  ClassicOperationQueue get classicQueue => _classicQueue;

  /// Runner the UI surfaces use to run their logical SIGAA operations.
  ///
  /// It wraps the same [classicQueue] the grade loader and the content
  /// controller use, so a screen load (a class detail, a quiz, a news list)
  /// can never interleave with them on the shared JSF session.
  late final ClassicOperationRunner _classicRunner = ClassicOperationRunner(
    _classicQueue,
  );

  /// Runner over the shared [classicQueue], for the UI surfaces.
  ClassicOperationRunner get classicRunner => _classicRunner;

  /// Returns the sync state for a given resource.
  SyncState syncStateFor(String resource, {String? scope}) =>
      syncCoordinator.stateFor(resource, scope: scope);

  /// Returns all pending sync notices.
  List<SyncNotice> get syncNotices => syncCoordinator.notices;

  /// Clears all sync notices.
  void clearSyncNotices() => syncCoordinator.clearNotices();

  /// Injected session recovery (tests); the default one drives the WebView.
  final ClassicSessionRecovery? classicRecoveryOverride;
  late final ClassicSessionRecovery _classicRecovery;

  /// Hidden SIGAA session WebView: the production transport for SIGAA
  /// pages (attached by `ClassicDataHost` while linked).
  ///
  /// Tests inject a controller here instead of the WebView.
  late final ClassicDataController classicData;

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
      if (!classicData.portalSessionTrusted) {
        // Account transitions require an explicit relink; never auto-submit
        // credentials from the previous portal principal.
        notifyListeners();
        return;
      }
      // The session died: recover it automatically. Concurrent detections
      // (this transition + a grade failure) join the same cycle.
      _requestDetachedRecovery();
    }

    if (current == ClassicDataStatus.ready && previous != current) {
      // A ready session means a fresh (or recovered) transport: a poisoned
      // one is gone, so the queue may accept operations again.
      _classicQueue.resetAfterAttach();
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
    _classicFence = ClassicTransportFence(
      queue: _classicQueue,
      transportIdle: (timeout) => classicData.transportIdle(timeout: timeout),
      poisonTransport: () => classicData.clearSession(),
    );
    _classicRecovery =
        classicRecoveryOverride ??
        ClassicSessionRecovery(
          credentials: _classicCredentials,
          relink: (username, password) => relinkClassic(username, password),
          validateSession: _validateClassicSession,
        );
    _classicRecovery.addListener(_onRecoveryStateChanged);
  }

  /// Probes the shared session through the queue.
  ///
  /// The probe is one authenticated fetch on the shared transport, so it
  /// takes part in the queue like every other operation: it must never
  /// overlap with a logical JSF operation. A refused probe means the session
  /// is being torn down — it is not authenticated.
  Future<bool> _validateClassicSession() async {
    try {
      return await _classicQueue.run<bool>(
        label: 'classic-validate-session',
        priority: ClassicOperationPriority.user,
        body: (token) => classicData.validateSession(),
      );
    } on ClassicOperationRejected {
      appLog('classicRecovery: session probe refused');
      return false;
    } on ClassicOperationUnhealthy {
      appLog('classicRecovery: session probe skipped, transport unhealthy');
      return false;
    }
  }

  /// Re-links SIGAA with exclusive access to the shared WebView.
  ///
  /// A relink navigates the WebView, so it must not run while another
  /// logical operation is active: the queue waits for the active operation
  /// to settle first and keeps new operations out meanwhile.
  Future<ClassicRelinkOutcome> relinkClassic(
    String username,
    String password,
  ) async {
    try {
      return await _classicQueue.runExclusive<ClassicRelinkOutcome>(
        label: 'classic-relink',
        waitTimeout: _relinkExclusiveTimeout,
        body: (token) => classicData.relinkWithCredentials(
          username: username,
          password: password,
        ),
      );
    } on ClassicOperationUnhealthy {
      appLog('classicRecovery: relink skipped, transport unhealthy');
      return ClassicRelinkOutcome.failed;
    } on ClassicOperationRejected {
      appLog('classicRecovery: relink refused');
      return ClassicRelinkOutcome.failed;
    }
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

  /// Requests a session recovery from inside a logical operation.
  ///
  /// The recovery is detached from the current operation's zone: it must
  /// wait for the operation to finish instead of running inside it.
  void _requestDetachedRecovery() {
    unawaited(
      _classicQueue
          .runDetached(() async {
            await requestSessionRecovery();
          })
          .catchError((Object error) {
            appLog(
              'classicRecovery: detached cycle failed (${error.runtimeType})',
            );
          }),
    );
  }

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
          if (epoch != _sessionEpoch) {
            outcome = ClassicRecoveryOutcome.cancelled;
            return;
          }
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
      final photoUrl = await _readClassicPhotoUrl();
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

  /// Whether cached startup data was hydrated in the current restore.
  bool _startupHydrated = false;
  bool _startupEnrollmentsKnown = false;
  bool _startupScheduleKnown = false;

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

  /// Whether grades have been hydrated from cache in the current session.
  bool _gradesHydrated = false;

  /// In-flight grades hydration future for deduplication.
  Future<void>? _gradesHydration;

  Enrollment? get enrollment => enrollments.isEmpty ? null : enrollments.first;
  int? get studentId => enrollment?.studentId;

  static const _kToken = 'session_json';
  static const _kThemeMode = 'theme_mode';
  static const _kThemeColor = 'theme_color';
  static const _kLocale = 'locale';
  static const _kClassicLinked = 'classic_linked';
  static const _kClassicPhoto = 'classic_photo';

  /// How long the logical queue may take to drain before the transport is
  /// considered poisoned during a session transition.
  static const Duration _fenceDrainTimeout = Duration(seconds: 10);

  /// How long the WebView transport may take to settle before it is
  /// considered poisoned during a session transition.
  static const Duration _fenceIdleTimeout = Duration(seconds: 10);

  /// How long a relink waits for the active logical operation to settle.
  static const Duration _relinkExclusiveTimeout = Duration(seconds: 30);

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
    if (rewarm) classicData.confirmExplicitRelink();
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
      //
      // The re-warm navigates the shared WebView, so it runs as a queued
      // operation: it waits for the running operation to settle and keeps the
      // next one behind it. It is not awaited — the link flow must not block
      // on an operation that is still in flight.
      unawaited(_rewarmTransport());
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

  /// Re-warms the shared WebView as a queued operation.
  ///
  /// The re-warm navigates the page, so it must not run while another
  /// logical operation is active: the queue keeps it behind the running
  /// operation and in front of the ones that follow. The transport's own
  /// readiness gate makes the operations that start afterwards wait for the
  /// new page.
  Future<void> _rewarmTransport() async {
    try {
      await _classicQueue.run<void>(
        label: 'classic-rewarm',
        priority: ClassicOperationPriority.user,
        body: (token) async => classicData.rewarm(),
      );
    } on ClassicOperationRejected {
      appLog('classicRewarm: refused');
    } on ClassicOperationUnhealthy {
      appLog('classicRewarm: skipped, transport unhealthy');
    }
  }

  /// Reads the profile photo through the shared WebView.
  ///
  /// The read runs on the shared session, so it takes part in the queue like
  /// every other operation. A refused read simply yields no photo.
  Future<String?> _readClassicPhotoUrl() async {
    try {
      return await _classicQueue.run<String?>(
        label: 'classic-photo',
        priority: ClassicOperationPriority.user,
        body: (token) => classicData.readClassicPhotoUrl(),
      );
    } on ClassicOperationRejected {
      appLog('classicPhoto: read refused');
      return null;
    } on ClassicOperationUnhealthy {
      appLog('classicPhoto: read skipped, transport unhealthy');
      return null;
    }
  }

  /// Restore a previously persisted session, if any.
  Future<void> restore() async {
    _startupHydrated = false;
    _startupEnrollmentsKnown = false;
    _startupScheduleKnown = false;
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
    // The deletions that failed earlier are retried before the cache is
    // used, so a directory that survived a failed purge is removed instead of
    // being served to whoever signs in next.
    await _loadPendingPurges();
    await _retryPendingPurges();
    final raw = prefs.getString(_kToken);

    // The canonical record owns the session; the legacy `session_json` is
    // only a migration source (plan §4.1).
    CachedAccount? account;
    var canonicalIdentityUnresolved = false;
    try {
      account = await _accountStore.read();
    } catch (e) {
      // The record may still exist and belong to another account; only a
      // successful read proves there is no canonical identity to protect.
      canonicalIdentityUnresolved = true;
      appLog('restore: account record unreadable (${e.runtimeType})');
    }

    if (account != null) {
      _account = account;
      _session = Session(
        accessToken: account.accessToken,
        refreshToken: account.refreshToken,
        expiresAt: account.expiresAt,
      );
      _api = ApiClient(auth: _auth, session: _session!, client: _client);
      // Hydrate cached data before network validation.
      await _hydrateCachedStartupData();
      if (_startupHydrated) {
        status = AppStatus.ready;
        notifyListeners();
      }
      if (raw != null) {
        try {
          await prefs.remove(_kToken);
        } catch (storageError) {
          appLog(
            'restore: could not remove legacy session '
            '(${storageError.runtimeType})',
          );
        }
      }
    } else if (raw == null) {
      appLog('restore: no saved session; showing sign-in');
      _session = null;
      _api = null;
      status = AppStatus.loggedOut;
      notifyListeners();
      unawaited(clearTodayWidget());
      return;
    } else {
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
        appLog('restore: legacy path - before hydrate');
        // Hydrate cached data before network validation.
        await _hydrateCachedStartupData();
        appLog(
          'restore: legacy path - after hydrate, _startupHydrated=$_startupHydrated',
        );
        if (_startupHydrated) {
          status = AppStatus.ready;
          notifyListeners();
        }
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
      // Migration happens after the load: the provider's profile carries the
      // same login name, so the canonical binding can be created without
      // reading the secure credential store on the startup path.
    }

    try {
      await _loadAll(canonicalIdentityUnresolved: canonicalIdentityUnresolved);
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
        if (_startupHydrated) {
          appLog('restore: transient failure, using cached data');
          status = AppStatus.ready;
          notifyListeners();
        } else {
          _restoreFailed(e);
        }
      }
    } catch (e) {
      // Keep the token and offer retry instead of sending a returning user to
      // the sign-in form for transient API or storage failures.
      unawaited(markNextClassWidgetOffline());
      if (_startupHydrated) {
        appLog('restore: transient failure, using cached data');
        status = AppStatus.ready;
        notifyListeners();
      } else {
        _restoreFailed(e);
      }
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

  /// Hydrates cached profile/enrollments/schedule/grades on startup.
  /// Returns true if at least profile was hydrated.
  Future<bool> _hydrateCachedStartupData() async {
    if (accountKey == null) return false;
    final profile = await syncCoordinator.readCached(ResourceCatalog.profile);
    final enrollments = await syncCoordinator.readCached(
      ResourceCatalog.enrollments,
    );
    final schedule = await syncCoordinator.readCached(ResourceCatalog.schedule);
    if (profile != null) userProfile = profile.value;
    if (enrollments != null) {
      this.enrollments = enrollments.value;
      _startupEnrollmentsKnown = true;
    }
    if (schedule != null) {
      this.schedule = schedule.value;
      _startupScheduleKnown = true;
    }
    // The grades are cached per course section and are hydrated from the disk
    // here, without waiting for the portal: offline the WebView can never
    // become ready, so the startup path is the only chance to publish them.
    await _hydrateGradesFromCache();
    _startupHydrated = profile != null;
    if (_startupHydrated) notifyListeners();
    return _startupHydrated;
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
      if (!await _bindAccount(username)) {
        // Do not let this session fall through to the legacy token record or
        // update a previous account's canonical record after a failed bind.
        _account = null;
        _session = null;
        _api = null;
        _fail(AuthFailure.unknown, 'Could not persist the account binding');
        return;
      }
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
      final online = await _loadAll();
      if (online) await refreshGrades();
      appLog('refresh: data updated');
    } on AuthException catch (e) {
      appLog('refresh FAILED [${e.kind.name}]');
      unawaited(markNextClassWidgetOffline());
      if (e.kind == AuthFailure.sessionExpired) {
        _fail(e.kind, e.message);
      } else if (userProfile != null) {
        // Transient failure with cached data: keep ready.
        appLog('refresh: transient failure, keeping cached data');
        status = AppStatus.ready;
        notifyListeners();
      } else {
        _fail(e.kind, e.message);
      }
    } catch (e) {
      appLog('refresh FAILED [unexpected] ${e.runtimeType}');
      unawaited(markNextClassWidgetOffline());
      if (userProfile != null) {
        appLog('refresh: transient failure, keeping cached data');
        status = AppStatus.ready;
        notifyListeners();
      } else {
        _fail(AuthFailure.unknown, e.runtimeType.toString());
      }
    }
  }

  Future<bool> _loadAll({bool canonicalIdentityUnresolved = false}) async {
    final api = _api!;
    appLog('_loadAll start: cache binding present=${accountKey != null}');
    // A legacy session may have no canonical account binding yet: the sync
    // engine refuses to run without one (it could not scope a cache write).
    // Fetch directly in that window; the binding is created after the
    // identity fields are known, and later resources sync through the cache.
    final cacheBound = syncCoordinator.accountKey != null;

    final UserProfile loadedProfile;
    if (cacheBound) {
      final profileResult = await syncCoordinator.sync(
        spec: ResourceCatalog.profile,
        fetch: api.getUserProfile,
      );
      if (profileResult.value == null) {
        if (userProfile == null) {
          throw profileResult.error ?? StateError('profile load failed');
        }
        return false;
      }
      loadedProfile = profileResult.value!;
    } else {
      loadedProfile = await api.getUserProfile();
    }
    userProfile = loadedProfile;

    final List<Enrollment> loadedEnrollments;
    if (syncCoordinator.accountKey != null) {
      final enrollmentsResult = await syncCoordinator.sync(
        spec: ResourceCatalog.enrollments,
        fetch: api.getEnrollments,
      );
      if (enrollmentsResult.value == null) {
        if (!_startupEnrollmentsKnown) {
          throw enrollmentsResult.error ??
              StateError('enrollments load failed');
        }
        return false;
      }
      loadedEnrollments = enrollmentsResult.value!;
    } else {
      loadedEnrollments = await api.getEnrollments();
    }
    enrollments = loadedEnrollments;
    final id = studentId;
    if (id != null) {
      final bound = await _ensureAccountBinding(id);
      if (!bound && canonicalIdentityUnresolved) {
        // The canonical record could not be read before the legacy session
        // was used. It may still exist and belong to a different account, so
        // this session has no trustworthy owner: stop before any credential
        // is persisted, and let the caller surface a restore failure.
        throw StateError('Canonical account identity could not be resolved');
      }
      appLog('_loadAll: before schedule sync');
      List<ScheduleDay> loadedSchedule;
      if (syncCoordinator.accountKey != null) {
        final scheduleResult = await syncCoordinator.sync(
          spec: ResourceCatalog.schedule,
          fetch: () => api.getSchedule(id),
        );
        appLog('_loadAll: after schedule sync');
        if (scheduleResult.value == null) {
          if (!_startupScheduleKnown) {
            throw scheduleResult.error ?? StateError('schedule load failed');
          }
          return false;
        }
        loadedSchedule = scheduleResult.value!;
      } else {
        loadedSchedule = await api.getSchedule(id);
      }
      schedule = loadedSchedule;
      _session = api.session;
      if (bound) {
        await _persist();
      } else {
        // A safe legacy-only migration (no canonical identity existed) may
        // continue unbound, but this session must not be written to the
        // legacy record until a binding succeeds.
        appLog('_loadAll: account unbound; session not persisted');
      }
    }
    status = AppStatus.ready;
    notifyListeners();
    unawaited(
      pushTodayWidget(
        schedule: schedule,
        todayWeekday: DateTime.now().weekday % 7 + 1,
        userName: userProfile?.fullName ?? '',
      ),
    );
    unawaited(synchronizeTodayWidgetBackgroundRefresh());
    return true;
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
    if (_isDisposed) return Future.value();
    if (_gradesLoaded) return Future.value();
    final inFlight = _gradesInFlight;
    if (inFlight != null) return inFlight;
    if (gradesError != null) return Future.value();
    if (!_canLoadGrades) return Future.value();
    if (!_gradesHydrated) {
      final hydration = _gradesHydration;
      if (hydration != null) {
        return hydration.then((_) => _continueEnsureGrades());
      }
      final started = _hydrateGradesFromCache();
      _gradesHydration = started;
      return started
          .whenComplete(() {
            if (identical(_gradesHydration, started)) _gradesHydration = null;
          })
          .then((_) => _continueEnsureGrades());
    }
    return _continueEnsureGrades();
  }

  Future<void> _continueEnsureGrades() {
    if (_isDisposed || _gradesLoaded) return Future.value();
    final inFlight = _gradesInFlight;
    if (inFlight != null) return inFlight;
    if (gradesError != null || !_canLoadGrades) return Future.value();
    return _loadGrades(force: false);
  }

  /// Hydrates grades from the offline cache.
  ///
  /// The read is guarded by the grades epoch: a read that started before an
  /// invalidation describes a session that is gone, so it may publish neither
  /// the grades nor their freshness.
  Future<void> _hydrateGradesFromCache() async {
    if (accountKey == null || syncCoordinator.accountKey == null) return;
    final epoch = _gradesEpoch;
    List<CacheRecord<GradeComponent>> records;
    try {
      records = await syncCoordinator.readAllCachedAndHydrate(
        ResourceCatalog.grades,
      );
    } catch (_) {
      return;
    }
    if (epoch != _gradesEpoch) {
      // Invalidated while the disk was read: the result is obsolete, and the
      // invalidation wants a fresh hydration. The flag stays false.
      return;
    }
    // The hydration ran: it must not be repeated for the same session.
    _gradesHydrated = true;
    if (records.isEmpty ||
        _gradesInFlight != null ||
        _gradeSubjects.isNotEmpty) {
      return;
    }
    final loaded = <GradeComponent>[];
    final subjects = <GradeSubjectState>[];
    var allFresh = true;
    for (final record in records) {
      final id = record.scope;
      if (id == null) continue;
      final grade = record.value;
      loaded.add(grade);
      subjects.add(
        GradeSubjectState(
          courseSectionId: id,
          description: grade.description,
          component: grade,
        ),
      );
      if (syncCoordinator.needsRefresh(ResourceCatalog.grades, record)) {
        allFresh = false;
      }
    }
    if (subjects.isEmpty) return;
    grades = List<GradeComponent>.unmodifiable(loaded);
    _gradeSubjects
      ..clear()
      ..addAll(subjects);
    _gradesLoaded = allFresh;
    notifyListeners();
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
    _gradesHydrated = false;
    _gradesHydration = null;
    gradesError = null;
    gradesLoading = false;
    gradesProgress = null;
    _gradesInFlight = null;
    // A cache read that is already running must not publish the freshness of
    // the data this invalidation just discarded.
    syncCoordinator.invalidateResource(ResourceCatalog.grades.id);
    // Every grades operation is invalidated here, so the composite activity
    // must not outlive them: the spinner would otherwise describe an
    // operation that can no longer publish anything.
    syncCoordinator.cancelCompositeActivity(ResourceCatalog.grades.id);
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
    _gradesHydrated = true;
    gradesLoading = true;
    gradesProgress = null;
    gradesError = null;
    appLog('grades: ${force ? 'refresh' : 'ensure'} started');
    final future = _runGradesLoad(
      request: request,
      epoch: epoch,
      priority: force
          ? ClassicOperationPriority.user
          : ClassicOperationPriority.foreground,
    );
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

  /// Runs one grade load as a logical operation on the shared SIGAA WebView.
  ///
  /// The whole batch (2 + N requests) holds the queue permit, so a content
  /// load cannot interleave with it and hand SIGAA a foreign ViewState.
  Future<void> _runGradesLoad({
    required int request,
    required int epoch,
    required ClassicOperationPriority priority,
  }) async {
    // The grades batch is one composite operation over many scoped fetches,
    // so its progress is reported on the unscoped `grades` key. The token
    // keeps overlapping operations apart: the activity returns to idle only
    // when the last one finishes.
    final activityToken = syncCoordinator.beginCompositeActivity(
      ResourceCatalog.grades.id,
    );
    try {
      await _classicQueue.run<void>(
        label: 'grades',
        priority: priority,
        isStale: () => !_isCurrentGradesOp(request, epoch),
        body: (token) =>
            _runGradesLoadBody(token, request: request, epoch: epoch),
      );
    } on ClassicOperationRejected catch (error) {
      appLog('grades: refused (${error.runtimeType})');
      _finishGradesOp(request, epoch);
    } on ClassicOperationUnhealthy {
      appLog('grades: skipped, transport unhealthy');
      _finishGradesOp(request, epoch);
    } finally {
      // Every terminal path ends here: success, failure, exception,
      // cancellation, a refused queue and an unhealthy transport.
      syncCoordinator.endCompositeActivity(
        ResourceCatalog.grades.id,
        activityToken,
      );
    }
  }

  /// The body of a grade load; runs while the queue permit is held.
  Future<void> _runGradesLoadBody(
    ClassicOperationToken token, {
    required int request,
    required int epoch,
  }) async {
    final loaded = <GradeComponent>[];
    final loadedById = <String, GradeComponent>{};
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
          loadedById[courseSectionId] = grade;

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

          // A missing grade-table scaffold is incomplete, not a format error:
          // no cache write happens, and three consecutive incompletes for this
          // subject surface a failed notice.
          if (failure.error is ClassicIncompleteException) {
            syncCoordinator.recordIncomplete(
              spec: ResourceCatalog.grades,
              scope: courseSectionId,
            );
          }

          // If sessionExpired, trigger session recovery
          if (failure.kind == ClassicGradeFailureKind.sessionExpired &&
              !failure.cancelled) {
            appLog(
              'grades: sessionExpired on a subject; requesting recovery',
            );
            _requestDetachedRecovery();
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
        isStale: () => token.isStale,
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
      _requestDetachedRecovery();
    } catch (error) {
      if (!_isCurrentGradesOp(request, epoch)) return;
      gradesError = error;
      _gradesLoaded = false;
      appLog('grades: failed (${error.runtimeType})');
    } finally {
      // Persist successfully loaded grades to cache (only for the current operation).
      if (_isCurrentGradesOp(request, epoch)) {
        for (final entry in loadedById.entries) {
          final id = entry.key;
          final grade = entry.value;
          try {
            if (!_isCurrentGradesOp(request, epoch)) break;
            await syncCoordinator.record(
              spec: ResourceCatalog.grades,
              value: grade,
              scope: id,
              isCurrent: () => _isCurrentGradesOp(request, epoch),
            );
          } catch (_) {
            // Cache failure must never fail the grade load.
          }
        }
      }
      _finishGradesOp(request, epoch);
    }
  }

  /// Releases the grade-load state of the operation that owns [request].
  ///
  /// Runs for the current operation only: a superseded one must not clear
  /// the state of its successor.
  void _finishGradesOp(int request, int epoch) {
    if (request != _gradesRequest || epoch != _gradesEpoch) return;
    _gradesInFlight = null;
    if (_isDisposed) return;
    // Heal any residue from rows created under an earlier key scheme and
    // collapse to one row per courseSectionId. Runs only for the current,
    // non-disposed operation.
    //
    // This operation is finishing, so none of its own retries are in
    // flight anymore: drop their entries first, but keep the entries
    // owned by a single-subject retry that is still running so its
    // spinner and retry attempt survive.
    _gradesRetrying.removeWhere((id) => !_gradeRetryCompleters.containsKey(id));
    // Reconcile against that cleaned set, the authoritative in-flight
    // state at this point, so a finished operation can never leave a
    // stale `retrying` flag behind.
    _reconcileGradeSubjects();
    gradesLoading = false;
    gradesProgress = null;
    notifyListeners();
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
      appLog('retryGradeSubject: no section found; full reload');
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
        final grade = await _classicQueue.run<GradeComponent>(
          label: 'grades-retry',
          priority: ClassicOperationPriority.user,
          isStale: () => !_isCurrentGradesOp(request, epoch),
          body: (token) => api.gradeComponentFor(
            targetSection!,
            retryPolicy: const ClassicGradeRetryPolicy(),
            isStale: () => token.isStale,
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
          ),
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

        // Persist the successful retry: without this a recovered subject would
        // disappear from the cache until the next full batch refresh.
        await syncCoordinator.record(
          spec: ResourceCatalog.grades,
          value: grade,
          scope: courseSectionId,
          isCurrent: () => _isCurrentGradesOp(request, epoch),
        );

        notifyListeners();
      } on ClassicOperationRejected catch (error) {
        // The session is transitioning: the retry is dropped, not failed.
        appLog('retryGradeSubject: refused (${error.runtimeType})');
      } on ClassicOperationUnhealthy {
        appLog('retryGradeSubject: skipped, transport unhealthy');
      } catch (error) {
        if (!_isCurrentGradesOp(request, epoch)) return;

        final kind = classifyClassicGradeFailure(error);
        // A missing grade-table scaffold is incomplete: the previous cached
        // grade is kept and this subject's streak is counted here. The retry
        // performed its own read, so this is a new result — not a duplicate of
        // the batch that failed earlier.
        if (error is ClassicIncompleteException) {
          syncCoordinator.recordIncomplete(
            spec: ResourceCatalog.grades,
            scope: courseSectionId,
          );
        }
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
            'retryGradeSubject: sessionExpired on a subject; requesting recovery',
          );
          _requestDetachedRecovery();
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
    final account = _account;
    if (account != null) {
      // The binding and the tokens share one record, so a token refresh is a
      // single atomic write (plan §4.1).
      final updated = account.copyWith(
        accessToken: s.accessToken,
        refreshToken: s.refreshToken,
        expiresAt: s.expiresAt,
      );
      try {
        await _accountStore.save(updated);
        _account = updated;
      } catch (e) {
        appLog('account: session save failed (${e.runtimeType})');
      }
      return;
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _kToken,
      '${s.accessToken}|${s.refreshToken}|${s.expiresAt.millisecondsSinceEpoch}',
    );
  }

  /// Binds the signed-in account to its cache directory.
  ///
  /// The key comes from the login name alone; the student id is only a
  /// verification witness. A previous account's directory is purged before the
  /// new binding is written, so no data can outlive its owner.
  ///
  /// Never throws; returns whether the canonical binding is now usable. A
  /// `false` result means the caller must fail closed: the session has no
  /// trustworthy identity, so it must not be persisted through the legacy
  /// record or attributed to a previous account's canonical record.
  Future<bool> _bindAccount(String username) async {
    // The login name and the student id are personal data and are never
    // logged (plan §10.1).
    appLog(
      '_bindAccount start: usernamePresent=${username.trim().isNotEmpty}, '
      'bound=${_account != null}',
    );
    final session = _session;
    if (session == null) return false;
    try {
      if (!await _loadPendingPurges()) {
        throw StateError('Pending cache purge list is unavailable');
      }
      final previous = await _accountStore.read();
      final key = await _accountStore.accountKeyFor(username);
      if (previous != null && previous.accountKey != key) {
        // Recovery belongs to the previous account and must not reactivate
        // its portal session after this switch begins.
        _sessionEpoch++;
        _classicRecovery.cancel();
        _recoveryEpisodeBudget = 0;
        // The portal session and its short-lived response cache belong to the
        // previous account. The controller gates access until explicit relink.
        await _clearClassicSession();
        classicContent.invalidateAll();
        _account = null;
        await syncCoordinator.reset();
        classicLinked = false;
        classicPhotoUrl = null;
        _needsRelinkSeen = false;
        try {
          await _classicCredentials.clear();
          final prefs = await SharedPreferences.getInstance();
          await prefs.remove(_kClassicLinked);
          await prefs.remove(_kClassicPhoto);
        } catch (e) {
          appLog('account: prior portal credentials could not be cleared (${e.runtimeType})');
        }
        // Purge only after the portal transition has been attempted. A failed
        // purge remains quarantined; a failed marker write aborts this bind.
        await _purgeAccountCache(previous.accountKey);
      }
      if (_pendingPurges.contains(key)) {
        // This account's own directory still holds the records of a session
        // that is gone. They are deleted before the cache is used again; if
        // the deletion fails, the cache of this account stays unreachable.
        await _purgeAccountCache(key);
      }
      final int? studentId;
      if (previous != null && previous.accountKey == key) {
        studentId = previous.studentId;
      } else {
        studentId = null;
      }
      final account = await _accountStore.bind(
        username: username,
        accessToken: session.accessToken,
        refreshToken: session.refreshToken,
        expiresAt: session.expiresAt,
        studentId: studentId,
      );
      _account = account;
      // The legacy record is removed once the canonical one exists, so the two
      // can never diverge.
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.remove(_kToken);
      } catch (e) {
        appLog('account: legacy record removal failed (${e.runtimeType})');
      }
      return true;
    } catch (e) {
      appLog('account: bind failed (${e.runtimeType})');
      // A failed transition must stay unbound. Neither the previous account
      // identity nor the legacy token fallback may receive these credentials.
      _account = null;
      return false;
    }
  }

  /// Makes sure an account is bound, then verifies the binding's witness.
  ///
  /// With no binding yet, the provider profile's login name creates one (it is
  /// the same matrícula the user typed). With a binding, the student id is
  /// checked against the stored witness.
  ///
  /// Returns whether a usable canonical binding exists afterwards. A `false`
  /// result means the caller must not persist the session.
  Future<bool> _ensureAccountBinding(int studentId) async {
    // The student id is personal data and is never logged (plan §10.1).
    appLog(
      '_ensureAccountBinding: bound=${_account != null}, '
      'studentIdPresent=${studentId > 0}',
    );
    if (_account == null) {
      final username = userProfile?.username;
      if (username == null || username.trim().isEmpty) return false;
      return _bindAccount(username);
    }
    await _verifyAccountBinding(studentId);
    return true;
  }

  /// Confirms that the binding still describes the account the API returns.
  ///
  /// The student id is a witness, not an identity source: a mismatch means the
  /// binding is stale, so the old data is purged and the witness is rewritten.
  Future<void> _verifyAccountBinding(int studentId) async {
    final account = _account;
    if (account == null) return;
    if (account.studentId == studentId) return;
    if (account.studentId != null) {
      appLog('account_binding_mismatch');
      final purged = await _purgeAccountCache(account.accountKey);
      if (!purged) {
        // The witness is not rewritten: the mismatch stays visible, so the
        // next verification retries the deletion instead of accepting records
        // that may belong to another student.
        return;
      }
    }
    try {
      final updated = account.copyWith(studentId: studentId);
      await _accountStore.save(updated);
      _account = updated;
    } catch (e) {
      appLog('account: witness save failed (${e.runtimeType})');
    }
  }

  void _fail(AuthFailure kind, String technicalDetail) {
    status = AppStatus.error;
    failure = kind;
    detail = technicalDetail;
    notifyListeners();
  }

  /// Loads the account keys whose cache directory still has to be deleted.
  Future<bool> _loadPendingPurges() async {
    try {
      final pending = await _accountStore.pendingPurges();
      _pendingPurges.addAll(pending);
      _pendingPurgeListUnavailable = false;
      return true;
    } catch (e) {
      _pendingPurgeListUnavailable = true;
      appLog(
        'account: could not read the pending purge list (${e.runtimeType})',
      );
      return false;
    }
  }

  /// Deletes the cache directory of [accountKey].
  ///
  /// Returns true when the directory is gone and the durable obligation has
  /// been retired. A failure keeps the obligation alive: the key is remembered
  /// as pending, the cache of that account stays unreachable, and the deletion
  /// is retried at the next login, restore or logout. The records are never
  /// handed to a different owner in the meantime.
  Future<bool> _purgeAccountCache(String accountKey) async {
    try {
      await _cacheStore.purgeAccount(accountKey);
    } catch (e) {
      appLog('account: cache purge failed (${e.runtimeType})');
      final marked = await _markPurgePending(accountKey);
      if (!marked) {
        // Do not let the caller clear or replace the durable account binding:
        // without a persisted obligation, a restart could reuse these files.
        throw StateError('Could not durably quarantine the account cache');
      }
      return false;
    }
    return _clearPurgePending(accountKey);
  }

  /// Records that [accountKey]'s directory still has to be deleted.
  Future<bool> _markPurgePending(String accountKey) async {
    _pendingPurges.add(accountKey);
    try {
      await _accountStore.markPurgePending(accountKey);
      return true;
    } catch (e) {
      appLog('account: could not record the pending purge (${e.runtimeType})');
      return false;
    }
  }

  /// Forgets the pending deletion of [accountKey].
  ///
  /// The in-memory quarantine is retired only after the durable marker is
  /// gone. If the clear fails, keeping the key pending prevents this session
  /// from writing new cache under the same account key: a stale marker would
  /// otherwise delete that successor data at the next restart.
  Future<bool> _clearPurgePending(String accountKey) async {
    try {
      await _accountStore.clearPurgePending(accountKey);
    } catch (e) {
      appLog('account: could not clear the pending purge (${e.runtimeType})');
      return false;
    }
    _pendingPurges.remove(accountKey);
    return true;
  }

  /// Retries the deletions that could not complete earlier.
  ///
  /// Runs before the cache is used, so a directory that survived a failed
  /// purge is removed instead of being served.
  Future<void> _retryPendingPurges() async {
    if (_pendingPurges.isEmpty) return;
    for (final key in _pendingPurges.toList()) {
      await _purgeAccountCache(key);
    }
  }

  /// Drops the portal session that belongs to the previous account.
  ///
  /// The portal does not expose the principal it is serving: the app has no
  /// identifier for the WebView session, so it cannot prove that the session
  /// belongs to the account that is signing in. The only fail-closed action
  /// is to drop the session itself, so a later link starts from a clean
  /// portal instead of reusing the cookies of the previous account.
  ///
  /// Never throws: a cookie failure must not fail the login.
  Future<void> _clearClassicSession() async {
    try {
      final cleared = await classicData.clearPortalCookies();
      if (!cleared) {
        appLog('account: portal cleanup failed; session remains untrusted');
      }
    } catch (e) {
      appLog('account: could not clear the portal session (${e.runtimeType})');
    }
  }

  Future<void> logout() async {
    // 1. Cancel any pending recovery so a late completion cannot publish
    //    ready or write grades, and invalidate the grade operations so an
    //    in-flight load cannot publish anything from here on.
    _sessionEpoch++;
    _classicRecovery.cancel();
    _recoveryEpisodeBudget = 0;
    _failedSubjectSections.clear();
    // Invalidate the running operations before the fence: a completion that
    // arrives during the drain must not publish anything.
    _invalidateGrades(clearGrades: true);
    classicContent.invalidateAll();

    // 2. Reject new logical operations and ask the running one to stop.
    // 3. Wait for the queue to drain.
    // 4. Wait for the issued WebView calls to settle.
    // 5. A timeout means the transport cannot be trusted: it is detached and
    //    poisoned (the fence does that).
    final fence = await _classicFence.fence(
      drainTimeout: _fenceDrainTimeout,
      idleTimeout: _fenceIdleTimeout,
    );
    if (fence == ClassicFenceOutcome.poisoned) {
      appLog('logout: transport poisoned; session data discarded');
    }

    try {
      final prefs = await SharedPreferences.getInstance();
      // 6. Purge first, then drop the binding: cached data must never outlive
      //    the record that owns it (plan §4.2). This happens only after the
      //    fence is established.
      final account = _account;
      await syncCoordinator.reset();
      if (account != null) {
        // Do not remove the durable owner record until either the cache is
        // gone or its pending deletion is durably recorded. If recording
        // fails, logout aborts with the old binding intact so restart cannot
        // expose these records under a later account.
        await _purgeAccountCache(account.accountKey);
      }
      _account = null;
      try {
        await _accountStore.clear();
      } catch (e) {
        appLog('logout: account record clear failed (${e.runtimeType})');
      }
      _account = null;
      // Sync operations from the signed-out account have drained before purge.
      // Reset startup hydration flags.
      _startupHydrated = false;
      _startupEnrollmentsKnown = false;
      _startupScheduleKnown = false;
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
      _gradeSubjects.clear();
      _needsRelinkSeen = false;
      classicLinked = false;
      classicPhotoUrl = null;
      // The poisoned transport was already detached by the fence; a healthy
      // one is detached here, after the cache was purged.
      if (fence == ClassicFenceOutcome.clean) {
        try {
          await classicData.clearSession();
        } catch (e) {
          appLog(
            'logout: could not clear the classic session (${e.runtimeType})',
          );
        }
      }
      homeTabIndex = 0;
      // 7. Publish the logged-out state.
      status = AppStatus.loggedOut;
      detail = '';
      failure = null;
      notifyListeners();
      unawaited(clearTodayWidget());
      unawaited(synchronizeTodayWidgetBackgroundRefresh());
    } finally {
      // A failed logout leaves the account bound. The queue must accept
      // operations again for that still-authenticated session; a poisoned
      // transport stays fenced until a fresh attach replaces it.
      _classicQueue.resume();
    }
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

import 'dart:async';
import 'dart:io';

import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:spigaa/app/theme.dart';
import 'package:spigaa/core/contracts/classic_source.dart';
import 'package:spigaa/core/contracts/classic_status.dart';
import 'package:spigaa/core/contracts/grade_recovery.dart';
import 'package:spigaa/core/models/grade_subjects.dart';
import 'package:spigaa/data/cache/academic_cache.dart';
import 'package:spigaa/data/cache/classic_cache_backup_exclusion.dart';
import 'package:spigaa/data/classic/classic.dart';
import 'package:spigaa/data/services.dart';
import 'package:spigaa/data/session_record_store.dart';
import 'package:spigaa/domain/grade_identity.dart';
import 'package:spigaa/domain/grade_provisional.dart';
import 'package:spigaa/domain/grade_scrape_priority.dart';
import 'package:spigaa/integration/classic/classic_content_controller.dart';
import 'package:spigaa/integration/classic/classic_data_controller.dart';
import 'package:spigaa/integration/classic/classic_session_recovery.dart';
import 'package:spigaa/integration/launcher/today_widget_sync.dart';
import 'package:spigaa/models.dart';
import 'package:spigaa/state/classic_credentials.dart';
import 'package:spigaa/state/service_health_controller.dart';
import 'package:spigaa/state/session_reauth.dart';
import 'package:spigaa/state/ui/ui_state.dart';
import 'package:spigaa/state/update_controller.dart';

export 'package:spigaa/data/session_record_store.dart' show classicPendingCacheDeletionsKey;

enum AppStatus {
  restoring,
  restoreError,
  loggedOut,
  loading,
  refreshing,
  ready,
  error,
  logoutCleanupFailed,
}

enum WidgetCleanupStatus { idle, pending, failed }

enum CredentialCleanupStatus { idle, pending, failed }

enum _LogoutOutcome {
  completed,
  sessionChanged,
  sessionRemovalFailed,
  credentialRemovalFailed,
}

/// Result of the automatic SIGAA background authorization write.
class _AutoAuthorizeOutcome {
  const _AutoAuthorizeOutcome._(this.kind, {this.photo, this.linked = false});

  static const skipped = _AutoAuthorizeOutcome._(_AutoAuthorizeKind.skipped);
  static const failed = _AutoAuthorizeOutcome._(_AutoAuthorizeKind.failed);
  static const unchanged = _AutoAuthorizeOutcome._(_AutoAuthorizeKind.unchanged);

  factory _AutoAuthorizeOutcome.changed({
    String? photo,
    required bool linked,
  }) => _AutoAuthorizeOutcome._(
    _AutoAuthorizeKind.changed,
    photo: photo,
    linked: linked,
  );

  final _AutoAuthorizeKind kind;
  final String? photo;
  final bool linked;

  bool get isChanged => kind == _AutoAuthorizeKind.changed;
}

enum _AutoAuthorizeKind { skipped, failed, unchanged, changed }

/// Internal cache sink that forwards classic content to the persistent cache.
/// Only called from [ClassicContentController] when [cacheSink] is provided.
class _ClassicContentCacheSink implements ClassicContentCacheSink {
  _ClassicContentCacheSink(this._appState);

  final AppState _appState;

  @override
  void recordCourses(List<CourseSection> courses) {
    unawaited(_appState._recordCoursesToCache(courses));
  }

  @override
  void recordNews(List<PortalNews> items) {
    unawaited(_appState._recordNewsToCache(items));
  }

  @override
  void recordActivities(List<Activity> items) {
    unawaited(_appState._recordActivitiesToCache(items));
  }

  @override
  void recordAcademicSummary(AcademicSummary summary) {
    unawaited(_appState._recordAcademicSummaryToCache(summary));
  }

  @override
  void recordAttendance(List<SubjectAttendance> items) {
    unawaited(_appState._recordAttendanceToCache(items));
  }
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
    ServiceHealthController? serviceHealthOverride,
    ClassicAcademicCache? classicCache,
    ClassicAcademicSyncService? classicSync,
  }) : _client = client ?? http.Client(),
       classicData = classicDataOverride ?? ClassicDataController(),
       _classicCredentials = classicCredentials ?? ClassicCredentialsStore(),
       updateController = updateController ?? UpdateController(),
       ui = UIState() {
    _classicCache = classicCache;
    _classicSync = classicSync;
    serviceHealth = serviceHealthOverride ?? ServiceHealthController(client: _client);
    serviceHealth.addListener(notifyListeners);
    _auth = auth ?? AuthService(client: _client);
    classicContent =
        classicContentOverride ??
        ClassicContentController(
          source: classicSource,
          apiFactory: (source) => ClassicApi(
            source,
            healthObserverProvider: _scopedHealthObserver,
          ),
          cacheSink: _ClassicContentCacheSink(this),
        );
    classicData.addListener(classicDataStateChanged);
    this.updateController.addListener(notifyListeners);
    ui.addListener(notifyListeners);
    _initRecovery();
  }

  /// Persistent classic academic cache and sync service.
  /// Initialized lazily when first needed (restore/login).
  ClassicAcademicCache? _classicCache;
  ClassicAcademicSyncService? _classicSync;
  Future<void>? _classicCacheInitInFlight;
  bool _classicCacheRefreshInFlight = false;

  /// Scope of the account whose classic cache deletion is still owed, kept
  /// across logout retries so a cleared credential store cannot lose it. The
  /// durable ledger ([classicPendingCacheDeletionsKey]) is authoritative;
  /// this is the in-process handoff for the signed-out account.
  String? _pendingClassicCacheDeletionScope;
  String? _classicCacheScope;

  ClassicCacheStatus _classicCacheStatus = const ClassicCacheStatus(
    phase: ClassicSyncPhase.idle,
    hasCachedData: false,
    stale: true,
  );

  ClassicSyncProgress? _classicSyncProgress;

  bool _viewingCachedData = false;

  /// Whether the user chose to view saved classic data after a transient
  /// restore failure instead of waiting for the network.
  bool get viewingCachedData => _viewingCachedData;

  /// Whether saved classic academic data is hydrated and can be viewed while
  /// the session restore is temporarily failing.
  bool get hasCachedClassicData => classicLinked && _classicCacheStatus.hasCachedData;

  /// Opens the cached-data view from the restore failure screen. Does nothing
  /// unless cached data is actually available for this linked account.
  void viewCachedClassicData() {
    if (!hasCachedClassicData || _viewingCachedData) return;
    _viewingCachedData = true;
    notifyListeners();
  }

  /// User-visible state of the persistent classic cache.
  ClassicCacheStatus get classicCacheStatus => _classicCacheStatus;

  /// Latest typed progress stage of the active classic cache refresh, shared
  /// with the Android foreground notification formatter.
  ClassicSyncProgress? get classicSyncProgress => _classicSyncProgress;

  void _setClassicCacheStatus(ClassicCacheStatus status) {
    _classicCacheStatus = status;
    if (!_isDisposed) notifyListeners();
  }

  void _setClassicSyncProgress(ClassicSyncProgress? progress) {
    if (_classicSyncProgress == progress) return;
    _classicSyncProgress = progress;
    if (!_isDisposed) notifyListeners();
  }

  /// Ensures the cache and sync service are initialized.
  Future<void> _ensureClassicCacheInitialized() async {
    if (_classicCache != null && _classicSync != null) return;
    final inFlight = _classicCacheInitInFlight;
    if (inFlight != null) {
      await inFlight;
      return;
    }
    final completer = Completer<void>();
    _classicCacheInitInFlight = completer.future;
    try {
      if (_classicCache == null) {
        final supportDir = await getApplicationSupportDirectory();
        final cacheDir = Directory('${supportDir.path}/spigaa_classic_cache/v1');
        _classicCache = ClassicAcademicCache(
          rootDirectory: cacheDir,
          excludePathsFromBackup: classicCacheBackupExcluder(),
        );
      }
      _classicSync ??= ClassicAcademicSyncService(cache: _classicCache!);
    } catch (e) {
      appLog('cache: initialization failed (${e.runtimeType})');
    } finally {
      if (!completer.isCompleted) completer.complete();
      if (identical(_classicCacheInitInFlight, completer.future)) {
        _classicCacheInitInFlight = null;
      }
    }
  }

  /// Resolves the classic cache scope for the current account, preserving
  /// whether the credential read itself failed. A failed read is not the same
  /// as a genuinely missing owner: callers that delete outstanding scopes must
  /// defer instead of treating null as permission to drain everything.
  Future<({String? scope, bool credentialsReadFailed})> _resolveClassicCacheScope() async {
    if (!classicLinked || _classicCache == null || _classicSync == null) {
      return (scope: null, credentialsReadFailed: false);
    }
    try {
      final credentials = await _classicCredentials.read();
      if (credentials == null) {
        return (scope: null, credentialsReadFailed: false);
      }
      final scope = classicCacheAccountScope(credentials.username);
      _classicCacheScope = scope;
      return (scope: scope, credentialsReadFailed: false);
    } catch (e) {
      appLog('cache: credentials unavailable (${e.runtimeType})');
      return (scope: null, credentialsReadFailed: true);
    }
  }

  /// Gets the classic cache scope for the current account.
  /// Returns null if not linked, cache unavailable, credentials missing, or
  /// credentials unreadable.
  Future<String?> _getClassicCacheScope() async => (await _resolveClassicCacheScope()).scope;

  Future<void> _recordCacheSafely(
    String label,
    Future<void> Function() operation,
  ) async {
    try {
      await operation();
    } catch (e) {
      appLog('cache: $label failed (${e.runtimeType})');
    }
  }

  /// Records course sections to the persistent cache.
  Future<void> _recordCoursesToCache(List<CourseSection> courses) async {
    final epoch = _sessionEpoch;
    await _recordCacheSafely('record courses', () async {
      final scope = await _getClassicCacheScope();
      if (scope == null || _classicSync == null) return;
      if (epoch != _sessionEpoch || !classicLinked) return;
      bool isCurrent() => epoch == _sessionEpoch && classicLinked && !_isDisposed;
      final result = await _classicSync!.recordCourseSections(
        scope,
        courses,
        isCurrent: isCurrent,
      );
      if (isCurrent()) {
        _updateClassicStatusFromSnapshot(result.snapshot, refreshing: _classicCacheRefreshInFlight);
      }
    });
  }

  /// Records portal news to the persistent cache.
  Future<void> _recordNewsToCache(List<PortalNews> items) async {
    final epoch = _sessionEpoch;
    await _recordCacheSafely('record news', () async {
      final scope = await _getClassicCacheScope();
      if (scope == null || _classicSync == null) return;
      if (epoch != _sessionEpoch || !classicLinked) return;
      bool isCurrent() => epoch == _sessionEpoch && classicLinked && !_isDisposed;
      final result = await _classicSync!.recordResource<List<PortalNews>>(
        scope,
        resource: ClassicCacheResource.portalNews,
        fetch: () async => items,
        encode: (items) => {
          'items': [for (final item in items) encodePortalNews(item)],
        },
        itemCount: (items) => items.length,
        isCurrent: isCurrent,
      );
      if (isCurrent()) {
        _updateClassicStatusFromSnapshot(result.snapshot, refreshing: _classicCacheRefreshInFlight);
      }
    });
  }

  /// Records activities to the persistent cache.
  Future<void> _recordActivitiesToCache(List<Activity> items) async {
    final epoch = _sessionEpoch;
    await _recordCacheSafely('record activities', () async {
      final scope = await _getClassicCacheScope();
      if (scope == null || _classicSync == null) return;
      if (epoch != _sessionEpoch || !classicLinked) return;
      bool isCurrent() => epoch == _sessionEpoch && classicLinked && !_isDisposed;
      final result = await _classicSync!.recordResource<List<Activity>>(
        scope,
        resource: ClassicCacheResource.activities,
        fetch: () async => items,
        encode: (items) => {
          'items': [for (final item in items) encodeActivity(item)],
        },
        itemCount: (items) => items.length,
        isCurrent: isCurrent,
      );
      if (isCurrent()) {
        _updateClassicStatusFromSnapshot(result.snapshot, refreshing: _classicCacheRefreshInFlight);
      }
    });
  }

  /// Records academic summary to the persistent cache.
  Future<void> _recordAcademicSummaryToCache(AcademicSummary summary) async {
    final epoch = _sessionEpoch;
    await _recordCacheSafely('record academic summary', () async {
      final scope = await _getClassicCacheScope();
      if (scope == null || _classicSync == null) return;
      if (epoch != _sessionEpoch || !classicLinked) return;
      bool isCurrent() => epoch == _sessionEpoch && classicLinked && !_isDisposed;
      final result = await _classicSync!.recordResource<AcademicSummary>(
        scope,
        resource: ClassicCacheResource.academicSummary,
        fetch: () async => summary,
        encode: encodeAcademicSummary,
        itemCount: (value) => value.indices.length,
        isCurrent: isCurrent,
      );
      if (isCurrent()) {
        _updateClassicStatusFromSnapshot(result.snapshot, refreshing: _classicCacheRefreshInFlight);
      }
    });
  }

  /// Records attendance to the persistent cache.
  Future<void> _recordAttendanceToCache(List<SubjectAttendance> items) async {
    final epoch = _sessionEpoch;
    await _recordCacheSafely('record attendance', () async {
      final scope = await _getClassicCacheScope();
      if (scope == null || _classicSync == null) return;
      if (epoch != _sessionEpoch || !classicLinked) return;
      bool isCurrent() => epoch == _sessionEpoch && classicLinked && !_isDisposed;
      for (final attendance in items) {
        if (attendance.absences == null) continue;
        if (!isCurrent()) return;
        await _classicSync!.recordResource<AbsenceList>(
          scope,
          resource: ClassicCacheResource.attendance,
          courseSectionId: attendance.courseSection.courseSectionId,
          fetch: () async => attendance.absences!,
          encode: encodeAbsenceList,
          itemCount: (value) => value.list.length,
          isCurrent: isCurrent,
        );
      }
      if (isCurrent()) {
        final snapshot = await _classicCache!.read(scope);
        if (isCurrent()) {
          _updateClassicStatusFromSnapshot(snapshot, refreshing: _classicCacheRefreshInFlight);
        }
      }
    });
  }

  /// Decodes cached attendance rows, resolving each row's `courseSectionId`
  /// against the cached sections so the UI can show the actual subject name.
  /// When no section is cached for an id, the id itself is the identifiable
  /// fallback name.
  List<SubjectAttendance> _decodeAttendanceFromSnapshot(
    ClassicCacheSnapshot snapshot,
    List<CourseSection>? sections,
  ) {
    const prefix = 'attendance:';
    final sectionsById = {
      for (final section in sections ?? const <CourseSection>[]) section.courseSectionId: section,
    };
    final attendance = <SubjectAttendance>[];
    for (final entry in snapshot.entries.values) {
      if (!entry.resourceKey.startsWith(prefix)) continue;
      final absences = decodeAbsenceList(entry.data);
      if (absences == null) continue;
      final courseSectionId = entry.courseSectionId ?? entry.resourceKey.substring(prefix.length);
      attendance.add(
        SubjectAttendance(
          courseSection:
              sectionsById[courseSectionId] ??
              CourseSection(
                courseSectionId: courseSectionId,
                name: courseSectionId,
              ),
          absences: absences,
        ),
      );
    }
    return attendance;
  }

  /// Hydrates the classic content controller from the persistent cache.
  Future<void> _hydrateClassicContentFromCache() async {
    // Capture the epoch BEFORE resolving the scope: a session switch while
    // the scope lookup awaits must not publish the previous account's data
    // into the new session.
    final epoch = _sessionEpoch;
    final scope = await _getClassicCacheScope();
    if (scope == null || _classicSync == null || _classicCache == null) return;
    try {
      final snapshot = await _classicCache!.read(scope);
      if (epoch != _sessionEpoch || !classicLinked || _isDisposed) return;
      _setClassicCacheStatus(_classicSync!.statusFromSnapshot(snapshot));
      _hydrateContentFromSnapshot(snapshot);
      _hydrateGradesFromSnapshot(snapshot);
    } catch (e) {
      appLog('cache: hydration failed (${e.runtimeType})');
    }
  }

  void _hydrateContentFromSnapshot(ClassicCacheSnapshot snapshot) {
    final courses = decodeList<CourseSection>(
      snapshot.dataFor(ClassicCacheResource.courseSections.name)?['sections'],
      decodeCourseSection,
    );
    final news = decodeList<PortalNews>(
      snapshot.dataFor(ClassicCacheResource.portalNews.name)?['items'],
      decodePortalNews,
    );
    final activities = decodeList<Activity>(
      snapshot.dataFor(ClassicCacheResource.activities.name)?['items'],
      decodeActivity,
    );
    final academicSummary = decodeAcademicSummary(
      snapshot.dataFor(ClassicCacheResource.academicSummary.name),
    );
    final attendance = _decodeAttendanceFromSnapshot(snapshot, courses);
    classicContent.hydrateFromCache(
      courses: courses,
      news: news,
      activities: activities,
      academicSummary: academicSummary,
      attendance: attendance.isEmpty ? null : attendance,
    );
  }

  void _hydrateGradesFromSnapshot(ClassicCacheSnapshot snapshot) {
    if (_gradesInFlight != null || _gradesLoaded || _gradeSubjects.isNotEmpty) {
      // A live load owns the rows: merge the cache into unresolved subjects
      // instead of dropping the cached grades, so they remain available if
      // the live load fails.
      _mergeGradesFromSnapshot(snapshot);
      return;
    }
    final cached = decodeGradeEntries(
      snapshot.dataFor(ClassicCacheResource.grades.name),
    );
    if (cached.isEmpty) return;
    var added = false;
    for (final entry in cached.values) {
      if (entry.status != GradeEntryStatus.complete) continue;
      final component = decodeGradeComponent(entry.componentJson);
      if (component == null) continue;
      _gradeSubjects.add(
        GradeSubjectState(
          courseSectionId: entry.courseSectionId,
          description: entry.description,
          component: component,
          source: GradeSource.sigaaClassic,
        ),
      );
      added = true;
    }
    if (!added) return;
    _syncGradesFromSubjects();
    notifyListeners();
  }

  /// Merges cached grade components into the current subject rows without
  /// destroying live state: existing components, errors and provenance are
  /// preserved; only rows with no component are filled from the cache, and
  /// unknown cached subjects are appended.
  void _mergeGradesFromSnapshot(ClassicCacheSnapshot snapshot) {
    final cached = decodeGradeEntries(
      snapshot.dataFor(ClassicCacheResource.grades.name),
    );
    if (cached.isEmpty) return;
    var changed = false;
    for (final entry in cached.values) {
      if (entry.status != GradeEntryStatus.complete) continue;
      final component = decodeGradeComponent(entry.componentJson);
      if (component == null) continue;
      final existing = _gradeSubjectFor(entry.courseSectionId);
      if (existing != null) {
        if (existing.component != null) continue;
        _updateSubjectState(
          entry.courseSectionId,
          component: component,
          source: GradeSource.sigaaClassic,
          description: entry.description,
        );
      } else {
        _gradeSubjects.add(
          GradeSubjectState(
            courseSectionId: entry.courseSectionId,
            description: entry.description,
            component: component,
            source: GradeSource.sigaaClassic,
          ),
        );
      }
      changed = true;
    }
    if (!changed) return;
    _syncGradesFromSubjects();
    notifyListeners();
  }

  /// Publishes grades from a manual-refresh snapshot: the refreshed scrape is
  /// authoritative for every subject it validated, so rows update in place
  /// (clearing stale errors) instead of relying on seed-only hydration.
  /// Guarded by the caller's session-currentness check. When
  /// [onlyValidatedSubjectIds] is supplied (even as an empty set), only
  /// subjects this run actually scraped are published — cached subjects the
  /// run never re-fetched keep their live values and errors. A null filter
  /// means no validated-only restriction was requested.
  void _publishRefreshedGradesFromSnapshot(
    ClassicCacheSnapshot snapshot, {
    Set<String>? onlyValidatedSubjectIds,
  }) {
    final cached = decodeGradeEntries(
      snapshot.dataFor(ClassicCacheResource.grades.name),
    );
    if (cached.isEmpty) return;
    var changed = false;
    for (final entry in cached.values) {
      if (onlyValidatedSubjectIds != null &&
          !onlyValidatedSubjectIds.contains(entry.courseSectionId)) {
        continue;
      }
      if (entry.status != GradeEntryStatus.complete) continue;
      final component = decodeGradeComponent(entry.componentJson);
      if (component == null) continue;
      _updateSubjectState(
        entry.courseSectionId,
        component: component,
        error: null,
        source: GradeSource.sigaaClassic,
        retrying: false,
        retryAttempt: 0,
        description: entry.description,
      );
      changed = true;
    }
    if (!changed) return;
    _syncGradesFromSubjects();
    notifyListeners();
  }

  /// Test seam for the validated-only publication filter.
  @visibleForTesting
  void publishRefreshedGradesForTest(
    ClassicCacheSnapshot snapshot, {
    Set<String>? onlyValidatedSubjectIds,
  }) {
    _publishRefreshedGradesFromSnapshot(
      snapshot,
      onlyValidatedSubjectIds: onlyValidatedSubjectIds,
    );
  }

  /// Initializes and hydrates cached classic data after a session becomes
  /// ready. Also rebinding the durable deletion ledger to the active account,
  /// recovers abandoned refresh leases, and starts stale-while-revalidate for
  /// grades once.
  Future<void> _restoreClassicCacheForSession({required int epoch}) async {
    await _ensureClassicCacheInitialized();
    if (epoch != _sessionEpoch || !classicLinked || _isDisposed) return;
    // The active account's cached data is legitimately retained again: drop
    // its deletion obligation, then delete every other outstanding scope.
    // This runs independently of the in-memory scope and of foreground
    // hydration state, so obligations recorded before a process death are
    // still honored here.
    final scopeResolution = await _resolveClassicCacheScope();
    if (epoch != _sessionEpoch || !classicLinked || _isDisposed) return;
    final activeScope = scopeResolution.scope;
    if (scopeResolution.credentialsReadFailed) {
      // Without a readable owner we cannot tell whether an outstanding ledger
      // scope is the active offline account. Defer the drain so a transient
      // credential read failure can never delete the cache being viewed.
      appLog('cache: pending deletions deferred (credentials unavailable)');
    } else {
      if (activeScope != null) await _removePendingCacheDeletionScope(activeScope);
      await _drainPendingCacheDeletions(exclude: activeScope);
    }
    if (epoch != _sessionEpoch || !classicLinked || _isDisposed) return;
    // Recover a grades refresh marker abandoned by a dead process; a live
    // refresh's fresh lease is never touched.
    if (activeScope != null && _classicSync != null) {
      try {
        await _classicSync!.recoverAbandonedGradesRefresh(activeScope);
      } catch (e) {
        appLog('cache: refresh lease recovery failed (${e.runtimeType})');
      }
    }
    await _hydrateClassicContentFromCache();
    if (epoch != _sessionEpoch || !classicLinked || _isDisposed) return;
    // Stale-while-revalidate keys off grade-specific freshness: the last
    // complete grade pass, not the account-level last sync (a recent news or
    // activities refresh must not mask a stale grade pass).
    if (_classicCacheStatus.gradesStale &&
        classicLinked &&
        (classicSourceOverride != null || classicData.ready)) {
      unawaited(ensureGradesLoaded());
    }
  }

  void _updateClassicStatusFromSnapshot(
    ClassicCacheSnapshot snapshot, {
    bool refreshing = false,
  }) {
    if (_classicSync == null) return;
    _setClassicCacheStatus(
      _classicSync!.statusFromSnapshot(snapshot, refreshing: refreshing),
    );
  }

  /// Begins a cached grades refresh pass, returning the scope and unique pass
  /// identity that owns its running marker.
  Future<({String scope, String passId})?> _beginCachedGradesRefresh({
    required bool Function() isCurrent,
  }) async {
    try {
      final scope = await _getClassicCacheScope();
      if (scope == null || _classicSync == null) return null;
      if (!isCurrent()) return null;
      final passId = _classicSync!.createGradesRefreshPassId();
      await _classicSync!.markGradesRefreshStarted(
        scope,
        passId: passId,
        isCurrent: isCurrent,
      );
      if (!isCurrent()) {
        // Marking may have landed just before cancellation: release only this
        // pass's own ownership instead of leaking its marker until expiry.
        await _classicSync!.finishGradesRefresh(
          scope,
          passId: passId,
          succeededAll: false,
          stale: true,
        );
        return null;
      }
      _setClassicCacheStatus(
        _classicCacheStatus.copyWith(
          phase: ClassicSyncPhase.refreshing,
          refreshRunning: true,
        ),
      );
      return (scope: scope, passId: passId);
    } catch (e) {
      appLog('cache: mark grades refresh failed (${e.runtimeType})');
      return null;
    }
  }

  Future<void> _finishCachedGradesRefresh(
    ({String scope, String passId})? pass, {
    required int sessionEpoch,
    required bool succeededAll,
    required bool anySucceeded,
    required Set<String>? currentSectionIds,
    String? errorKind,
    bool authRequired = false,
    required bool Function() isCurrent,
  }) async {
    if (pass == null || _classicSync == null) return;
    try {
      final result = await _classicSync!.finishGradesRefresh(
        pass.scope,
        passId: pass.passId,
        succeededAll: succeededAll,
        anySucceeded: anySucceeded,
        currentSectionIds: currentSectionIds,
        errorKind: errorKind,
        authRequired: authRequired,
        isCurrent: isCurrent,
      );
      if (sessionEpoch != _sessionEpoch ||
          !classicLinked ||
          _isDisposed ||
          pass.scope != _classicCacheScope) {
        return;
      }
      final status = _classicSync!.statusFromSnapshot(
        result.snapshot,
        refreshing: _classicCacheRefreshInFlight,
      );
      if (isCurrent()) {
        _setClassicCacheStatus(status);
      } else if (_classicCacheStatus.refreshRunning && !status.refreshRunning) {
        // This pass only released its marker. Keep the newer pass's outcome.
        _setClassicCacheStatus(
          _classicCacheStatus.copyWith(
            refreshRunning: false,
            phase: _classicCacheStatus.phase == ClassicSyncPhase.refreshing
                ? status.phase
                : _classicCacheStatus.phase,
          ),
        );
      }
    } catch (e) {
      appLog('cache: finish grades refresh failed (${e.runtimeType})');
    }
  }

  /// Records a successful classic grade to the persistent cache. Returns
  /// false when the write failed, so the caller can count the subject against
  /// the pass's cached completeness instead of silently swallowing it.
  Future<bool> _recordGradeToCache(
    String courseSectionId,
    String description,
    GradeComponent component, {
    String? scope,
    bool Function()? isCurrent,
  }) async {
    try {
      final check = isCurrent ?? () => true;
      final effectiveScope = scope ?? await _getClassicCacheScope();
      if (effectiveScope == null || _classicSync == null) return true;
      if (!check()) return true;
      await _classicSync!.recordGradeSuccess(
        effectiveScope,
        courseSectionId: courseSectionId,
        description: description,
        component: component,
        isCurrent: check,
      );
      return true;
    } catch (e) {
      appLog('cache: record grade failed (${e.runtimeType})');
      return false;
    }
  }

  /// Records an authoritatively empty classic grade to the persistent cache.
  /// Returns false when the write failed.
  Future<bool> _recordGradeEmptyToCache(
    String courseSectionId,
    String description, {
    String? scope,
    bool Function()? isCurrent,
  }) async {
    try {
      final check = isCurrent ?? () => true;
      final effectiveScope = scope ?? await _getClassicCacheScope();
      if (effectiveScope == null || _classicSync == null) return true;
      if (!check()) return true;
      await _classicSync!.recordGradeEmpty(
        effectiveScope,
        courseSectionId: courseSectionId,
        description: description,
        isCurrent: check,
      );
      return true;
    } catch (e) {
      appLog('cache: record empty grade failed (${e.runtimeType})');
      return false;
    }
  }

  /// Triggers a full classic cache refresh (manual action and background
  /// sync). Never throws; returns the sync result when one ran.
  Future<ClassicSyncResult?> refreshClassicCache() async {
    if (!classicLinked || _classicCacheRefreshInFlight) return null;
    if (classicSourceOverride == null && !classicData.ready) return null;
    // Capture the epoch BEFORE resolving the scope so a session switch during
    // initialization/scope lookup cannot refresh or publish another account's
    // data into the current session.
    final epoch = _sessionEpoch;
    await _ensureClassicCacheInitialized();
    final scope = await _getClassicCacheScope();
    if (epoch != _sessionEpoch || !classicLinked || _isDisposed) return null;
    if (scope == null || _classicSync == null) return null;
    if (_classicCacheRefreshInFlight) return null;
    _classicCacheRefreshInFlight = true;
    final statusBeforeRefresh = _classicCacheStatus;
    bool isCurrent() => epoch == _sessionEpoch && classicLinked && !_isDisposed;
    _setClassicCacheStatus(
      _classicCacheStatus.copyWith(
        phase: ClassicSyncPhase.refreshing,
        refreshRunning: true,
      ),
    );
    try {
      final result = await _classicSync!.refreshClassicCore(
        scope: scope,
        api: createClassicApi(),
        isCurrent: isCurrent,
        waitForOperationLock: false,
        onProgress: (progress) {
          if (isCurrent()) _setClassicSyncProgress(progress);
        },
      );
      if (isCurrent() && !result.skipped) {
        final snapshot = result.snapshot;
        if (snapshot != null) {
          // A manual refresh publishes through a dedicated guarded path, not
          // the seed-only hydration methods. Only resources this run
          // re-fetched and persisted are published: retained fallback data
          // from older runs must never be presented as freshly validated.
          List<T>? validatedList<T>(
            ClassicCacheResource resource,
            String jsonKey,
            T? Function(Object?) decodeItem,
          ) {
            if (!result.validatedResources.contains(resource.name)) {
              return null;
            }
            return decodeList<T>(
              snapshot.dataFor(resource.name)?[jsonKey],
              decodeItem,
            );
          }

          classicContent.publishRefreshedContent(
            courses: validatedList(
              ClassicCacheResource.courseSections,
              'sections',
              decodeCourseSection,
            ),
            news: validatedList(
              ClassicCacheResource.portalNews,
              'items',
              decodePortalNews,
            ),
            activities: validatedList(
              ClassicCacheResource.activities,
              'items',
              decodeActivity,
            ),
            academicSummary:
                result.validatedResources.contains(ClassicCacheResource.academicSummary.name)
                ? decodeAcademicSummary(
                    snapshot.dataFor(
                      ClassicCacheResource.academicSummary.name,
                    ),
                  )
                : null,
          );
          _publishRefreshedGradesFromSnapshot(
            snapshot,
            onlyValidatedSubjectIds: result.validatedGradeSubjectIds,
          );
        }
        _setClassicCacheStatus(
          result.status.copyWith(
            refreshRunning: false,
            errorKind: result.status.errorKind,
          ),
        );
      } else if (isCurrent() && result.skipped) {
        // A skipped refresh (another classic operation busy) must settle the
        // running state so UI controls do not remain disabled. The skipped
        // result carries no disk-read status; restore the pre-refresh status.
        _setClassicCacheStatus(statusBeforeRefresh.copyWith(refreshRunning: false));
      }
      return result;
    } catch (e) {
      appLog('cache: refresh failed (${e.runtimeType})');
      if (isCurrent()) {
        _setClassicCacheStatus(
          _classicCacheStatus.copyWith(
            phase: ClassicSyncPhase.failed,
            refreshRunning: false,
            errorKind: 'unexpected',
          ),
        );
      }
      return null;
    } finally {
      _classicCacheRefreshInFlight = false;
      if (isCurrent()) _setClassicSyncProgress(null);
    }
  }

  /// Clears the persistent classic cache for the currently linked account.
  Future<void> clearClassicCache() async {
    if (!classicLinked) return;
    final epoch = _sessionEpoch;
    await _ensureClassicCacheInitialized();
    final scope = await _getClassicCacheScope();
    if (epoch != _sessionEpoch || !classicLinked || _isDisposed) return;
    if (scope == null || _classicCache == null) return;
    try {
      await _classicCache!.deleteAccount(scope);
      if (epoch == _sessionEpoch && !_isDisposed) {
        _setClassicCacheStatus(
          const ClassicCacheStatus(
            phase: ClassicSyncPhase.idle,
            hasCachedData: false,
            stale: true,
          ),
        );
      }
    } catch (e) {
      appLog('cache: clear failed (${e.runtimeType})');
      if (epoch == _sessionEpoch && !_isDisposed) {
        _setClassicCacheStatus(
          _classicCacheStatus.copyWith(
            phase: ClassicSyncPhase.failed,
            refreshRunning: false,
            errorKind: 'clearFailed',
          ),
        );
      }
    }
  }

  // ----- durable classic-cache deletion ledger ------------------------------

  /// Reads the durable ledger of account scopes whose classic cache still
  /// must be deleted. Serialized with the session record so a logout in the
  /// foreground and any background reader agree on one list.
  Future<Set<String>> _readPendingCacheDeletionScopes() async {
    try {
      final scopes = await SessionRecordStore.exclusive(
        (prefs) async => prefs.getStringList(classicPendingCacheDeletionsKey),
      );
      return scopes?.toSet() ?? <String>{};
    } catch (e) {
      appLog('cache: pending deletions unreadable (${e.runtimeType})');
      return <String>{};
    }
  }

  /// Durably records a deletion obligation. Must complete before the
  /// credentials or link preferences that identify the account are removed.
  /// Returns false (never throws) when the obligation could not be confirmed
  /// on disk, so the caller can refuse to erase the identifying credentials.
  Future<bool> _addPendingCacheDeletionScope(String scope) async {
    try {
      var recorded = false;
      await SessionRecordStore.exclusive((prefs) async {
        final scopes = prefs.getStringList(classicPendingCacheDeletionsKey) ?? const <String>[];
        if (scopes.contains(scope)) {
          recorded = true;
          return;
        }
        recorded = await prefs.setStringList(classicPendingCacheDeletionsKey, [
          ...scopes,
          scope,
        ]);
      });
      return recorded;
    } catch (e) {
      appLog('cache: could not persist deletion obligation (${e.runtimeType})');
      return false;
    }
  }

  Future<void> _removePendingCacheDeletionScope(String scope) async {
    try {
      await SessionRecordStore.exclusive((prefs) async {
        final scopes = prefs.getStringList(classicPendingCacheDeletionsKey);
        if (scopes == null || !scopes.contains(scope)) return;
        await prefs.setStringList(
          classicPendingCacheDeletionsKey,
          scopes.where((entry) => entry != scope).toList(),
        );
      });
    } catch (e) {
      appLog('cache: could not update deletion ledger (${e.runtimeType})');
    }
  }

  /// Test seam invoked after the drain snapshot is read but before the
  /// per-scope ledger lock is taken, so a test can deterministically
  /// interleave a login/reactivation with a stale drain.
  @visibleForTesting
  Future<void> Function(String scope)? pendingDeletionBeforeLockForTesting;

  /// Test seam to run the real drain flow deterministically.
  @visibleForTesting
  Future<void> drainPendingCacheDeletionsForTest({String? exclude}) =>
      _drainPendingCacheDeletions(exclude: exclude);

  /// Deletes every outstanding account cache in the ledger except
  /// [exclude]. A failed deletion stays in the ledger and is retried at the
  /// next logout or session start; failures never block the caller's own
  /// cleanup outcome.
  Future<void> _drainPendingCacheDeletions({String? exclude}) async {
    final outstanding = await _readPendingCacheDeletionScopes();
    if (exclude != null) outstanding.remove(exclude);
    if (outstanding.isEmpty) return;
    await _ensureClassicCacheInitialized();
    final cache = _classicCache;
    if (cache == null) {
      appLog('cache: pending deletions deferred (cache unavailable)');
      return;
    }
    for (final scope in outstanding) {
      try {
        final beforeLock = pendingDeletionBeforeLockForTesting;
        if (beforeLock != null) await beforeLock(scope);
        await _deletePendingScopeIfStillOwed(cache, scope);
      } catch (e) {
        appLog(
          'cache: outstanding account deletion failed '
          '(${e.runtimeType}); kept for retry',
        );
      }
    }
  }

  /// Re-checks the durable obligation and deletes it under the same ledger
  /// lock so a concurrent reactivation (which removes the obligation under
  /// that lock) can never race between the final check and deletion.
  ///
  /// A stale drain snapshot is insufficient: if the obligation was canceled
  /// by reactivation before this acquires the lock, nothing is deleted. If
  /// deletion wins the lock first, reactivation runs afterwards and the new
  /// session can safely recreate its cache.
  ///
  /// The account cache lock is acquired before the session-record lock,
  /// matching cache mutation preconditions. Holding the session lock while
  /// waiting for the account lock deadlocks against an in-flight background
  /// refresh whose precondition waits for the session lock.
  Future<void> _deletePendingScopeIfStillOwed(
    ClassicAcademicCache cache,
    String scope,
  ) async {
    await cache.deleteAccount(
      scope,
      whileLocked: (deleteLocked) async {
        await SessionRecordStore.exclusive((prefs) async {
          final scopes = prefs.getStringList(classicPendingCacheDeletionsKey) ?? const <String>[];
          if (!scopes.contains(scope)) return;
          await deleteLocked();
          final latest = prefs.getStringList(classicPendingCacheDeletionsKey) ?? const <String>[];
          await prefs.setStringList(
            classicPendingCacheDeletionsKey,
            latest.where((entry) => entry != scope).toList(),
          );
        });
      },
    );
  }

  /// Deletes the cached classic data for the signed-out account only, then
  /// drains any other outstanding deletion obligations. The signed-out
  /// account's own failure propagates so logout surfaces it; other accounts'
  /// failures are retried later.
  ///
  /// When there is no scope and no outstanding obligation there is nothing to
  /// delete, so the cache is left uninitialized.
  Future<void> _deleteClassicCacheForAccount(int epoch, String? signOutScope) async {
    try {
      if (signOutScope == null) {
        final outstanding = await _readPendingCacheDeletionScopes();
        if (outstanding.isEmpty) return;
      }
      await _ensureClassicCacheInitialized();
      final cache = _classicCache;
      if (cache == null) {
        // Initialization failed (e.g. storage unavailable) while a deletion
        // obligation exists: report a retryable cleanup failure instead of a
        // clean logout. The ledger entry keeps the obligation for retry.
        throw StateError('classic cache unavailable for account deletion');
      }
      if (signOutScope != null) {
        try {
          await cache.deleteAccount(signOutScope);
          // The obligation is fulfilled regardless of which epoch is current.
          await _removePendingCacheDeletionScope(signOutScope);
          _pendingClassicCacheDeletionScope = null;
        } on Object {
          // Keep the ledger entry and the in-process handoff for retry.
          _pendingClassicCacheDeletionScope = signOutScope;
          rethrow;
        }
      }
      await _drainPendingCacheDeletions(exclude: signOutScope);
      if (epoch == _sessionEpoch) {
        _setClassicCacheStatus(
          const ClassicCacheStatus(
            phase: ClassicSyncPhase.idle,
            hasCachedData: false,
            stale: true,
          ),
        );
      }
    } catch (e) {
      appLog('cache: account deletion failed (${e.runtimeType})');
      rethrow;
    }
  }

  bool _notificationPending = false;
  bool _isDisposed = false;

  /// Native/WebView callbacks can arrive while Flutter is laying out a frame
  /// (notably during desktop window resizing). Defer those notifications so
  /// listeners such as the root ListenableBuilder aren't rebuilt while the
  /// widget tree is locked.
  @override
  void notifyListeners() {
    if (SchedulerBinding.instance.schedulerPhase == SchedulerPhase.persistentCallbacks) {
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
  final ClassicDataController classicData;

  /// Android in-app update checks/downloads from GitHub Releases.
  final UpdateController updateController;

  /// Tests inject fixture-backed sources here instead of the WebView.
  final ClassicHtmlSource? classicSourceOverride;

  /// Where SIGAA pages are fetched from: the live WebView, or the
  /// override supplied at construction (tests).
  ClassicHtmlSource get classicSource => classicSourceOverride ?? classicData;

  /// Observed REST/SIGAA availability plus throttled backend actuator checks.
  late final ServiceHealthController serviceHealth;

  int _healthGeneration = 0;

  void _resetServiceHealthTraffic() {
    _healthGeneration++;
    serviceHealth.resetTraffic();
  }

  /// Binds an observation to the session generation that started the request.
  ServiceHealthObserver _scopedHealthObserver() {
    final generation = _healthGeneration;
    return (observation) {
      if (_isDisposed || generation != _healthGeneration) return;
      serviceHealth.record(observation);
    };
  }

  /// Builds a SIGAA client that reports real operation outcomes for health.
  ClassicApi createClassicApi() => ClassicApi(
    classicSource,
    healthObserver: _scopedHealthObserver(),
  );

  /// UI preferences and navigation state (theme, locale, home tab).
  late final UIState ui;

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
  Future<_LogoutOutcome>? _logoutInFlight;

  /// Single-flight automatic primary-session reauthentication.
  Future<Session>? _primaryReauthInFlight;

  /// Session record whose saved credentials were rejected/missing. Repeated
  /// API calls for that same expired session do not hammer the auth server.
  String? _reauthBlockedRecord;

  /// Tail of the credentials save/clear chain. Null when no operation has run;
  /// created on demand so it is never bound to an earlier async zone.
  Future<void>? _classicCredentialsQueue;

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

    if (current == ClassicDataStatus.needsRelink && previous != ClassicDataStatus.needsRelink) {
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
                _gradeSubjects.where((s) => s.courseSectionId == entry.key).firstOrNull?.hasError ==
                true,
          )
          .toList();
      _failedSubjectSections.clear();
      if (pending.isNotEmpty) {
        await Future.wait([
          for (final entry in pending) retryGradeSubject(entry.key, section: entry.value),
        ]);
      } else {
        // Fallback: full reload.
        await ensureGradesLoaded();
      }
      // Recheck the session epoch after the grade reload awaits. If the user
      // signed out while recovery was running, drop the result so we don't
      // overwrite the login prompt.
      if (epoch != _sessionEpoch) {
        appLog('classicRecovery: success ignored (signed out after reload)');
        return;
      }

      // The academic data is as complete as it can be: a full reload would
      // only repeat the same requests.
      _gradesLoaded = true;

      // 5. Notify listeners (markClassicLinked already does, but ensure).
      notifyListeners();

      // 6. Sync launcher widgets after recovery, similar to _loadAll.
      unawaited(
        pushTodayWidget(
          schedule: schedule,
          todayWeekday: DateTime.now().weekday % 7 + 1,
          userName: userProfile?.fullName ?? '',
          sessionRecord: _api == null ? null : sessionRecordFor(_api!.session),
        ),
      );
      unawaited(synchronizeTodayWidgetBackgroundRefresh());
      unawaited(synchronizeClassicCacheBackgroundRefresh());

      // The episode is over: a new expiry starts a new budget.
      _recoveryEpisodeBudget = 0;
    } finally {
      _recoveryPostProcessing = false;
    }
  }

  AppStatus status = AppStatus.loggedOut;
  WidgetCleanupStatus widgetCleanupStatus = WidgetCleanupStatus.idle;
  Object? widgetCleanupError;
  bool _widgetCleanupNeedsSessionRemoval = false;
  String? _widgetCleanupExpectedSessionRecord;
  bool _widgetCleanupChecksExpectedSession = false;

  /// Whether deleting the local SIGAA link/photo preferences and secure-storage
  /// credentials completed. Failures block a clean logout and are retryable.
  CredentialCleanupStatus credentialCleanupStatus = CredentialCleanupStatus.idle;
  Object? credentialCleanupError;

  /// Home destination selected by the app and Android widget launch intents.
  int get homeTabIndex => ui.homeTabIndex;

  set homeTabIndex(int index) {
    ui.selectHomeTab(index);
  }

  void selectHomeTab(int index) {
    ui.selectHomeTab(index);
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

  /// Candidate-only REST grade associations shown while classic SIGAA is
  /// still loading.
  ///
  /// These entries are deliberately separate from [_gradeSubjects]: a
  /// candidate section id is not verified identity and must never enter the
  /// canonical subject-scoped grade state or the exact identity resolver.
  final List<ProvisionalGradeAssociation> _provisionalGradeAssociations = [];

  /// Subjects with a retry in flight.
  final Set<String> _gradesRetrying = {};

  /// In-flight retry completers per subject (for deduplication).
  final Map<String, Completer<void>> _gradeRetryCompleters = {};

  Enrollment? get enrollment => enrollments.isEmpty ? null : enrollments.first;
  int? get studentId => enrollment?.studentId;

  static const _kToken = sessionRecordKey;
  static const _kClassicLinked = classicLinkedPreferenceKey;
  static const _kClassicPhoto = 'classic_photo';

  /// Whether the SIGAA website is linked, and the photo URL
  /// (verFoto id+key) found on its portal, if any.
  bool classicLinked = false;
  String? classicPhotoUrl;

  /// Light/dark preference; [ThemeMode.system] (the default) follows the OS.
  ThemeMode get themeMode => ui.themeMode;

  /// Accent color preference; green is the default.
  AppThemeColor get themeColor => ui.themeColor;

  /// Explicit language choice; null follows the device's preferred locale.
  Locale? get localePreference => ui.localePreference;

  /// Preference persistence errors, keyed by the operation that failed.
  Map<UIPreferenceOperation, Object> get preferenceErrors => ui.preferenceErrors;

  set localePreference(Locale? locale) {
    ui.localePreference = locale;
  }

  /// Per-subject grade states exposed to the UI.
  List<GradeSubjectState> get gradeSubjects => List<GradeSubjectState>.unmodifiable(_gradeSubjects);

  /// Candidate-only REST grade associations exposed to the UI.
  ///
  /// The returned list is session-scoped and unmodifiable. Its candidate
  /// section references are presentation hints, never verified identities.
  List<ProvisionalGradeAssociation> get provisionalGradeAssociations =>
      List<ProvisionalGradeAssociation>.unmodifiable(
        _provisionalGradeAssociations,
      );

  /// Subjects currently being retried.
  Set<String> get gradesRetrying => Set<String>.unmodifiable(_gradesRetrying);

  /// Reads the persisted appearance preference (safe to call at startup).
  Future<void> loadThemeMode() async {
    await ui.loadThemeMode();
  }

  /// Switches between system/light/dark and persists the choice.
  Future<void> setThemeMode(ThemeMode mode) async {
    await ui.setThemeMode(mode);
  }

  /// Reads the persisted accent color preference (safe to call at startup).
  Future<void> loadThemeColor() async {
    await ui.loadThemeColor();
  }

  /// Selects and persists the accent color.
  Future<void> setThemeColor(AppThemeColor color) async {
    await ui.setThemeColor(color);
  }

  /// Reads the persisted language preference. Missing/unknown values keep the
  /// app on system locale selection.
  Future<void> loadLocalePreference() async {
    await ui.loadLocalePreference();
  }

  /// Selects Portuguese, English, or null to follow the device locale.
  Future<void> setLocalePreference(Locale? locale) async {
    await ui.setLocalePreference(locale);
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
  ///
  /// Returns true when the credentials were actually written.
  Future<bool> _saveClassicCredentials(
    String username,
    String password, {
    required int epoch,
    required ApiClient api,
  }) async {
    final previous = _classicCredentialsQueue;
    final completed = Completer<void>();
    _classicCredentialsQueue = completed.future;
    var saved = false;
    try {
      if (previous != null) await previous;
      if (epoch != _sessionEpoch || !identical(_api, api)) return false;
      // The session record already belongs to [username] before credentials
      // are saved. Drop any authorization held by a different owner now, and
      // regardless of whether saving credentials succeeds, so an interrupted
      // logout cannot leave the previous owner authorized for this account.
      await _invalidateClassicLinkForAccount(username);
      try {
        await _classicCredentials.save(username, password);
        saved = true;
      } catch (error) {
        final detail = error is PlatformException
            ? '${error.code}${error.message == null ? '' : ': ${error.message}'}'
            : error.runtimeType.toString();
        appLog(
          '_saveClassicCredentials: could not save credentials ($detail)',
        );
      }
    } finally {
      completed.complete();
    }
    return saved;
  }

  /// Drops owner-bound background-link authorization when a different account
  /// than the one that explicitly linked becomes active.
  Future<void> _invalidateClassicLinkForAccount(String username) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final owner = classicLinkOwnerFor(prefs);
      if (owner == null || owner == username) return;
      await prefs.remove(classicLinkOwnerPreferenceKey);
      await prefs.remove(_kClassicLinked);
      await prefs.remove(_kClassicPhoto);
      classicLinked = false;
      classicPhotoUrl = null;
      unawaited(synchronizeClassicCacheBackgroundRefresh());
    } catch (e) {
      appLog(
        'login: could not invalidate classic link authorization '
        '(${e.runtimeType})',
      );
    }
  }

  int? _classicAutoLinkAttemptEpoch;

  /// Automatically authorizes the SIGAA background cache for the signed-in
  /// account when the saved SIGAA credentials belong to that same account.
  ///
  /// This replaces the one-time manual Link requirement while keeping the
  /// worker's owner/session/credential checks strict. A missing session-account
  /// binding or mismatched credentials never grants authorization, and a stale
  /// owner from another account is always cleared.
  Future<void> _autoAuthorizeClassicForActiveAccount({required int epoch}) async {
    final username = userProfile?.username;
    if (username == null || username.isEmpty) return;

    bool isCurrent() =>
        !_isDisposed &&
        epoch == _sessionEpoch &&
        _logoutInFlight == null &&
        userProfile?.username == username;

    final previousOperation = _classicCredentialsQueue;
    final completed = Completer<void>();
    _classicCredentialsQueue = completed.future;
    try {
      if (previousOperation != null) await previousOperation;
      if (!isCurrent()) return;

      ClassicCredentials? credentials;
      try {
        credentials = await _classicCredentials.read();
      } catch (error) {
        appLog(
          'classicAutoAuthorize: credentials unavailable '
          '(${error.runtimeType})',
        );
      }
      if (!isCurrent()) return;
      final matchingCredentials = credentials?.username == username;
      String? recordToVerify;

      Future<_AutoAuthorizeOutcome> updateLink({required bool verified}) =>
          SessionRecordStore.exclusive((prefs) async {
            if (!isCurrent()) return _AutoAuthorizeOutcome.skipped;
            final sessionRaw = prefs.getString(_kToken);
            if (sessionRaw == null ||
                parseSessionRecord(sessionRaw) == null ||
                sessionAccountForRecord(prefs, sessionRaw) != username ||
                (verified && sessionRaw != recordToVerify)) {
              return _AutoAuthorizeOutcome.skipped;
            }

            final previousOwner = classicLinkOwnerFor(prefs);
            final previousLinked = prefs.getBool(_kClassicLinked) == true;
            final staleLink =
                previousOwner != username && (previousOwner != null || previousLinked);
            if (staleLink) {
              await prefs.remove(classicLinkOwnerPreferenceKey);
              await prefs.remove(_kClassicLinked);
              await prefs.remove(_kClassicPhoto);
            }
            final alreadyLinked = previousLinked && previousOwner == username;
            if (!matchingCredentials || (!alreadyLinked && !verified)) {
              if (matchingCredentials) recordToVerify = sessionRaw;
              return staleLink
                  ? _AutoAuthorizeOutcome.changed(photo: null, linked: false)
                  : _AutoAuthorizeOutcome.skipped;
            }

            if (!alreadyLinked) {
              final ownerWrote = await prefs.setString(classicLinkOwnerPreferenceKey, username);
              if (!ownerWrote || !await prefs.setBool(_kClassicLinked, true)) {
                appLog('classicAutoAuthorize: could not persist link authorization');
                return _AutoAuthorizeOutcome.failed;
              }
            }
            final savedPhoto = prefs.getString(_kClassicPhoto);
            final photo = (savedPhoto == null || savedPhoto.isEmpty) ? null : savedPhoto;
            return !alreadyLinked || !classicLinked || classicPhotoUrl != photo
                ? _AutoAuthorizeOutcome.changed(photo: photo, linked: true)
                : _AutoAuthorizeOutcome.unchanged;
          });

      void publish(_AutoAuthorizeOutcome outcome) {
        if (!isCurrent() ||
            outcome.kind == _AutoAuthorizeKind.skipped ||
            outcome.kind == _AutoAuthorizeKind.failed) {
          return;
        }
        if (outcome.isChanged) {
          classicLinked = outcome.linked;
          classicPhotoUrl = outcome.photo;
          notifyListeners();
        }
        unawaited(synchronizeClassicCacheBackgroundRefresh());
      }

      publish(await updateLink(verified: false));
      if (!isCurrent() ||
          recordToVerify == null ||
          credentials == null ||
          _classicAutoLinkAttemptEpoch == epoch) {
        return;
      }
      // Keep this under the credential queue so logout clears cookies after the
      // verifier is done, but never hold the session record lock over a login.
      _classicAutoLinkAttemptEpoch = epoch;
      if (!await classicData.verifyAccountForAutoLink(credentials) || !isCurrent()) return;
      final outcome = await updateLink(verified: true);
      publish(outcome);
      if (isCurrent() && outcome.isChanged && outcome.linked) {
        unawaited(_restoreClassicCacheForSession(epoch: epoch));
      }
    } catch (error) {
      appLog('classicAutoAuthorize: failed (${error.runtimeType})');
    } finally {
      completed.complete();
    }
  }

  /// Called by the SIGAA link screen once the portal was reached.
  Future<void> markClassicLinked({
    String? photoUrl,
    bool rewarm = true,
    bool reloadGrades = true,
  }) async {
    // A relink triggered while logout is already running must not republish
    // link preferences after cleanup.
    if (_logoutInFlight != null) return;
    // Capture the session epoch before any await so a logout that starts
    // during the owner read or preference writes invalidates this relink.
    final epoch = _sessionEpoch;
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
    // Serialize the owner read and preference writes with credential saves and
    // logout cleanup, so logout cannot clear the link between the epoch check
    // and the writes.
    final previousOperation = _classicCredentialsQueue;
    final completed = Completer<void>();
    _classicCredentialsQueue = completed.future;
    try {
      if (previousOperation != null) await previousOperation;
      if (epoch != _sessionEpoch) return;
      try {
        // Only an explicit user (re)link establishes owner-bound authorization
        // for unattended background scraping. Automatic recovery preserves the
        // existing owner instead of minting authorization from stored creds.
        String? owner;
        if (rewarm) {
          try {
            owner = (await _classicCredentials.read())?.username;
          } catch (e) {
            appLog(
              'markClassicLinked: could not resolve link owner '
              '(${e.runtimeType})',
            );
          }
        }
        if (epoch != _sessionEpoch) return;
        final prefs = await SharedPreferences.getInstance();
        if (epoch != _sessionEpoch) return;
        await prefs.setBool(_kClassicLinked, true);
        if (epoch != _sessionEpoch) return;
        await prefs.setString(_kClassicPhoto, photoUrl ?? '');
        if (rewarm) {
          if (epoch != _sessionEpoch) return;
          if (owner == null || owner.isEmpty) {
            await prefs.remove(classicLinkOwnerPreferenceKey);
          } else {
            await prefs.setString(classicLinkOwnerPreferenceKey, owner);
          }
        }
        if (epoch != _sessionEpoch) return;
        unawaited(synchronizeClassicCacheBackgroundRefresh());
      } catch (e) {
        appLog(
          'markClassicLinked: could not save link status (${e.runtimeType})',
        );
      }
    } finally {
      completed.complete();
    }
    // The automatic recovery resumes only the failed subjects, so it asks for
    // no full reload here. Start the reload once the link state (including the
    // owner-bound authorization) is persisted, so it cannot observe a
    // half-written link.
    if (epoch == _sessionEpoch && classicLinked && reloadGrades) {
      unawaited(ensureGradesLoaded());
    }
  }

  /// Restore a previously persisted session, if any.
  Future<void> restore() async {
    while (true) {
      final pendingLogout = _logoutInFlight;
      if (pendingLogout == null) break;
      try {
        await pendingLogout;
      } catch (error) {
        _restoreFailed(error);
        return;
      }
    }

    final epoch = ++_sessionEpoch;
    _reauthBlockedRecord = null;
    _primaryReauthInFlight = null;
    // A restore may attach a different account than the one that populated
    // any in-memory academic state. Invalidate it before starting the new
    // session's requests. The previous session's resolved cache scope and
    // signed-out deletion handoff must never be attributed to this account.
    _classicCacheScope = null;
    _pendingClassicCacheDeletionScope = null;
    _viewingCachedData = false;
    _invalidateGrades(clearGrades: true);
    status = AppStatus.restoring;
    failure = null;
    detail = '';
    _resetServiceHealthTraffic();
    notifyListeners();
    // Load the persisted link status before any validation failure, otherwise
    // an offline cold launch would check classicLinked while it is still false
    // and skip cache hydration entirely.
    await loadClassicStatus();
    if (epoch != _sessionEpoch) return;

    late final String? raw;
    try {
      raw = await SessionRecordStore.exclusive(
        (prefs) async => prefs.getString(_kToken),
      );
    } catch (e) {
      if (epoch == _sessionEpoch) _restoreFailed(e);
      return;
    }
    if (epoch != _sessionEpoch) return;
    if (raw == null) {
      appLog('restore: no saved session; showing sign-in');
      _session = null;
      _api = null;
      status = AppStatus.loggedOut;
      notifyListeners();
      unawaited(
        _clearWidgetAfterRestore(epoch: epoch, expectedSessionRecord: null),
      );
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
      _api = _createApiClient(_session!);
    } catch (e) {
      if (epoch != _sessionEpoch) return;
      appLog(
        'restore: malformed saved session; requesting sign-in '
        '(${e.runtimeType})',
      );
      _session = null;
      _api = null;
      status = AppStatus.loggedOut;
      notifyListeners();
      unawaited(
        _clearWidgetAfterRestore(epoch: epoch, expectedSessionRecord: raw),
      );
      return;
    }

    try {
      if (!await _loadAll(epoch: epoch)) return;
      if (epoch != _sessionEpoch) return;
      appLog('restore: session revalidated');
      // Initialize and hydrate the persistent classic cache.
      unawaited(_restoreClassicCacheForSession(epoch: epoch));
    } on AuthException catch (e) {
      if (epoch != _sessionEpoch) return;
      if (e.kind == AuthFailure.sessionExpired || e.kind == AuthFailure.badCredentials) {
        appLog('restore: automatic session reauthentication failed; requesting sign-in');
        try {
          final outcome = await _beginLogout(
            expectedSessionRecord: raw,
            checkExpectedSession: true,
          );
          if (outcome == _LogoutOutcome.sessionChanged) {
            await restore();
          }
        } catch (storageError) {
          _restoreFailed(storageError);
        }
      } else {
        // If another request/isolate rotated the persisted session while this
        // restore was validating the old record, follow the newer record
        // instead of treating the stale attempt's transient failure as final.
        String? currentRecord;
        try {
          currentRecord = await SessionRecordStore.exclusive(
            (prefs) async => prefs.getString(_kToken),
          );
        } catch (_) {
          currentRecord = null;
        }
        if (epoch != _sessionEpoch) return;
        if (currentRecord != null && currentRecord != raw) {
          await restore();
          return;
        }
        // Preserve a valid token when the API is temporarily unavailable.
        unawaited(markNextClassWidgetOffline());
        // A transient failure keeps the persisted session: hydrate the
        // session-scoped classic cache so returning users still see their
        // cached academic data while retrying. Expired-session handling above
        // stays separate (full logout, no hydration).
        _restoreFailed(e);
        await _restoreClassicCacheForSession(epoch: epoch);
      }
    } catch (e) {
      if (epoch != _sessionEpoch) return;
      // Keep the token and offer retry instead of sending a returning user to
      // the sign-in form for transient API or storage failures.
      unawaited(markNextClassWidgetOffline());
      _restoreFailed(e);
      await _restoreClassicCacheForSession(epoch: epoch);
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
      _restoreFailed(error);
    }
  }

  Future<void> login(String username, String password) async {
    while (true) {
      final pendingLogout = _logoutInFlight;
      if (pendingLogout == null) break;
      try {
        await pendingLogout;
      } catch (error) {
        _fail(AuthFailure.unknown, error.runtimeType.toString());
        return;
      }
    }

    final epoch = ++_sessionEpoch;
    _reauthBlockedRecord = null;
    _primaryReauthInFlight = null;
    _api = null;
    // The prior session's resolved cache scope and signed-out deletion handoff
    // belong to another identity; never attribute them to this account.
    _classicCacheScope = null;
    _pendingClassicCacheDeletionScope = null;
    _viewingCachedData = false;
    // A new sign-in may be a different account. Invalidate all grade work and
    // candidate associations from the previous session before authenticating.
    _invalidateGrades(clearGrades: true);
    widgetCleanupStatus = WidgetCleanupStatus.idle;
    widgetCleanupError = null;
    _widgetCleanupNeedsSessionRemoval = false;
    _widgetCleanupExpectedSessionRecord = null;
    _widgetCleanupChecksExpectedSession = false;
    status = AppStatus.loading;
    detail = '';
    failure = null;
    _resetServiceHealthTraffic();
    notifyListeners();
    try {
      final authenticatedSession = await _auth.login(username, password);
      if (epoch != _sessionEpoch) return;
      _session = authenticatedSession;
      final api = _createApiClient(_session!);
      _api = api;
      if (await _persistIfCurrent(
            epoch: epoch,
            api: api,
            replaceExisting: true,
            accountUsername: username,
          ) ==
          null) {
        return;
      }
      final credentialsSaved = await _saveClassicCredentials(
        username,
        password,
        epoch: epoch,
        api: api,
      );
      if (credentialsSaved) {
        // The account that just signed in replaced the credentials a failed
        // logout could not delete, so that cleanup failure no longer applies.
        credentialCleanupStatus = CredentialCleanupStatus.idle;
        credentialCleanupError = null;
      }
      if (!await _loadAll(epoch: epoch, apiOverride: api)) return;
      if (epoch != _sessionEpoch) return;
      appLog('LOGIN OK — profile/enrollment/schedule data loaded');
      // Initialize and hydrate the persistent classic cache.
      unawaited(_restoreClassicCacheForSession(epoch: epoch));
    } on AuthException catch (e) {
      if (epoch != _sessionEpoch) return;
      appLog('LOGIN FAILED [${e.kind.name}]');
      _fail(e.kind, e.message);
    } catch (e) {
      if (epoch != _sessionEpoch) return;
      appLog('LOGIN FAILED [unexpected] ${e.runtimeType}');
      _fail(AuthFailure.unknown, e.runtimeType.toString());
    }
  }

  Future<void> refresh() async {
    final api = _api;
    if (api == null) return;
    final epoch = _sessionEpoch;
    status = AppStatus.refreshing;
    notifyListeners();
    try {
      if (!await _loadAll(epoch: epoch, apiOverride: api)) return;
      if (epoch != _sessionEpoch || !identical(_api, api)) return;
      await refreshGrades();
      appLog('refresh: data updated');
    } on AuthException catch (e) {
      if (epoch != _sessionEpoch || !identical(_api, api)) return;
      appLog('refresh FAILED [${e.kind.name}]');
      unawaited(markNextClassWidgetOffline());
      if (e.kind == AuthFailure.badCredentials || e.kind == AuthFailure.sessionExpired) {
        await logout();
        return;
      }
      _fail(e.kind, e.message);
    } catch (e) {
      if (epoch != _sessionEpoch || !identical(_api, api)) return;
      appLog('refresh FAILED [unexpected] ${e.runtimeType}');
      unawaited(markNextClassWidgetOffline());
      _fail(AuthFailure.unknown, e.runtimeType.toString());
    }
  }

  Future<bool> _loadAll({int? epoch, ApiClient? apiOverride}) async {
    final currentEpoch = epoch ?? _sessionEpoch;
    final api = apiOverride ?? _api;
    if (api == null) return false;
    bool isCurrent() => currentEpoch == _sessionEpoch && identical(_api, api);
    if (!isCurrent()) return false;
    var expectedPersistedRecord = sessionRecordFor(api.session);

    Future<void> persistRefreshedSessionIfNeeded() async {
      if (!isCurrent()) return;
      if (sessionRecordFor(api.session) == expectedPersistedRecord) return;
      final persistedRecord = await _persistIfCurrent(
        epoch: currentEpoch,
        api: api,
        expectedPersistedRecord: expectedPersistedRecord,
      );
      if (persistedRecord != null) expectedPersistedRecord = persistedRecord;
    }

    Future<T> loadRequest<T>(Future<T> Function() request) async {
      late final T result;
      try {
        result = await request();
      } catch (requestError, requestStackTrace) {
        try {
          await persistRefreshedSessionIfNeeded();
        } catch (persistenceError) {
          appLog(
            '_loadAll: request failed (${requestError.runtimeType}) and '
            'refreshed-session persistence failed '
            '(${persistenceError.runtimeType})',
          );
        }
        Error.throwWithStackTrace(requestError, requestStackTrace);
      }
      await persistRefreshedSessionIfNeeded();
      return result;
    }

    final loadedProfile = await loadRequest(api.getUserProfile);
    if (!isCurrent()) return false;
    final loadedEnrollments = await loadRequest(api.getEnrollments);
    if (!isCurrent()) return false;
    final loadedSchedule = loadedEnrollments.isEmpty
        ? const <ScheduleDay>[]
        : await loadRequest(
            () => api.getSchedule(loadedEnrollments.first.studentId),
          );
    if (!isCurrent()) return false;

    userProfile = loadedProfile;
    enrollments = loadedEnrollments;
    schedule = loadedSchedule;
    _session = api.session;
    final persistedRecord = await _persistIfCurrent(
      epoch: currentEpoch,
      api: api,
      expectedPersistedRecord: expectedPersistedRecord,
      accountUsername: loadedProfile.username,
    );
    if (persistedRecord == null) return false;
    expectedPersistedRecord = persistedRecord;
    if (!isCurrent()) return false;
    status = AppStatus.ready;
    notifyListeners();
    unawaited(_autoAuthorizeClassicForActiveAccount(epoch: currentEpoch));
    // Keep the launcher widget in sync; never blocks the UI.
    unawaited(
      pushTodayWidget(
        schedule: schedule,
        todayWeekday: DateTime.now().weekday % 7 + 1,
        userName: userProfile?.fullName ?? '',
        sessionRecord: sessionRecordFor(api.session),
      ),
    );
    unawaited(synchronizeTodayWidgetBackgroundRefresh());
    unawaited(synchronizeClassicCacheBackgroundRefresh());
    return true;
  }

  /// Refreshes grades. Meu IFSC's `/v1/notas` endpoint is queried in parallel
  /// as a fast provisional source; the linked SIGAA WebView stays authoritative
  /// and completes/verifies every subject. REST records are only attached when
  /// their section identity is verified against the current SIGAA sections
  /// (see `lib/domain/grade_identity.dart`); API failures/empty data never block
  /// or misrepresent the classic load.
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
      _api != null && classicLinked && (classicSourceOverride != null || classicData.ready);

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
    // Candidate associations belong to the invalidated grade operation/session.
    // Classic verified grades may remain visible during recovery, but an
    // unverified candidate must never survive that boundary.
    _provisionalGradeAssociations.clear();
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
  /// `component`, `error`, and `source` use the [keepGradeSubjectValue]
  /// sentinel: omitting them keeps the current value, passing `null` clears it.
  void _updateSubjectState(
    String courseSectionId, {
    Object? component = keepGradeSubjectValue,
    Object? error = keepGradeSubjectValue,
    Object? source = keepGradeSubjectValue,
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
        source: source,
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
          identical(error, keepGradeSubjectValue) &&
          identical(source, keepGradeSubjectValue)) {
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
        source: identical(source, keepGradeSubjectValue) ? null : source as GradeSource?,
        retrying: retrying ?? false,
        retryAttempt: retryAttempt ?? 0,
      );
      _gradeSubjects.add(newState);
      notifyListeners();
    }
  }

  /// Rebuilds [grades] from the successful rows in [_gradeSubjects], preserving
  /// each subject's own component instance and row order. Failed rows and
  /// provisional/classic provenance stay attached to their subject identity.
  void _syncGradesFromSubjects() {
    final visible = <GradeComponent>[];
    for (final subject in _gradeSubjects) {
      final component = subject.component;
      if (component != null) visible.add(component);
    }
    grades = List<GradeComponent>.unmodifiable(visible);
  }

  GradeSubjectState? _gradeSubjectFor(String courseSectionId) {
    for (final subject in _gradeSubjects) {
      if (subject.courseSectionId == courseSectionId) return subject;
    }
    return null;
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

  /// Fetches `/v1/notas` for the current session. Returns null on any failure
  /// so the classic path continues untouched and no grade state is reported as
  /// empty. Results from a superseded operation/session are discarded.
  Future<List<RestGradeRecord>?> _fetchRestGradeRecords(
    ApiClient api,
    int studentId, {
    required int request,
    required int epoch,
  }) async {
    try {
      final records = await api.getGrades(studentId);
      if (!_isCurrentGradesOp(request, epoch) || !identical(_api, api)) {
        return null;
      }
      return records;
    } catch (error) {
      if (_isCurrentGradesOp(request, epoch) && identical(_api, api)) {
        appLog(
          'grades: Meu IFSC API unavailable (${error.runtimeType}); '
          'continuing with SIGAA',
        );
      }
      return null;
    }
  }

  /// Publishes usable verified REST records as provisional subjects.
  ///
  /// A record only reaches this method through [mapRestGradesToSections], so
  /// its [courseSectionId] is already uniquely verified against the current
  /// SIGAA section list. Records without any grade value are never displayed
  /// as missing/empty grades. Classic results (loaded before or afterward)
  /// always win and are never replaced by provisional data.
  void _publishProvisionalGrades({
    required MappedApiGrades mapped,
    required List<CourseSection> sections,
    required Set<String> classicResolved,
    required int request,
    required int epoch,
  }) {
    if (!_isCurrentGradesOp(request, epoch)) return;
    var changed = false;
    for (final section in sections) {
      final sectionId = section.courseSectionId;
      if (classicResolved.contains(sectionId)) continue;
      final record = mapped.bySectionId[sectionId];
      if (record == null || !record.hasUsableGrades) continue;
      final existing = _gradeSubjectFor(sectionId);
      // Classic (or any already-confirmed component) is authoritative and is
      // never replaced by provisional API data.
      if (existing != null &&
          existing.component != null &&
          existing.source != GradeSource.apiProvisional) {
        continue;
      }
      final component = record.toProvisionalComponent(
        fallbackDescription: section.name,
      );
      _updateSubjectState(
        sectionId,
        component: component,
        source: GradeSource.apiProvisional,
        description: component.description,
      );
      changed = true;
    }
    if (!changed) return;
    _syncGradesFromSubjects();
    notifyListeners();
  }

  /// Publishes candidate-only REST grade associations for provisional display.
  ///
  /// The association resolver applies the conservative name/period rules. Its
  /// candidate section id is kept outside [_gradeSubjects] and outside the
  /// exact identity resolver. Empty REST records and sections already resolved
  /// by classic SIGAA are never published.
  void _publishProvisionalAssociations({
    required List<RestGradeRecord> records,
    required List<GradeScrapeSection> sections,
    required Set<String> classicResolved,
    required int request,
    required int epoch,
  }) {
    if (!_isCurrentGradesOp(request, epoch)) return;
    final associations = matchRestGradesToProvisionalCandidates(
      records: records,
      sections: sections,
    );
    final publishable = <ProvisionalGradeAssociation>[];
    for (final association in associations) {
      final sectionId = association.candidateSectionId;
      if (classicResolved.contains(sectionId)) continue;
      final existing = _gradeSubjectFor(sectionId);
      // A canonical component (classic or explicitly identified REST data)
      // already owns this section. A failure-only row does not: the candidate
      // remains visible beside that failure until classic succeeds.
      if (existing != null && existing.component != null) continue;
      publishable.add(association);
    }

    _provisionalGradeAssociations
      ..clear()
      ..addAll(publishable);
    notifyListeners();
  }

  /// Removes the candidate presentation for a section resolved by classic
  /// SIGAA. The caller owns notification so the replacement can be published
  /// atomically with the canonical classic row.
  bool _removeProvisionalAssociation(String courseSectionId) {
    final before = _provisionalGradeAssociations.length;
    _provisionalGradeAssociations.removeWhere(
      (association) => association.candidateSectionId == courseSectionId,
    );
    return _provisionalGradeAssociations.length != before;
  }

  Future<void> _runGradesLoad({
    required int request,
    required int epoch,
  }) async {
    final classicResolved = <String>{};
    List<CourseSection>? mappedSections;
    List<GradeScrapeSection>? candidateSections;
    List<RestGradeRecord>? restRecords;
    MappedApiGrades? mappedRest;
    var restApplied = false;
    final sessionEpoch = _sessionEpoch;
    bool cacheCurrent() => sessionEpoch == _sessionEpoch && _isCurrentGradesOp(request, epoch);
    final cachePassFuture = _beginCachedGradesRefresh(isCurrent: cacheCurrent);
    // Subject cache writes launched from the grade callbacks, drained before
    // the cached pass settles so a failed write is never reported fresh.
    final cacheWriteFutures = <Future<bool>>[];
    var cacheSucceededAll = true;
    String? cacheErrorKind;
    var cacheAuthRequired = false;

    void applyRestGrades() {
      if (restApplied) return;
      final sections = mappedSections;
      final candidateSectionList = candidateSections;
      final records = restRecords;
      if (sections == null || candidateSectionList == null || records == null) {
        return;
      }
      if (!_isCurrentGradesOp(request, epoch)) return;
      restApplied = true;
      final mapped = mapRestGradesToSections(
        records: records,
        sections: sections,
      );
      mappedRest = mapped;
      _publishProvisionalGrades(
        mapped: mapped,
        sections: sections,
        classicResolved: classicResolved,
        request: request,
        epoch: epoch,
      );
      _publishProvisionalAssociations(
        records: records,
        sections: candidateSectionList,
        classicResolved: classicResolved,
        request: request,
        epoch: epoch,
      );
    }

    // Start the REST request immediately so it runs alongside classic listing
    // and report scraping, never behind the slowest source.
    final restApi = _api;
    final restStudentId = studentId;
    final restFuture = restApi != null && restStudentId != null
        ? _fetchRestGradeRecords(
            restApi,
            restStudentId,
            request: request,
            epoch: epoch,
          )
        : Future<List<RestGradeRecord>?>.value(null);
    unawaited(
      restFuture.then((records) {
        if (records == null) return;
        if (!_isCurrentGradesOp(request, epoch) || !identical(_api, restApi)) {
          return;
        }
        restRecords = records;
        applyRestGrades();
      }),
    );

    try {
      final api = createClassicApi();

      // Captured before loading only so a failed subject can be remembered for
      // a single-subject resume. Subject identity never depends on it.
      List<CourseSection>? currentSections;
      if (classicContent.courses != null) {
        currentSections = classicContent.courses;
      }

      final result = await api.gradeComponents(
        prioritizeSections: (sections, scrapeSections) async {
          if (!_isCurrentGradesOp(request, epoch)) {
            return sections.map((s) => s.courseSectionId).toList();
          }
          // Classic has just published the complete current section list and
          // its period metadata. Publish exact REST records and conservative
          // candidate-only associations now if REST is already available, then
          // prioritize courses whose API data is missing/incomplete. Never
          // wait on REST here, so a slow API cannot delay classic scraping.
          if (mappedSections == null) {
            mappedSections = sections;
            candidateSections = scrapeSections;
            applyRestGrades();
          }
          if (!_isCurrentGradesOp(request, epoch)) {
            return sections.map((s) => s.courseSectionId).toList();
          }
          final records = restRecords;
          if (records == null) {
            return sections.map((s) => s.courseSectionId).toList();
          }
          final mapped =
              mappedRest ?? mapRestGradesToSections(records: records, sections: sections);
          final hints = matchRestGradesToScrapeCandidates(
            records: records,
            sections: scrapeSections,
          );
          return prioritizeClassicSections(
            sections: scrapeSections,
            mapped: mapped,
            hints: hints,
          );
        },
        onProgress: (progress) {
          if (!_isCurrentGradesOp(request, epoch)) return;
          gradesProgress = progress;
          notifyListeners();
        },
        onGradeLoaded: (courseSectionId, grade) {
          if (!_isCurrentGradesOp(request, epoch)) return;
          classicResolved.add(courseSectionId);
          // A successful classic report is authoritative. Remove the candidate
          // presentation before publishing the canonical row so no duplicate or
          // mixed-provenance card can appear.
          _removeProvisionalAssociation(courseSectionId);

          // The API delivers SIGAA's own idTurma, so the subject is keyed by
          // identity even when the course list has not been loaded yet.
          // Classic data supersedes any provisional REST row in place.
          _updateSubjectState(
            courseSectionId,
            component: grade,
            error: null,
            source: GradeSource.sigaaClassic,
            retrying: false,
            retryAttempt: 0,
            description: grade.description,
          );
          _syncGradesFromSubjects();
          notifyListeners();
          // Record to persistent cache (classic scrape only). The write is
          // tracked so the pass settles only after every subject write
          // finishes, and a failed write counts against cached completeness
          // instead of being swallowed.
          cacheWriteFutures.add(
            cachePassFuture.then((pass) async {
              if (pass == null || !cacheCurrent()) return true;
              return _recordGradeToCache(
                courseSectionId,
                grade.description,
                grade,
                scope: pass.scope,
                isCurrent: cacheCurrent,
              );
            }),
          );
        },
        onSubjectEmpty: (courseSectionId, description) {
          if (!_isCurrentGradesOp(request, epoch)) return;
          classicResolved.add(courseSectionId);
          var changed = _removeProvisionalAssociation(courseSectionId);
          final existing = _gradeSubjectFor(courseSectionId);
          // Classic has authoritatively confirmed there is no grade report for
          // this section. Drop an unverified provisional value, but keep a
          // previously classic-verified fallback untouched (recovery contract).
          if (existing != null &&
              existing.source == GradeSource.apiProvisional &&
              existing.component != null) {
            _updateSubjectState(
              courseSectionId,
              component: null,
              error: null,
              source: null,
              description: description,
            );
            _syncGradesFromSubjects();
            changed = true;
          }
          if (changed) notifyListeners();
          // Record empty result to persistent cache (classic scrape only),
          // tracked like the loaded-grade writes above.
          cacheWriteFutures.add(
            cachePassFuture.then((pass) async {
              if (pass == null || !cacheCurrent()) return true;
              return _recordGradeEmptyToCache(
                courseSectionId,
                description,
                scope: pass.scope,
                isCurrent: cacheCurrent,
              );
            }),
          );
        },
        onSubjectFailed: (failure) {
          if (!_isCurrentGradesOp(request, epoch)) return;
          cacheSucceededAll = false;
          cacheErrorKind ??= failure.kind.name;
          if (failure.kind == ClassicGradeFailureKind.sessionExpired) {
            cacheAuthRequired = true;
          }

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
          // destroy valid cached/provisional data.
          _updateSubjectState(
            courseSectionId,
            error: failure.error,
            retrying: false,
            retryAttempt: 0,
            description: failure.description,
          );

          // If sessionExpired, trigger session recovery
          if (failure.kind == ClassicGradeFailureKind.sessionExpired && !failure.cancelled) {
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
      _syncGradesFromSubjects();
      _gradesLoaded = true;
      appLog('grades: loaded ${result.length} class reports');
    } on ClassicNeedsRelinkException catch (error) {
      if (!_isCurrentGradesOp(request, epoch)) return;
      cacheSucceededAll = false;
      cacheAuthRequired = true;
      cacheErrorKind ??= 'authRequired';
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
      // Candidate-only rows have no canonical component yet. Attach the classic
      // failure to their candidate subject so the UI can show both the
      // provisional API value and the authoritative scrape failure.
      for (final association in _provisionalGradeAssociations) {
        final subject = _gradeSubjectFor(association.candidateSectionId);
        if (subject != null && (subject.component != null || subject.error != null)) {
          continue;
        }
        _updateSubjectState(
          association.candidateSectionId,
          error: error,
          retrying: false,
          retryAttempt: 0,
          description: association.candidateDescription,
        );
      }

      // Trigger session recovery
      unawaited(requestSessionRecovery());
    } catch (error) {
      if (!_isCurrentGradesOp(request, epoch)) return;
      cacheSucceededAll = false;
      cacheErrorKind ??= error.runtimeType.toString();
      gradesError = error;
      _gradesLoaded = false;
      appLog('grades: failed (${error.runtimeType})');
    } finally {
      final cachePass = await cachePassFuture;
      final currentOperation = request == _gradesRequest && epoch == _gradesEpoch;
      if (currentOperation) {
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
        }
      }
      // Settle every subject write BEFORE the cached pass: a failed write
      // must count against cached completeness and keep the complete-pass
      // timestamp from advancing, mirroring the manual sync path. A stale or
      // superseded pass still releases only its own marker; its writes are
      // already rejected by cacheCurrent().
      final writeResults = await Future.wait(cacheWriteFutures);
      if (cacheSucceededAll && writeResults.contains(false)) {
        cacheSucceededAll = false;
        cacheErrorKind ??= 'writeFailed';
      }
      await _finishCachedGradesRefresh(
        cachePass,
        sessionEpoch: sessionEpoch,
        succeededAll: cacheSucceededAll,
        // Live reports and authoritative empty results count even when a
        // cache write fails. Retained grades do not count.
        anySucceeded: classicResolved.isNotEmpty,
        currentSectionIds: mappedSections?.map((section) => section.courseSectionId).toSet(),
        errorKind: cacheErrorKind,
        authRequired: cacheAuthRequired,
        isCurrent: cacheCurrent,
      );
      if (currentOperation && !_isDisposed) notifyListeners();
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
        final api = createClassicApi();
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

        // A successful single-subject classic retry is authoritative and
        // replaces any candidate-only presentation for the same section.
        _removeProvisionalAssociation(courseSectionId);

        // Success: update subject state and grades list. The previous component
        // is captured first so the aggregated list is updated in place by
        // identity — never by display name, which another section may share.
        final previousComponent = _subjectComponent(courseSectionId);
        _updateSubjectState(
          courseSectionId,
          component: grade,
          error: null,
          source: GradeSource.sigaaClassic,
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

        // A single-subject classic retry records only that subject; it never
        // marks the whole grades resource complete.
        unawaited(
          _recordGradeToCache(
            courseSectionId,
            grade.description,
            grade,
            isCurrent: () => _isCurrentGradesOp(request, epoch),
          ),
        );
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

  ApiClient _createApiClient(Session session) {
    late final ApiClient api;
    api = ApiClient(
      auth: _auth,
      session: session,
      client: _client,
      healthObserver: _scopedHealthObserver(),
      reauthenticate: (expired) => _renewPrimarySession(api, expired),
    );
    return api;
  }

  /// Automatically logs in again with the saved credentials when the primary
  /// meu IFSC session expires. Concurrent callers share one attempt; logout,
  /// account switches, missing credentials, and rejected passwords stop it.
  Future<Session> _renewPrimarySession(ApiClient caller, Session expired) {
    if (!identical(_api, caller)) {
      return Future<Session>.error(
        AuthException(
          friendlyMessage(AuthFailure.sessionExpired),
          kind: AuthFailure.sessionExpired,
          hop: 'reauth',
          cause: 'stale api client',
        ),
      );
    }
    final inFlight = _primaryReauthInFlight;
    if (inFlight != null) return inFlight;

    final completer = Completer<Session>();
    final future = completer.future;
    _primaryReauthInFlight = future;
    unawaited(() async {
      final epoch = _sessionEpoch;
      String? attemptedRecord;
      bool attemptCurrent() =>
          epoch == _sessionEpoch && identical(_api, caller) && _logoutInFlight == null;
      try {
        if (_logoutInFlight != null) {
          throw AuthException(
            friendlyMessage(AuthFailure.sessionExpired),
            kind: AuthFailure.sessionExpired,
            hop: 'reauth',
            cause: 'logout in progress',
          );
        }
        final expectedRecord = await SessionRecordStore.exclusive(
          (prefs) async => prefs.getString(_kToken),
        );
        if (expectedRecord == null) {
          throw AuthException(
            friendlyMessage(AuthFailure.sessionExpired),
            kind: AuthFailure.sessionExpired,
            hop: 'reauth',
            cause: 'no saved session',
          );
        }
        if (_reauthBlockedRecord == expectedRecord) {
          throw AuthException(
            friendlyMessage(AuthFailure.badCredentials),
            kind: AuthFailure.badCredentials,
            hop: 'reauth',
            cause: 'previous saved-credential login failed',
          );
        }
        attemptedRecord = expectedRecord;
        appLog('reauth: primary session expired; using saved credentials');
        final renewed = await reauthenticateSavedSession(
          expectedRecord: expectedRecord,
          auth: _auth,
          credentialsStore: _classicCredentials,
          isCurrent: attemptCurrent,
        );
        if (!attemptCurrent()) {
          throw AuthException(
            friendlyMessage(AuthFailure.sessionExpired),
            kind: AuthFailure.sessionExpired,
            hop: 'reauth',
            cause: 'session changed during reauthentication',
          );
        }
        caller.session = renewed;
        _session = renewed;
        _reauthBlockedRecord = null;
        appLog('reauth: primary session restored');
        if (!_isDisposed) notifyListeners();
        if (!completer.isCompleted) completer.complete(renewed);
      } on AuthException catch (error) {
        if (error.kind == AuthFailure.badCredentials || error.kind == AuthFailure.sessionExpired) {
          // Only remember a failure that belongs to the still-current attempt.
          // A superseded attempt (logout/restore/record rotation) must not
          // block automatic reauthentication for the next valid session.
          if (attemptedRecord != null && attemptCurrent()) {
            try {
              final current = await SessionRecordStore.exclusive(
                (prefs) async => prefs.getString(_kToken),
              );
              if (current != null &&
                  (error.kind == AuthFailure.badCredentials || current == attemptedRecord)) {
                _reauthBlockedRecord = current;
              }
            } catch (_) {
              // Blocking is an optimization; failure classification remains.
            }
          }
        }
        appLog('reauth: failed (${error.kind.name})');
        if (!completer.isCompleted) completer.completeError(error);
      } catch (error, stackTrace) {
        appLog('reauth: failed (${error.runtimeType})');
        if (!completer.isCompleted) {
          completer.completeError(error, stackTrace);
        }
      } finally {
        if (identical(_primaryReauthInFlight, future)) {
          _primaryReauthInFlight = null;
        }
      }
    }());
    return future;
  }

  Future<String?> _persistIfCurrent({
    required int epoch,
    required ApiClient api,
    String? expectedPersistedRecord,
    bool replaceExisting = false,
    String? accountUsername,
  }) async {
    return SessionRecordStore.exclusive((prefs) async {
      if (epoch != _sessionEpoch || !identical(_api, api)) return null;
      var raw = sessionRecordFor(api.session);
      final previousRaw = prefs.getString(_kToken);
      if (!replaceExisting && previousRaw != expectedPersistedRecord) {
        final latestSession = parseSessionRecord(previousRaw);
        if (latestSession == null || previousRaw == null) {
          throw StateError('The saved session changed unexpectedly.');
        }
        await repairSessionOwnerTransfer(prefs, storedRecord: previousRaw);
        if (epoch != _sessionEpoch || !identical(_api, api)) return null;
        api.session = latestSession;
        _session = latestSession;
        return previousRaw;
      }
      // Carry the account binding across same-account token rotations. New
      // sign-ins provide the authenticated username explicitly and replace
      // any previous account binding.
      final bindingUsername =
          accountUsername ?? (replaceExisting ? null : sessionAccountForRecord(prefs, previousRaw));
      if (replaceExisting && previousRaw != raw) {
        await prefs.remove(sessionAccountBindingKey);
        await prefs.remove(sessionOwnerKey);
        await prefs.remove(sessionOwnerTransferKey);
        await prefs.reload();
        if (prefs.getString(sessionOwnerKey) != null ||
            prefs.getString(sessionOwnerTransferKey) != null) {
          throw StateError('Previous widget ownership could not be cleared.');
        }
      }

      var persistedRaw = previousRaw;
      while (true) {
        if (epoch != _sessionEpoch || !identical(_api, api)) return null;
        if (!replaceExisting && persistedRaw != null && persistedRaw != raw) {
          await repairSessionOwnerTransfer(prefs, storedRecord: persistedRaw);
          if (epoch != _sessionEpoch || !identical(_api, api)) return null;
          await prepareSessionOwnerTransfer(
            prefs,
            previousRecord: persistedRaw,
            nextRecord: raw,
          );
          if (epoch != _sessionEpoch || !identical(_api, api)) return null;
        }

        final latestAfterWrite = sessionRecordFor(api.session);
        if (latestAfterWrite != raw) {
          raw = latestAfterWrite;
          continue;
        }

        // Bind before publishing the session so a crash between the writes
        // disables automatic reauthentication rather than authorizing the
        // wrong account.
        final bindingWrote = bindingUsername == null
            ? await prefs.remove(sessionAccountBindingKey)
            : await writeSessionAccountBinding(prefs, raw, bindingUsername);
        if (!bindingWrote) {
          throw StateError('The session account binding could not be saved.');
        }
        final wrote = await prefs.setString(_kToken, raw);
        if (!wrote) {
          await prefs.reload();
          if (epoch != _sessionEpoch || !identical(_api, api)) return null;
          if (prefs.getString(_kToken) != raw) {
            if (persistedRaw != null && bindingUsername != null) {
              await writeSessionAccountBinding(
                prefs,
                persistedRaw,
                bindingUsername,
              );
            }
            throw StateError('The session record could not be saved.');
          }
        }

        persistedRaw = raw;
        await repairSessionOwnerTransfer(prefs, storedRecord: raw);
        if (epoch != _sessionEpoch || !identical(_api, api)) return null;
        if (prefs.getString(_kToken) != raw) {
          throw StateError('The session record changed while it was saved.');
        }

        final latestRaw = sessionRecordFor(api.session);
        if (latestRaw != raw) {
          raw = latestRaw;
          continue;
        }
        _session = api.session;
        return raw;
      }
    });
  }

  void _recordWidgetCleanup(TodayWidgetClearResult result) {
    widgetCleanupError = result.widgetError;
    widgetCleanupStatus = result.widgetError == null
        ? WidgetCleanupStatus.idle
        : WidgetCleanupStatus.failed;
    _widgetCleanupNeedsSessionRemoval = false;
    _widgetCleanupExpectedSessionRecord = null;
    _widgetCleanupChecksExpectedSession = true;
    if (result.widgetError != null) {
      appLog('widget cleanup failed (${result.widgetError.runtimeType})');
    }
  }

  Future<void> _clearWidgetAfterRestore({
    required int epoch,
    required String? expectedSessionRecord,
  }) async {
    try {
      final result = await clearTodayWidget(
        expectedSessionRecord: expectedSessionRecord,
        checkExpectedSession: true,
      );
      if (epoch != _sessionEpoch || !result.sessionRemoved) return;
      _recordWidgetCleanup(result);
      notifyListeners();
    } catch (error) {
      if (epoch != _sessionEpoch) return;
      widgetCleanupStatus = WidgetCleanupStatus.failed;
      widgetCleanupError = error;
      _widgetCleanupNeedsSessionRemoval = true;
      _widgetCleanupExpectedSessionRecord = expectedSessionRecord;
      _widgetCleanupChecksExpectedSession = true;
      appLog('restore: widget clear failed (${error.runtimeType})');
      notifyListeners();
    }
  }

  Future<void> retryWidgetCleanup() async {
    if ((status != AppStatus.loggedOut &&
            status != AppStatus.error &&
            status != AppStatus.logoutCleanupFailed) ||
        widgetCleanupStatus != WidgetCleanupStatus.failed ||
        _logoutInFlight != null) {
      return;
    }
    final epoch = _sessionEpoch;
    final transition = Completer<_LogoutOutcome>();
    late final Future<_LogoutOutcome> trackedTransition;
    trackedTransition = transition.future.whenComplete(() {
      if (identical(_logoutInFlight, trackedTransition)) {
        _logoutInFlight = null;
      }
    });
    _logoutInFlight = trackedTransition;
    final needsSessionRemoval = _widgetCleanupNeedsSessionRemoval;
    final expectedSessionRecord = _widgetCleanupExpectedSessionRecord;
    final checkExpectedSession = _widgetCleanupChecksExpectedSession;
    widgetCleanupStatus = WidgetCleanupStatus.pending;
    widgetCleanupError = null;
    notifyListeners();
    var outcome = _LogoutOutcome.completed;

    try {
      final result = await clearTodayWidget(
        expectedSessionRecord: expectedSessionRecord,
        checkExpectedSession: checkExpectedSession,
        removeSession: needsSessionRemoval,
      );
      if (epoch != _sessionEpoch) {
        outcome = _LogoutOutcome.sessionChanged;
        return;
      }
      if (result.sessionRemoved) {
        _recordWidgetCleanup(result);
        if (needsSessionRemoval) {
          status = credentialCleanupStatus == CredentialCleanupStatus.failed
              ? AppStatus.logoutCleanupFailed
              : AppStatus.loggedOut;
          detail = '';
          failure = null;
        }
      } else {
        widgetCleanupStatus = WidgetCleanupStatus.idle;
        widgetCleanupError = null;
        _widgetCleanupNeedsSessionRemoval = false;
        _widgetCleanupExpectedSessionRecord = null;
        _widgetCleanupChecksExpectedSession = true;
        outcome = _LogoutOutcome.sessionChanged;
        if (checkExpectedSession) unawaited(restore());
      }
    } catch (error) {
      if (epoch != _sessionEpoch) {
        outcome = _LogoutOutcome.sessionChanged;
        return;
      }
      widgetCleanupStatus = WidgetCleanupStatus.failed;
      widgetCleanupError = error;
      outcome = _LogoutOutcome.sessionRemovalFailed;
      appLog('widget cleanup retry failed (${error.runtimeType})');
    } finally {
      if (epoch == _sessionEpoch) notifyListeners();
      transition.complete(outcome);
    }
  }

  /// Deletes classic link/photo preferences and secure-storage credentials.
  ///
  /// Serialized with credential saves so a stale login cannot repopulate them
  /// after cleanup. Returns the first failure without logging sensitive data.
  Future<Object?> _clearClassicLocalData({required int epoch}) async {
    final previousOperation = _classicCredentialsQueue;
    final completed = Completer<void>();
    _classicCredentialsQueue = completed.future;
    Object? cleanupError;
    try {
      if (previousOperation != null) await previousOperation;
      if (epoch != _sessionEpoch) return null;
      // Resolve the account cache scope before credentials are cleared —
      // independent of cache initialization state, so a logout from a process
      // that never hydrated can still identify (and then delete) the data.
      // The CURRENT account's credentials win: a stale handoff from a
      // previous failed logout must never redirect this account's deletion.
      String? signOutScope;
      var credentialsReadFailed = false;
      try {
        final credentials = await _classicCredentials.read();
        if (credentials != null) {
          signOutScope = classicCacheAccountScope(credentials.username);
          _classicCacheScope = signOutScope;
        } else {
          // Retry path: credentials were already cleared by a previous attempt
          // of THIS signed-out session. The handoff is cleared on any new
          // login/restore, so it can never stand in for another account.
          signOutScope = _pendingClassicCacheDeletionScope;
        }
      } catch (error) {
        credentialsReadFailed = true;
        appLog('logout: could not resolve cache scope (${error.runtimeType})');
        // A failed read is never evidence that an older pending deletion
        // belongs to the current account. Only a scope already resolved reliably
        // for this session may be used.
        signOutScope = _classicCacheScope;
      }
      if (signOutScope == null && credentialsReadFailed) {
        // A failed read is not an absent record: erasing the credentials now
        // could destroy the only identifier of a cache that still has to be
        // deleted. Keep them and fail retryably.
        return StateError('could not resolve the classic account for cleanup');
      }
      if (signOutScope != null) {
        // Durably record the deletion obligation BEFORE removing the
        // credentials/preferences that identify the account, so the cleanup
        // survives process death and no longer depends on cache init. An
        // unconfirmed write (exception or false setter result) must not let
        // the cleanup erase the only account identifier.
        final recorded = await _addPendingCacheDeletionScope(signOutScope);
        if (!recorded) {
          return StateError(
            'could not record the classic cache deletion obligation',
          );
        }
      }
      try {
        await classicData.clearSession();
      } catch (error) {
        appLog('logout: could not clear browser session (${error.runtimeType})');
        return error;
      }
      if (epoch != _sessionEpoch) return null;
      try {
        final prefs = await SharedPreferences.getInstance();
        final linkedRemoved = await prefs.remove(_kClassicLinked);
        final photoRemoved = await prefs.remove(_kClassicPhoto);
        // Owner-bound background authorization and automatic primary
        // reauthentication must die with the explicit logout.
        final ownerRemoved = await prefs.remove(classicLinkOwnerPreferenceKey);
        final bindingRemoved = await prefs.remove(sessionAccountBindingKey);
        if (!linkedRemoved || !photoRemoved || !ownerRemoved || !bindingRemoved) {
          throw StateError('The classic link preferences were not removed.');
        }
      } catch (error) {
        cleanupError = error;
        appLog(
          'logout: could not clear portal link prefs (${error.runtimeType})',
        );
      }
      try {
        await _classicCredentials.clear();
      } catch (error) {
        cleanupError ??= error;
        appLog(
          'logout: could not clear portal credentials (${error.runtimeType})',
        );
      }
      try {
        await _deleteClassicCacheForAccount(epoch, signOutScope);
      } catch (error) {
        cleanupError ??= error;
        appLog(
          'logout: could not clear classic cache (${error.runtimeType})',
        );
      }
    } finally {
      completed.complete();
    }
    return cleanupError;
  }

  Future<void> retryCredentialCleanup() async {
    if (credentialCleanupStatus != CredentialCleanupStatus.failed ||
        _logoutInFlight != null ||
        (status != AppStatus.loggedOut &&
            status != AppStatus.error &&
            status != AppStatus.logoutCleanupFailed)) {
      return;
    }
    final epoch = _sessionEpoch;
    final transition = Completer<_LogoutOutcome>();
    late final Future<_LogoutOutcome> trackedTransition;
    trackedTransition = transition.future.whenComplete(() {
      if (identical(_logoutInFlight, trackedTransition)) {
        _logoutInFlight = null;
      }
    });
    _logoutInFlight = trackedTransition;
    credentialCleanupStatus = CredentialCleanupStatus.pending;
    credentialCleanupError = null;
    notifyListeners();
    var outcome = _LogoutOutcome.completed;
    try {
      final error = await _clearClassicLocalData(epoch: epoch);
      if (epoch != _sessionEpoch) {
        // The session changed while the retry ran; the pending state belongs
        // to a session that no longer exists.
        credentialCleanupStatus = CredentialCleanupStatus.idle;
        credentialCleanupError = null;
        outcome = _LogoutOutcome.sessionChanged;
        return;
      }
      if (error == null) {
        credentialCleanupStatus = CredentialCleanupStatus.idle;
        credentialCleanupError = null;
        if (status == AppStatus.logoutCleanupFailed) {
          status = AppStatus.loggedOut;
          detail = '';
          failure = null;
        }
      } else {
        credentialCleanupStatus = CredentialCleanupStatus.failed;
        credentialCleanupError = error;
        outcome = _LogoutOutcome.credentialRemovalFailed;
        if (status == AppStatus.loggedOut) {
          status = AppStatus.logoutCleanupFailed;
          detail = '';
          failure = null;
        }
      }
    } finally {
      if (epoch == _sessionEpoch) notifyListeners();
      transition.complete(outcome);
    }
  }

  void _fail(AuthFailure kind, String technicalDetail) {
    status = AppStatus.error;
    failure = kind;
    detail = technicalDetail;
    notifyListeners();
  }

  Future<void> logout() async {
    final outcome = await _beginLogout();
    if (outcome == _LogoutOutcome.sessionChanged) {
      await _beginLogout();
    }
  }

  Future<_LogoutOutcome> _beginLogout({
    String? expectedSessionRecord,
    bool checkExpectedSession = false,
  }) {
    final pendingLogout = _logoutInFlight;
    if (pendingLogout != null) return pendingLogout;

    final epoch = ++_sessionEpoch;
    _reauthBlockedRecord = null;
    _primaryReauthInFlight = null;
    final logout = _performLogout(
      epoch,
      expectedSessionRecord: expectedSessionRecord,
      checkExpectedSession: checkExpectedSession,
    );
    late final Future<_LogoutOutcome> trackedLogout;
    trackedLogout = logout.whenComplete(() {
      if (identical(_logoutInFlight, trackedLogout)) {
        _logoutInFlight = null;
      }
    });
    _logoutInFlight = trackedLogout;
    return trackedLogout;
  }

  Future<_LogoutOutcome> _performLogout(
    int epoch, {
    String? expectedSessionRecord,
    bool checkExpectedSession = false,
  }) async {
    // Cancel any pending recovery so a late completion cannot publish ready
    // or write grades. Invalidate grade callbacks before cleanup can await.
    _api = null;
    _session = null;
    _invalidateGrades(clearGrades: true);
    _classicRecovery.cancel();
    _recoveryEpisodeBudget = 0;
    _failedSubjectSections.clear();
    _resetServiceHealthTraffic();
    // Drop the link identity FIRST: every classic recorder/refresh guard
    // checks `classicLinked`, so a content callback that starts while logout
    // is still cleaning up cannot resolve the departing account's scope and
    // recreate its cache after deletion. The published status below is
    // unchanged.
    classicLinked = false;
    classicPhotoUrl = null;
    _viewingCachedData = false;
    _needsRelinkSeen = false;

    if (!checkExpectedSession) {
      widgetCleanupStatus = WidgetCleanupStatus.pending;
      widgetCleanupError = null;
    }
    Object? sessionClearError;
    try {
      final result = await clearTodayWidget(
        expectedSessionRecord: expectedSessionRecord,
        checkExpectedSession: checkExpectedSession,
      );
      if (!result.sessionRemoved) {
        if (checkExpectedSession) return _LogoutOutcome.sessionChanged;
        throw StateError('The saved session was not removed.');
      }
      widgetCleanupStatus = WidgetCleanupStatus.pending;
      widgetCleanupError = null;
      _recordWidgetCleanup(result);
    } catch (error) {
      sessionClearError = error;
      widgetCleanupStatus = WidgetCleanupStatus.failed;
      widgetCleanupError = error;
      _widgetCleanupNeedsSessionRemoval = true;
      _widgetCleanupExpectedSessionRecord = expectedSessionRecord;
      _widgetCleanupChecksExpectedSession = checkExpectedSession;
      final detail = error is PlatformException
          ? '${error.code}${error.message == null ? '' : ': ${error.message}'}'
          : error.runtimeType.toString();
      appLog('logout: session revocation failed ($detail)');
    }
    credentialCleanupStatus = CredentialCleanupStatus.pending;
    credentialCleanupError = null;
    final credentialClearError = await _clearClassicLocalData(epoch: epoch);
    if (credentialClearError == null) {
      credentialCleanupStatus = CredentialCleanupStatus.idle;
      credentialCleanupError = null;
    } else {
      credentialCleanupStatus = CredentialCleanupStatus.failed;
      credentialCleanupError = credentialClearError;
    }
    userProfile = null;
    enrollments = const [];
    schedule = const [];
    grades = const [];
    classicContent.invalidateAll();
    _classicCacheStatus = const ClassicCacheStatus(
      phase: ClassicSyncPhase.idle,
      hasCachedData: false,
      stale: true,
    );
    _classicSyncProgress = null;
    // Link identity was already dropped at the start of the logout; keep the
    // assignments here as the authoritative pre-cleanup-state reset.
    _needsRelinkSeen = false;
    classicLinked = false;
    classicPhotoUrl = null;
    if (epoch != _sessionEpoch) return _LogoutOutcome.sessionChanged;
    ui.resetNavigation();
    if (epoch != _sessionEpoch) return _LogoutOutcome.sessionChanged;
    if (sessionClearError == null && credentialClearError == null) {
      appLog('logout: session ended');
      status = AppStatus.loggedOut;
      detail = '';
      failure = null;
    } else if (sessionClearError == null) {
      appLog('logout: credential cleanup failed');
      status = AppStatus.logoutCleanupFailed;
      detail = '';
      failure = null;
    } else {
      status = AppStatus.error;
      detail = 'Could not clear the saved session.';
      failure = AuthFailure.unknown;
    }
    notifyListeners();
    unawaited(synchronizeTodayWidgetBackgroundRefresh());
    unawaited(synchronizeClassicCacheBackgroundRefresh());
    if (sessionClearError != null) {
      return _LogoutOutcome.sessionRemovalFailed;
    }
    if (credentialClearError != null) {
      return _LogoutOutcome.credentialRemovalFailed;
    }
    return _LogoutOutcome.completed;
  }

  @override
  void dispose() {
    _isDisposed = true;
    classicData.removeListener(classicDataStateChanged);
    _classicRecovery.removeListener(_onRecoveryStateChanged);
    serviceHealth.removeListener(notifyListeners);
    serviceHealth.dispose();
    updateController.removeListener(notifyListeners);
    updateController.dispose();
    classicContent.dispose();
    classicData.dispose();
    super.dispose();
  }
}

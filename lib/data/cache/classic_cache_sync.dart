/// Synchronization service over classic SIGAA scraping and the persistent
/// classic cache.
///
/// This file only ever receives parsed models returned by [ClassicApi] (which
/// reads through a classic [ClassicHtmlSource]). REST/API data has no path into
/// it by construction.
library;

import 'dart:async';

import 'package:spigaa/core/contracts/classic_exceptions.dart';
import 'package:spigaa/core/models/classic.dart';
import 'package:spigaa/core/models/grades.dart';
import 'package:spigaa/data/cache/classic_academic_cache.dart';
import 'package:spigaa/data/cache/classic_cache_codec.dart';
import 'package:spigaa/data/cache/classic_cache_schema.dart';
import 'package:spigaa/data/classic/classic_api.dart';

/// Synthetic account-level entry key holding the overall last sync outcome.
const String classicCacheSummaryKey = 'syncSummary';

/// User-visible synchronization state.
enum ClassicSyncPhase {
  /// Nothing cached and no attempt yet.
  idle,

  /// A classic scrape is running.
  refreshing,

  /// Last attempt succeeded for all requested resources.
  success,

  /// Some resources/subjects succeeded, others failed or were skipped.
  partial,

  /// Last attempt failed (known-good cached data is preserved).
  failed,

  /// SIGAA requires the user to re-link / interact in the foreground.
  authRequired,
}

class ClassicCacheStatus {
  const ClassicCacheStatus({
    required this.phase,
    required this.hasCachedData,
    required this.stale,
    this.lastAttemptAt,
    this.lastSuccessAt,
    this.lastOutcome,
    this.refreshRunning = false,
    this.errorKind,
    this.recentChanges = const [],
  });

  final ClassicSyncPhase phase;
  final bool hasCachedData;
  final bool stale;
  final DateTime? lastAttemptAt;
  final DateTime? lastSuccessAt;
  final ClassicCacheOutcome? lastOutcome;
  final bool refreshRunning;
  final String? errorKind;
  final List<ClassicCacheChange> recentChanges;

  ClassicCacheStatus copyWith({
    ClassicSyncPhase? phase,
    bool? hasCachedData,
    bool? stale,
    DateTime? lastAttemptAt,
    DateTime? lastSuccessAt,
    ClassicCacheOutcome? lastOutcome,
    bool? refreshRunning,
    String? errorKind,
    List<ClassicCacheChange>? recentChanges,
  }) => ClassicCacheStatus(
    phase: phase ?? this.phase,
    hasCachedData: hasCachedData ?? this.hasCachedData,
    stale: stale ?? this.stale,
    lastAttemptAt: lastAttemptAt ?? this.lastAttemptAt,
    lastSuccessAt: lastSuccessAt ?? this.lastSuccessAt,
    lastOutcome: lastOutcome ?? this.lastOutcome,
    refreshRunning: refreshRunning ?? this.refreshRunning,
    errorKind: errorKind ?? this.errorKind,
    recentChanges: recentChanges ?? this.recentChanges,
  );
}

class ClassicSyncResult {
  const ClassicSyncResult({
    required this.skipped,
    required this.status,
    required this.snapshot,
    required this.changedResources,
  });

  final bool skipped;
  final ClassicCacheStatus status;
  final ClassicCacheSnapshot? snapshot;
  final List<String> changedResources;
}

class ClassicAcademicSyncService {
  ClassicAcademicSyncService({
    required this.cache,
    DateTime Function()? clock,
    this.freshnessTtl = const Duration(hours: 6),
  }) : _clock = clock ?? DateTime.now;

  final ClassicAcademicCache cache;
  final DateTime Function() _clock;
  final Duration freshnessTtl;

  DateTime get now => _clock().toUtc();

  Future<bool> _isCurrent(FutureOr<bool> Function()? check) async =>
      await check?.call() ?? true;

  /// Loads cached data for [scope] without touching the network.
  Future<ClassicCacheSnapshot> hydrate(String scope) => cache.read(scope);

  ClassicCacheStatus statusFromSnapshot(
    ClassicCacheSnapshot? snapshot, {
    bool refreshing = false,
    String? errorKind,
  }) {
    if (snapshot == null) {
      return ClassicCacheStatus(
        phase: refreshing ? ClassicSyncPhase.refreshing : ClassicSyncPhase.idle,
        hasCachedData: false,
        stale: true,
        refreshRunning: refreshing,
        errorKind: errorKind,
      );
    }
    final entries = snapshot.entries.values
        .where((entry) => entry.resourceKey != classicCacheSummaryKey)
        .toList();
    final summary = snapshot.entry(classicCacheSummaryKey);
    final hasData = entries.any((entry) => entry.hasData);
    DateTime? lastAttempt;
    DateTime? lastSuccess;
    for (final entry in [...entries, ?summary]) {
      final attempt = entry.lastAttemptAt;
      if (attempt != null && (lastAttempt == null || attempt.isAfter(lastAttempt))) {
        lastAttempt = attempt;
      }
      final success = entry.lastSuccessAt;
      if (success != null && (lastSuccess == null || success.isAfter(lastSuccess))) {
        lastSuccess = success;
      }
    }
    final grades = snapshot.entry(ClassicCacheResource.grades.name);
    final running = refreshing || entries.any((entry) => entry.refreshRunning);
    final stale = lastSuccess == null || now.difference(lastSuccess) > freshnessTtl;
    ClassicSyncPhase phase;
    if (running) {
      phase = ClassicSyncPhase.refreshing;
    } else if (summary?.lastOutcome == ClassicCacheOutcome.authRequired ||
        entries.any(
          (entry) => entry.lastOutcome == ClassicCacheOutcome.authRequired,
        )) {
      phase = ClassicSyncPhase.authRequired;
    } else if (summary?.lastOutcome == ClassicCacheOutcome.partial) {
      phase = ClassicSyncPhase.partial;
    } else if (entries.any(
      (entry) => entry.lastOutcome == ClassicCacheOutcome.failed,
    )) {
      phase = ClassicSyncPhase.failed;
    } else if (entries.any(
          (entry) => entry.lastOutcome == ClassicCacheOutcome.partial,
        ) ||
        grades?.completeness == ClassicCacheCompleteness.partial) {
      phase = ClassicSyncPhase.partial;
    } else if (lastSuccess != null) {
      phase = ClassicSyncPhase.success;
    } else {
      phase = ClassicSyncPhase.idle;
    }
    final errorSource = [
      if (summary?.lastErrorKind != null) summary!,
      ...entries.where((entry) => entry.lastErrorKind != null),
    ];
    for (var i = 0; i + 1 < errorSource.length; i++) {
      for (var j = 0; j + 1 < errorSource.length - i; j++) {
        final a = errorSource[j].lastAttemptAt ??
            DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
        final b = errorSource[j + 1].lastAttemptAt ??
            DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
        if (a.isBefore(b)) {
          final tmp = errorSource[j];
          errorSource[j] = errorSource[j + 1];
          errorSource[j + 1] = tmp;
        }
      }
    }
    return ClassicCacheStatus(
      phase: phase,
      hasCachedData: hasData,
      stale: stale,
      lastAttemptAt: lastAttempt,
      lastSuccessAt: lastSuccess,
      lastOutcome: summary?.lastOutcome ??
          (entries.isEmpty
              ? null
              : entries.reduce((a, b) {
                  final aTime = a.lastAttemptAt ??
                      DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
                  final bTime = b.lastAttemptAt ??
                      DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
                  return aTime.isAfter(bTime) ? a : b;
                }).lastOutcome),
      refreshRunning: running,
      errorKind: errorKind ??
          (errorSource.isEmpty ? null : errorSource.first.lastErrorKind),
      recentChanges: snapshot.recentChanges,
    );
  }

  Map<String, ClassicCacheEntry> _withEntry(
    ClassicCacheSnapshot current,
    ClassicCacheEntry entry,
  ) => {
    for (final existing in current.entries.values)
      if (existing.resourceKey != entry.resourceKey)
        existing.resourceKey: existing,
    entry.resourceKey: entry,
  };

  ClassicCacheEntry _emptyEntry(String resourceKey, {String? courseSectionId}) =>
      ClassicCacheEntry(
        resourceKey: resourceKey,
        courseSectionId: courseSectionId,
        source: classicCacheSource,
        lastAttemptAt: null,
        lastSuccessAt: null,
        lastOutcome: null,
        completeness: ClassicCacheCompleteness.unknown,
        refreshRunning: false,
      );

  /// Records the classic course/section listing (portal "Componente
  /// Curricular" table via `ClassicApi.courseSections()`).
  Future<ClassicCacheWriteResult> recordCourseSections(
    String scope,
    List<CourseSection> sections, {
    FutureOr<bool> Function()? isCurrent,
  }) {
    return cache.mutate(scope, (current) {
      final previous = decodeList<CourseSection>(
        current.dataFor(ClassicCacheResource.courseSections.name)?['sections'],
        decodeCourseSection,
      );
      final encoded = [for (final section in sections) encodeCourseSection(section)];
      final added = previous == null
          ? sections.length
          : sections
                .where(
                  (section) => !previous.any(
                    (old) => old.courseSectionId == section.courseSectionId,
                  ),
                )
                .length;
      final removed = previous == null
          ? 0
          : previous
                .where(
                  (old) => !sections.any(
                    (section) => section.courseSectionId == old.courseSectionId,
                  ),
                )
                .length;
      final timestamp = now;
      final entry = ClassicCacheEntry(
        resourceKey: ClassicCacheResource.courseSections.name,
        courseSectionId: null,
        source: classicCacheSource,
        lastAttemptAt: timestamp,
        lastSuccessAt: timestamp,
        lastOutcome: sections.isEmpty
            ? ClassicCacheOutcome.empty
            : ClassicCacheOutcome.success,
        completeness: ClassicCacheCompleteness.complete,
        refreshRunning: false,
        data: {'sections': encoded},
      );
      return ClassicCacheUpdate(
        entries: _withEntry(current, entry),
        changeDescriptions: {
          entry.resourceKey: added > 0 || removed > 0
              ? 'Sections changed (+$added/-$removed)'
              : 'Sections unchanged',
        },
      );
    }, precondition: (latest) => isCurrent?.call() ?? true);
  }

  /// Marks the grade resource as being refreshed so the UI can show activity.
  Future<ClassicCacheWriteResult> markGradesRefreshStarted(
    String scope, {
    FutureOr<bool> Function()? isCurrent,
  }) {
    return cache.mutate(scope, (current) {
      final existing =
          current.entry(ClassicCacheResource.grades.name) ??
          _emptyEntry(ClassicCacheResource.grades.name);
      final timestamp = now;
      return ClassicCacheUpdate(
        entries: _withEntry(
          current,
          existing.copyWith(
            lastAttemptAt: timestamp,
            refreshRunning: true,
            refreshStartedAt: timestamp,
          ),
        ),
      );
    }, precondition: (latest) => isCurrent?.call() ?? true);
  }

  /// Records one subject's authoritative classic grade result. The merge reads
  /// the latest snapshot under the account lock, so a partial update never
  /// overwrites another subject and never marks the whole resource complete.
  Future<ClassicCacheWriteResult> recordGradeSuccess(
    String scope, {
    required String courseSectionId,
    required String description,
    required GradeComponent component,
    FutureOr<bool> Function()? isCurrent,
  }) {
    return _recordGradeEntry(
      scope,
      courseSectionId: courseSectionId,
      description: description,
      status: GradeEntryStatus.complete,
      componentJson: encodeGradeComponent(component),
      isCurrent: isCurrent,
    );
  }

  /// Records that classic SIGAA authoritatively reported no "Ver Notas" report
  /// for this section.
  Future<ClassicCacheWriteResult> recordGradeEmpty(
    String scope, {
    required String courseSectionId,
    required String description,
    FutureOr<bool> Function()? isCurrent,
  }) {
    return _recordGradeEntry(
      scope,
      courseSectionId: courseSectionId,
      description: description,
      status: GradeEntryStatus.empty,
      componentJson: null,
      isCurrent: isCurrent,
    );
  }

  Future<ClassicCacheWriteResult> _recordGradeEntry(
    String scope, {
    required String courseSectionId,
    required String description,
    required GradeEntryStatus status,
    required Map<String, dynamic>? componentJson,
    FutureOr<bool> Function()? isCurrent,
  }) {
    if (courseSectionId.isEmpty) {
      throw ArgumentError.value(courseSectionId, 'courseSectionId');
    }
    return cache.mutate(scope, (current) {
      final existingEntry = current.entry(ClassicCacheResource.grades.name);
      final subjects = Map<String, CachedGradeEntry>.from(
        decodeGradeEntries(existingEntry?.data),
      );
      final timestamp = now;
      subjects[courseSectionId] = CachedGradeEntry(
        courseSectionId: courseSectionId,
        description: description,
        status: status,
        scrapedAt: timestamp,
        componentJson: componentJson,
      );
      final entry = ClassicCacheEntry(
        resourceKey: ClassicCacheResource.grades.name,
        courseSectionId: null,
        source: classicCacheSource,
        lastAttemptAt: timestamp,
        // Per-subject freshness lives on each subject's `scrapedAt`; the
        // resource-level success timestamp is only advanced when a complete
        // pass finishes (see [finishGradesRefresh]).
        lastSuccessAt: existingEntry?.lastSuccessAt,
        lastOutcome: existingEntry?.lastOutcome,
        completeness:
            existingEntry?.completeness == ClassicCacheCompleteness.complete
            ? ClassicCacheCompleteness.complete
            : ClassicCacheCompleteness.partial,
        refreshRunning: existingEntry?.refreshRunning ?? false,
        refreshStartedAt: existingEntry?.refreshStartedAt,
        lastErrorKind: existingEntry?.lastErrorKind,
        data: encodeGradeEntries(subjects),
      );
      return ClassicCacheUpdate(
        entries: _withEntry(current, entry),
        changeDescriptions: {entry.resourceKey: 'Grades changed for a subject'},
      );
    }, precondition: (latest) => isCurrent?.call() ?? true);
  }

  /// Finishes a grades pass. Only a pass where every current subject succeeded
  /// marks the resource complete and fresh; partial/failed passes keep the
  /// previous known-good data and report the partial outcome.
  Future<ClassicCacheWriteResult> finishGradesRefresh(
    String scope, {
    required bool succeededAll,
    String? errorKind,
    bool authRequired = false,
    FutureOr<bool> Function()? isCurrent,
  }) {
    return cache.mutate(scope, (current) {
      final existing =
          current.entry(ClassicCacheResource.grades.name) ??
          _emptyEntry(ClassicCacheResource.grades.name);
      final timestamp = now;
      final outcome = authRequired
          ? ClassicCacheOutcome.authRequired
          : succeededAll
          ? ClassicCacheOutcome.success
          : (existing.hasData
                ? ClassicCacheOutcome.partial
                : ClassicCacheOutcome.failed);
      final entry = existing.copyWith(
        lastAttemptAt: timestamp,
        lastSuccessAt: succeededAll ? timestamp : existing.lastSuccessAt,
        lastOutcome: outcome,
        completeness: succeededAll
            ? ClassicCacheCompleteness.complete
            : (existing.hasData
                  ? ClassicCacheCompleteness.partial
                  : existing.completeness),
        refreshRunning: false,
        refreshStartedAt: null,
        lastErrorKind: errorKind,
      );
      return ClassicCacheUpdate(
        entries: _withEntry(current, entry),
        changeDescriptions: const {},
      );
    }, precondition: (latest) => isCurrent?.call() ?? true);
  }

  /// Records a single account-scoped classic resource refreshed by [fetch].
  /// On failure the previous known-good data is preserved and only metadata
  /// changes.
  Future<ClassicCacheWriteResult> recordResource<T>(
    String scope, {
    required ClassicCacheResource resource,
    String? courseSectionId,
    required Future<T> Function() fetch,
    required Map<String, dynamic> Function(T value) encode,
    required int Function(T value) itemCount,
    FutureOr<bool> Function()? isCurrent,
  }) async {
    final key = resource.keyFor(courseSectionId);
    final timestamp = now;
    try {
      final value = await fetch();
      final data = encode(value);
      return await cache.mutate(scope, (current) {
        final count = itemCount(value);
        final entry = ClassicCacheEntry(
          resourceKey: key,
          courseSectionId: courseSectionId,
          source: classicCacheSource,
          lastAttemptAt: timestamp,
          lastSuccessAt: timestamp,
          lastOutcome: count == 0
              ? ClassicCacheOutcome.empty
              : ClassicCacheOutcome.success,
          completeness: ClassicCacheCompleteness.complete,
          refreshRunning: false,
          data: data,
        );
        return ClassicCacheUpdate(
          entries: _withEntry(current, entry),
          changeDescriptions: {
            key: count == 0 ? 'No items' : '$count item(s)',
          },
        );
      }, precondition: (latest) => isCurrent?.call() ?? true);
    } catch (error) {
      final errorKind = _errorKind(error);
      final authRequired = error is ClassicNeedsRelinkException;
      await cache.mutate(scope, (current) {
        final existing = current.entry(key) ?? _emptyEntry(key, courseSectionId: courseSectionId);
        final entry = existing.copyWith(
          lastAttemptAt: timestamp,
          lastOutcome: authRequired
              ? ClassicCacheOutcome.authRequired
              : ClassicCacheOutcome.failed,
          lastErrorKind: errorKind,
          refreshRunning: false,
          refreshStartedAt: null,
        );
        return ClassicCacheUpdate(entries: _withEntry(current, entry));
      }, precondition: (latest) => isCurrent?.call() ?? true);
      rethrow;
    }
  }

  String _errorKind(Object error) {
    if (error is ClassicNeedsRelinkException) return 'authRequired';
    if (error is ClassicTimeoutException) return 'timeout';
    if (error is ClassicWrongCourseException) return 'wrongCourse';
    if (error is ClassicFormatException) return 'format';
    if (error is ClassicException) return 'classic';
    return 'unexpected';
  }

  /// Refreshes the classic core resources (sections, grades, summary, portal
  /// news, activities) as one serialized classic operation.
  ///
  /// When [waitForOperationLock] is false (background work) and another classic
  /// operation is running, the sync is skipped without touching the cache.
  Future<ClassicSyncResult> refreshClassicCore({
    required String scope,
    required ClassicApi api,
    FutureOr<bool> Function()? isCurrent,
    bool waitForOperationLock = true,
    Duration operationLockTimeout = const Duration(seconds: 45),
    bool includeSections = true,
    bool includeGrades = true,
    bool includeSummary = true,
    bool includeNews = true,
    bool includeActivities = true,
  }) async {
    var currentSnapshot = true;
    Future<bool> stillCurrent() async {
      final current = await _isCurrent(isCurrent);
      currentSnapshot = current;
      return current;
    }

    Future<ClassicSyncResult> execute() async {
      final changed = <String>[];
      final failures = <String>[];
      var authRequired = false;

      if (includeSections && await stillCurrent()) {
        try {
          final sections = await api.courseSections();
          final result = await recordCourseSections(
            scope,
            sections,
            isCurrent: isCurrent,
          );
          if (result.changed) {
            changed.add(ClassicCacheResource.courseSections.name);
          }
        } catch (error) {
          if (error is ClassicNeedsRelinkException) authRequired = true;
          failures.add(_errorKind(error));
          await _recordFailureOnly(
            scope,
            ClassicCacheResource.courseSections.name,
            errorKind: _errorKind(error),
            authRequired: error is ClassicNeedsRelinkException,
            isCurrent: isCurrent,
          );
        }
      }

      if (includeGrades && await stillCurrent() && !authRequired) {
        await markGradesRefreshStarted(scope, isCurrent: isCurrent);
        var failedSubjects = 0;
        var cancelled = false;
        String? gradeErrorKind;
        final pending = <Future<void>>[];
        try {
          await api.gradeComponents(
            onGradeLoaded: (courseSectionId, grade) {
              pending.add(
                recordGradeSuccess(
                  scope,
                  courseSectionId: courseSectionId,
                  description: grade.description,
                  component: grade,
                  isCurrent: isCurrent,
                ).then((_) {}),
              );
            },
            onSubjectEmpty: (courseSectionId, description) {
              pending.add(
                recordGradeEmpty(
                  scope,
                  courseSectionId: courseSectionId,
                  description: description,
                  isCurrent: isCurrent,
                ).then((_) {}),
              );
            },
            onSubjectFailed: (failure) {
              failedSubjects++;
              if (failure.cancelled) cancelled = true;
              gradeErrorKind ??= failure.kind.name;
            },
            isStale: () => !currentSnapshot,
          );
        } on ClassicNeedsRelinkException catch (error) {
          authRequired = true;
          gradeErrorKind = _errorKind(error);
        } catch (error) {
          gradeErrorKind = _errorKind(error);
          failedSubjects++;
        }
        await Future.wait(pending);
        if (!await stillCurrent()) {
          // Operation superseded (logout/account switch): the precondition in
          // finishGradesRefresh drops this write.
        }
        final succeededAll = !authRequired && !cancelled && failedSubjects == 0;
        final result = await finishGradesRefresh(
          scope,
          succeededAll: succeededAll,
          errorKind: gradeErrorKind,
          authRequired: authRequired,
          isCurrent: isCurrent,
        );
        if (succeededAll && result.changed) {
          changed.add(ClassicCacheResource.grades.name);
        } else if (!succeededAll) {
          failures.add(gradeErrorKind ?? 'partial');
        }
      } else if (includeGrades && await stillCurrent()) {
        await finishGradesRefresh(
          scope,
          succeededAll: false,
          errorKind: 'authRequired',
          authRequired: true,
          isCurrent: isCurrent,
        );
      }

      if (!await stillCurrent()) {
        return ClassicSyncResult(
          skipped: true,
          status: statusFromSnapshot(await cache.read(scope)),
          snapshot: null,
          changedResources: const [],
        );
      }

      Future<void> refreshSimple<T>({
        required ClassicCacheResource resource,
        required Future<T> Function() fetch,
        required Map<String, dynamic> Function(T) encode,
        required int Function(T) itemCount,
      }) async {
        if (!await stillCurrent() || authRequired) return;
        try {
          final result = await recordResource<T>(
            scope,
            resource: resource,
            fetch: fetch,
            encode: encode,
            itemCount: itemCount,
            isCurrent: isCurrent,
          );
          if (result.changed) changed.add(resource.name);
        } catch (error) {
          if (error is ClassicNeedsRelinkException) authRequired = true;
          failures.add(_errorKind(error));
        }
      }

      if (includeSummary) {
        await refreshSimple<AcademicSummary>(
          resource: ClassicCacheResource.academicSummary,
          fetch: api.academicSummary,
          encode: encodeAcademicSummary,
          itemCount: (value) => value.indices.length,
        );
      }
      if (includeNews) {
        await refreshSimple<List<PortalNews>>(
          resource: ClassicCacheResource.portalNews,
          fetch: api.portalNews,
          encode: (items) => {
            'items': [for (final item in items) encodePortalNews(item)],
          },
          itemCount: (items) => items.length,
        );
      }
      if (includeActivities) {
        await refreshSimple<List<Activity>>(
          resource: ClassicCacheResource.activities,
          fetch: api.activities,
          encode: (items) => {
            'items': [for (final item in items) encodeActivity(item)],
          },
          itemCount: (items) => items.length,
        );
      }

      if (await stillCurrent()) {
        await _recordSyncSummary(
          scope,
          failures: failures,
          authRequired: authRequired,
          isCurrent: isCurrent,
        );
      }
      final snapshot = await cache.read(scope);
      return ClassicSyncResult(
        skipped: false,
        status: statusFromSnapshot(snapshot),
        snapshot: snapshot,
        changedResources: changed,
      );
    }

    if (!waitForOperationLock) {
      final lock = await cache.tryAcquireOperationLock();
      if (lock == null) {
        return ClassicSyncResult(
          skipped: true,
          status: statusFromSnapshot(await cache.read(scope)),
          snapshot: null,
          changedResources: const [],
        );
      }
      try {
        return await execute();
      } finally {
        await lock.release();
      }
    }
    return cache.withOperationLock(execute, timeout: operationLockTimeout);
  }

  Future<void> _recordFailureOnly(
    String scope,
    String resourceKey, {
    required String errorKind,
    bool authRequired = false,
    FutureOr<bool> Function()? isCurrent,
  }) {
    return cache.mutate(scope, (current) {
      final existing = current.entry(resourceKey) ?? _emptyEntry(resourceKey);
      final timestamp = now;
      final entry = existing.copyWith(
        lastAttemptAt: timestamp,
        lastOutcome: authRequired
            ? ClassicCacheOutcome.authRequired
            : ClassicCacheOutcome.failed,
        lastErrorKind: errorKind,
        refreshRunning: false,
        refreshStartedAt: null,
      );
      return ClassicCacheUpdate(entries: _withEntry(current, entry));
    }, precondition: (latest) => isCurrent?.call() ?? true);
  }

  Future<void> _recordSyncSummary(
    String scope, {
    required List<String> failures,
    required bool authRequired,
    FutureOr<bool> Function()? isCurrent,
  }) {
    return cache.mutate(scope, (current) {
      final existing = current.entry(classicCacheSummaryKey);
      final timestamp = now;
      final entry = ClassicCacheEntry(
        resourceKey: classicCacheSummaryKey,
        courseSectionId: null,
        source: classicCacheSource,
        lastAttemptAt: timestamp,
        lastSuccessAt: authRequired || failures.isNotEmpty
            ? existing?.lastSuccessAt
            : timestamp,
        lastOutcome: authRequired
            ? ClassicCacheOutcome.authRequired
            : failures.isEmpty
            ? ClassicCacheOutcome.success
            : ClassicCacheOutcome.partial,
        completeness: authRequired || failures.isNotEmpty
            ? ClassicCacheCompleteness.partial
            : ClassicCacheCompleteness.complete,
        refreshRunning: false,
        lastErrorKind: failures.isEmpty ? null : failures.first,
      );
      return ClassicCacheUpdate(entries: _withEntry(current, entry));
    }, precondition: (latest) => isCurrent?.call() ?? true);
  }
}

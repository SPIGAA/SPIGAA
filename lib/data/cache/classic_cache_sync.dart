/// Synchronization service over classic SIGAA scraping and the persistent
/// classic cache.
///
/// This file only ever receives parsed models returned by [ClassicApi] (which
/// reads through a classic [ClassicHtmlSource]). REST/API data has no path into
/// it by construction.
library;

import 'dart:async';
import 'dart:convert';

import 'package:spigaa/core/contracts/classic_exceptions.dart';
import 'package:spigaa/core/contracts/grade_recovery.dart';
import 'package:spigaa/core/models/classic.dart';
import 'package:spigaa/core/models/grades.dart';
import 'package:spigaa/data/cache/classic_academic_cache.dart';
import 'package:spigaa/data/cache/classic_cache_codec.dart';
import 'package:spigaa/data/cache/classic_cache_schema.dart';
import 'package:spigaa/data/classic/classic_api.dart';
import 'package:spigaa/data/logging.dart';
import 'package:spigaa/domain/classic_sync_progress.dart';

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
    this.gradesStale = true,
    this.lastAttemptAt,
    this.lastSuccessAt,
    this.lastOutcome,
    this.refreshRunning = false,
    this.errorKind,
    this.recentChanges = const [],
  });

  final ClassicSyncPhase phase;
  final bool hasCachedData;

  /// Account-level freshness: no resource has succeeded within [freshnessTtl].
  final bool stale;

  /// Grade-specific freshness: the last COMPLETE grade pass (the grades
  /// resource `lastSuccessAt`) is older than [freshnessTtl] or never happened.
  /// Kept separate from [stale] so a recent non-grade refresh cannot mask a
  /// stale grade pass (stale-while-revalidate keys off this).
  final bool gradesStale;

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
    bool? gradesStale,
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
    gradesStale: gradesStale ?? this.gradesStale,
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
    this.validatedResources = const <String>{},
    this.validatedGradeSubjectIds = const <String>{},
  });

  final bool skipped;
  final ClassicCacheStatus status;
  final ClassicCacheSnapshot? snapshot;
  final List<String> changedResources;

  /// Resources whose values this run re-fetched from classic SIGAA and
  /// successfully persisted — independent of whether the value changed. A
  /// resource retained from an older run (its refresh failed this run) is NOT
  /// validated by this run and must not be published as if it were fresh.
  final Set<String> validatedResources;

  /// Subjects whose grade content this run scraped from classic SIGAA
  /// (regardless of whether the value changed), so publishers can ignore
  /// cached subjects the run never touched.
  final Set<String> validatedGradeSubjectIds;
}

class ClassicAcademicSyncService {
  ClassicAcademicSyncService({
    required this.cache,
    DateTime Function()? clock,
    this.freshnessTtl = const Duration(minutes: 30),
  }) : _clock = clock ?? DateTime.now;

  final ClassicAcademicCache cache;
  final DateTime Function() _clock;
  final Duration freshnessTtl;

  /// How long a persisted `refreshRunning` marker is trusted without the
  /// owning operation finishing. A marker older than this lease is treated as
  /// abandoned (and can be recovered); a fresh lease never blocks recovery of
  /// active refreshes.
  static const Duration refreshLease = Duration(minutes: 30);

  DateTime get now => _clock().toUtc();

  Future<bool> _isCurrent(FutureOr<bool> Function()? check) async => await check?.call() ?? true;

  /// Whether [entry]'s persisted running marker still counts as live: a
  /// running marker without a lease start is trusted (legacy data), and a
  /// marker whose lease expired is reported as not running so a process death
  /// mid-refresh cannot pin the UI in `refreshing` forever.
  bool _refreshRunningWithinLease(ClassicCacheEntry entry) {
    if (!entry.refreshRunning) return false;
    final started = entry.refreshStartedAt;
    if (started == null) return true;
    return now.difference(started) <= refreshLease;
  }

  bool _isAbandonedRefreshMarker(ClassicCacheEntry entry) {
    if (!entry.refreshRunning) return false;
    final started = entry.refreshStartedAt;
    if (started == null) return false;
    return now.difference(started) > refreshLease;
  }

  /// Recovers a grades refresh marker abandoned by a dead process: the
  /// persisted `refreshRunning` flag is cleared only when its lease expired.
  /// An active refresh (fresh lease) is never touched.
  Future<void> recoverAbandonedGradesRefresh(
    String scope, {
    FutureOr<bool> Function()? isCurrent,
  }) async {
    final snapshot = await cache.read(scope);
    final entry = snapshot.entry(ClassicCacheResource.grades.name);
    if (entry == null || !_isAbandonedRefreshMarker(entry)) return;
    await cache.mutate(scope, (current) {
      final existing = current.entry(ClassicCacheResource.grades.name);
      if (existing == null || !_isAbandonedRefreshMarker(existing)) {
        return ClassicCacheUpdate(entries: Map<String, ClassicCacheEntry>.of(current.entries));
      }
      return ClassicCacheUpdate(
        entries: _withEntry(
          current,
          existing.copyWith(
            refreshRunning: false,
            refreshStartedAt: null,
            refreshPasses: 0,
            refreshPassIds: const <String>[],
            refreshLatestPassId: null,
          ),
        ),
      );
    }, precondition: (latest) => isCurrent?.call() ?? true);
  }

  /// Loads cached data for [scope] without touching the network.
  Future<ClassicCacheSnapshot> hydrate(String scope) => cache.read(scope);

  List<String>? _summaryFailedResources(ClassicCacheEntry? summary) {
    final raw = summary?.data?['failedResources'];
    if (raw is! List) return null;
    return raw.whereType<String>().toList(growable: false);
  }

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
    final running = refreshing || entries.any(_refreshRunningWithinLease);
    final stale = lastSuccess == null || now.difference(lastSuccess) > freshnessTtl;
    final gradesSuccess = grades?.lastSuccessAt;
    final gradesStale = gradesSuccess == null || now.difference(gradesSuccess) > freshnessTtl;
    // Current resource health comes from each resource's own latest outcome.
    // The run summary is historical and may describe a failure that a later
    // direct refresh already resolved; it is only a fallback for snapshots
    // that have no per-resource entries.
    final summaryOnly = entries.isEmpty;
    // The run summary is historical once the resources it failed were later
    // refreshed successfully. New summaries record which resources failed;
    // those keys stay authoritative until a healthy later write supersedes
    // them. Legacy summaries without that list remain fallback-only for
    // entry-less snapshots.
    final summaryFailedResources = _summaryFailedResources(summary);
    bool summaryFailureUnresolved() {
      if (summary == null) return false;
      if (summaryOnly) return true;
      final failedKeys = summaryFailedResources;
      if (failedKeys == null || failedKeys.isEmpty) return false;
      final summaryAttempt = summary.lastAttemptAt;
      return failedKeys.any((key) {
        final entry = snapshot.entry(key);
        if (entry == null) return true;
        final healthy =
            entry.lastOutcome == ClassicCacheOutcome.success ||
            entry.lastOutcome == ClassicCacheOutcome.empty;
        final attempt = entry.lastAttemptAt;
        final superseded =
            attempt != null && summaryAttempt != null && !attempt.isBefore(summaryAttempt);
        return !(healthy && superseded);
      });
    }

    final summaryFailureActive = summaryFailureUnresolved();
    var summaryRecoveredSome = false;
    if (summaryFailureActive && !summaryOnly) {
      final failedKeys = summaryFailedResources ?? const <String>[];
      final summaryAttempt = summary?.lastAttemptAt;
      var unresolved = 0;
      var recovered = 0;
      for (final key in failedKeys) {
        final entry = snapshot.entry(key);
        final healthy =
            entry != null &&
            (entry.lastOutcome == ClassicCacheOutcome.success ||
                entry.lastOutcome == ClassicCacheOutcome.empty);
        final attempt = entry?.lastAttemptAt;
        final superseded =
            attempt != null && summaryAttempt != null && !attempt.isBefore(summaryAttempt);
        if (healthy && superseded) {
          recovered++;
        } else {
          unresolved++;
        }
      }
      summaryRecoveredSome = unresolved > 0 && recovered > 0;
    }
    final summaryOutcome = summaryFailureActive ? summary!.lastOutcome : null;
    final summaryFailed = summaryOutcome == ClassicCacheOutcome.failed;
    final summaryPartial = summaryOutcome == ClassicCacheOutcome.partial;
    final summaryAuthRequired = summaryOutcome == ClassicCacheOutcome.authRequired;
    final hasAuthRequired =
        entries.any(
          (entry) => entry.lastOutcome == ClassicCacheOutcome.authRequired,
        ) ||
        summaryAuthRequired;
    final hasFailedEntry = entries.any(
      (entry) => entry.lastOutcome == ClassicCacheOutcome.failed,
    );
    // Only a settled resource outcome or run summary can establish that a
    // pass was mixed. Other cached entries may come from unrelated attempts.
    final hasPartialEntry = entries.any(
      (entry) => entry.lastOutcome == ClassicCacheOutcome.partial,
    );
    final summaryHasSettledOutcome = summaryFailed || summaryPartial || summaryAuthRequired;
    final gradeAttempt = grades?.lastAttemptAt;
    final summaryAttempt = summary?.lastAttemptAt;
    // A full sync writes its summary after settling grades. An earlier
    // summary cannot supply successes to a later, failed grades pass.
    final gradeFailureAfterSummary =
        grades?.lastOutcome == ClassicCacheOutcome.failed &&
        gradeAttempt != null &&
        summaryAttempt != null &&
        gradeAttempt.isAfter(summaryAttempt);
    final hasFailed =
        gradeFailureAfterSummary ||
        (summaryFailed && !summaryRecoveredSome) ||
        (!summaryHasSettledOutcome && hasFailedEntry && !hasPartialEntry);
    final hasPartial =
        summaryPartial ||
        summaryRecoveredSome ||
        hasPartialEntry ||
        (grades?.lastOutcome == null &&
            grades?.completeness == ClassicCacheCompleteness.partial);
    final latestEntryOutcome = entries.isEmpty
        ? null
        : entries.reduce((a, b) {
            final aTime = a.lastAttemptAt ?? DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
            final bTime = b.lastAttemptAt ?? DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
            return aTime.isAfter(bTime) ? a : b;
          }).lastOutcome;
    final ClassicCacheOutcome? currentOutcome;
    if (hasAuthRequired) {
      currentOutcome = ClassicCacheOutcome.authRequired;
    } else if (hasFailed) {
      currentOutcome = ClassicCacheOutcome.failed;
    } else if (hasPartial) {
      currentOutcome = ClassicCacheOutcome.partial;
    } else {
      currentOutcome = latestEntryOutcome ?? summary?.lastOutcome;
    }
    ClassicSyncPhase phase;
    if (running) {
      phase = ClassicSyncPhase.refreshing;
    } else if (hasAuthRequired) {
      phase = ClassicSyncPhase.authRequired;
    } else if (hasFailed) {
      phase = ClassicSyncPhase.failed;
    } else if (hasPartial) {
      phase = ClassicSyncPhase.partial;
    } else if (lastSuccess != null) {
      phase = ClassicSyncPhase.success;
    } else {
      phase = ClassicSyncPhase.idle;
    }
    final errorSource = entries.where((entry) => entry.lastErrorKind != null).toList();
    if (errorSource.isEmpty && summaryFailureActive && summary?.lastErrorKind != null) {
      errorSource.add(summary!);
    }
    for (var i = 0; i + 1 < errorSource.length; i++) {
      for (var j = 0; j + 1 < errorSource.length - i; j++) {
        final a =
            errorSource[j].lastAttemptAt ?? DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
        final b =
            errorSource[j + 1].lastAttemptAt ?? DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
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
      gradesStale: gradesStale,
      lastAttemptAt: lastAttempt,
      lastSuccessAt: lastSuccess,
      lastOutcome: currentOutcome,
      refreshRunning: running,
      errorKind: errorKind ?? (errorSource.isEmpty ? null : errorSource.first.lastErrorKind),
      recentChanges: snapshot.recentChanges,
    );
  }

  Map<String, ClassicCacheEntry> _withEntry(
    ClassicCacheSnapshot current,
    ClassicCacheEntry entry,
  ) => {
    for (final existing in current.entries.values)
      if (existing.resourceKey != entry.resourceKey) existing.resourceKey: existing,
    entry.resourceKey: entry,
  };

  ClassicCacheEntry _emptyEntry(String resourceKey, {String? courseSectionId}) => ClassicCacheEntry(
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
        lastOutcome: sections.isEmpty ? ClassicCacheOutcome.empty : ClassicCacheOutcome.success,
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

  static int _refreshPassSequence = 0;

  String _newRefreshPassId() => 'pass-${now.microsecondsSinceEpoch}-${_refreshPassSequence++}';

  /// Stored active pass tokens for [entry]. Legacy markers that only carry a
  /// count are represented by synthetic tokens until the old lease expires.
  List<String> _storedPassIds(ClassicCacheEntry entry) {
    if (!entry.refreshRunning) return <String>[];
    if (entry.refreshPassIds.isNotEmpty) {
      return List<String>.of(entry.refreshPassIds);
    }
    final count = entry.refreshPasses > 0 ? entry.refreshPasses : 1;
    return [for (var i = 0; i < count; i++) 'legacy-pass-$i'];
  }

  /// Creates a unique pass token for a grade refresh owner.
  String createGradesRefreshPassId() => _newRefreshPassId();

  /// Marks the grade resource as being refreshed so the UI can show activity.
  ///
  /// [passId] identifies this pass so a superseded/cancelled pass can release
  /// only its own ownership later without clearing another live pass's marker
  /// or overwriting a newer pass's outcome.
  Future<ClassicCacheWriteResult> markGradesRefreshStarted(
    String scope, {
    String? passId,
    FutureOr<bool> Function()? isCurrent,
  }) {
    final token = passId ?? _newRefreshPassId();
    return cache.mutate(scope, (current) {
      final existing =
          current.entry(ClassicCacheResource.grades.name) ??
          _emptyEntry(ClassicCacheResource.grades.name);
      final timestamp = now;
      // An expired marker belongs to an abandoned pass, not an active one.
      // Counting it would keep the marker alive for another lease after the
      // only live pass finishes.
      final activePasses = existing.refreshRunning && !_isAbandonedRefreshMarker(existing)
          ? _storedPassIds(existing)
          : <String>[];
      if (!activePasses.contains(token)) {
        activePasses.add(token);
      }
      return ClassicCacheUpdate(
        entries: _withEntry(
          current,
          existing.copyWith(
            lastAttemptAt: timestamp,
            refreshRunning: true,
            refreshStartedAt: timestamp,
            refreshPasses: activePasses.length,
            refreshPassIds: List<String>.unmodifiable(activePasses),
            refreshLatestPassId: token,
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
      final next = CachedGradeEntry(
        courseSectionId: courseSectionId,
        description: description,
        status: status,
        scrapedAt: timestamp,
        componentJson: componentJson,
      );
      final previous = subjects[courseSectionId];
      subjects[courseSectionId] = next;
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
        completeness: existingEntry?.completeness == ClassicCacheCompleteness.complete
            ? ClassicCacheCompleteness.complete
            : ClassicCacheCompleteness.partial,
        refreshRunning: existingEntry?.refreshRunning ?? false,
        refreshStartedAt: existingEntry?.refreshStartedAt,
        refreshPasses: existingEntry?.refreshPasses ?? 0,
        refreshPassIds: existingEntry?.refreshPassIds ?? const [],
        refreshLatestPassId: existingEntry?.refreshLatestPassId,
        lastErrorKind: existingEntry?.lastErrorKind,
        data: encodeGradeEntries(subjects),
      );
      // Change detection compares subject status and grade content, never the
      // encoded payload: re-scraping identical grades still refreshes
      // `scrapedAt` but must not report a change.
      final contentChanged =
          previous == null ||
          previous.status != next.status ||
          previous.description != next.description ||
          !_sameJson(previous.componentJson, next.componentJson);
      return ClassicCacheUpdate(
        entries: _withEntry(current, entry),
        changeDescriptions: contentChanged
            ? {entry.resourceKey: 'Grades changed for a subject'}
            : const {},
      );
    }, precondition: (latest) => isCurrent?.call() ?? true);
  }

  bool _sameJson(Object? before, Object? after) {
    if (before == null && after == null) return true;
    if (before == null || after == null) return false;
    try {
      return jsonEncode(before) == jsonEncode(after);
    } catch (_) {
      return false;
    }
  }

  /// Finishes a grades pass. Only a pass where every current subject succeeded
  /// marks the resource complete and fresh; partial/failed passes keep the
  /// previous known-good data and report the partial outcome.
  ///
  /// With [passId], only that pass's ownership is released. A superseded,
  /// cancelled, non-current, or non-latest pass never overwrites the outcome of
  /// a newer pass; it only releases its own marker. A late completion cannot
  /// clear another live pass's marker.
  Future<ClassicCacheWriteResult> finishGradesRefresh(
    String scope, {
    String? passId,
    required bool succeededAll,
    String? errorKind,
    bool authRequired = false,
    bool? anySucceeded,
    bool stale = false,
    FutureOr<bool> Function()? isCurrent,
  }) {
    return cache.mutate(
      scope,
      (current) async {
        final existing =
            current.entry(ClassicCacheResource.grades.name) ??
            _emptyEntry(ClassicCacheResource.grades.name);
        final timestamp = now;
        final storedIds = _storedPassIds(existing);
        String? targetId;
        if (passId != null) {
          if (!storedIds.contains(passId)) {
            // Already released/recovered or never owned: never clear or settle
            // another pass's marker.
            return ClassicCacheUpdate(
              entries: Map<String, ClassicCacheEntry>.of(current.entries),
            );
          }
          targetId = passId;
        } else if (storedIds.isNotEmpty) {
          final latestId = existing.refreshLatestPassId;
          targetId = latestId != null && storedIds.contains(latestId) ? latestId : storedIds.last;
        }
        final remaining = List<String>.of(storedIds);
        if (targetId != null) remaining.remove(targetId);
        final stillRunning = remaining.isNotEmpty;
        final isNewest =
            passId == null ||
            existing.refreshLatestPassId == null ||
            existing.refreshLatestPassId == passId;
        // With an explicit pass token the mutation still runs when the session
        // is no longer current so this pass can release its own marker. The
        // outcome is only settled when this is the latest live pass and the
        // caller is still current.
        final passCurrent = passId == null || await _isCurrent(isCurrent);
        if (stale || !passCurrent || !isNewest) {
          // Late/superseded/cancelled pass: release only its own ownership.
          // Keep any newer pass's outcome, timestamps, completeness, and marker.
          final released = existing.copyWith(
            refreshRunning: stillRunning,
            refreshStartedAt: stillRunning ? existing.refreshStartedAt : null,
            refreshPasses: remaining.length,
            refreshPassIds: List<String>.unmodifiable(remaining),
            refreshLatestPassId: stillRunning ? existing.refreshLatestPassId : null,
          );
          return ClassicCacheUpdate(entries: _withEntry(current, released));
        }
        // Retained data from an earlier run is not success for this pass.
        final hadSuccess = anySucceeded ?? existing.hasData;
        final outcome = authRequired
            ? ClassicCacheOutcome.authRequired
            : succeededAll
            ? ClassicCacheOutcome.success
            : (hadSuccess ? ClassicCacheOutcome.partial : ClassicCacheOutcome.failed);
        final entry = existing.copyWith(
          lastAttemptAt: timestamp,
          lastSuccessAt: succeededAll ? timestamp : existing.lastSuccessAt,
          lastOutcome: outcome,
          completeness: succeededAll
              ? ClassicCacheCompleteness.complete
              : (hadSuccess ? ClassicCacheCompleteness.partial : existing.completeness),
          refreshRunning: stillRunning,
          refreshStartedAt: stillRunning ? existing.refreshStartedAt : null,
          refreshPasses: remaining.length,
          refreshPassIds: List<String>.unmodifiable(remaining),
          refreshLatestPassId: stillRunning ? existing.refreshLatestPassId : null,
          lastErrorKind: errorKind,
        );
        return ClassicCacheUpdate(
          entries: _withEntry(current, entry),
          changeDescriptions: const {},
        );
      },
      precondition: (latest) {
        if (passId == null) return isCurrent?.call() ?? true;
        final entry = latest.entry(ClassicCacheResource.grades.name);
        return entry != null && _storedPassIds(entry).contains(passId);
      },
    );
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
          lastOutcome: count == 0 ? ClassicCacheOutcome.empty : ClassicCacheOutcome.success,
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
      try {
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
      } on Object catch (metadataError) {
        // The metadata write must not replace the original fetch error or its
        // classified outcome; both failures stay observable (the original is
        // rethrown below, the metadata one is logged).
        appLog(
          'cache: failure metadata write failed '
          '(${metadataError.runtimeType}; original ${error.runtimeType})',
        );
      }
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
    void Function(ClassicSyncProgress progress)? onProgress,
  }) async {
    var currentSnapshot = true;
    void emit(ClassicSyncProgress progress) {
      if (currentSnapshot) onProgress?.call(progress);
    }

    Future<bool> stillCurrent() async {
      final current = await _isCurrent(isCurrent);
      currentSnapshot = current;
      return current;
    }

    Future<ClassicSyncResult> execute() async {
      final changed = <String>[];
      final failures = <String>[];
      final failedResources = <String>{};
      final validatedResources = <String>{};
      final validatedGradeSubjectIds = <String>{};
      var authRequired = false;
      // Whether any requested work succeeded in THIS run (authoritative empty
      // results count; retained data from earlier runs does not).
      var anySuccess = false;
      // Only a run whose authoritative sections listing succeeded this run may
      // reconcile cached grades against the roster (D12).
      var sectionsFreshThisRun = false;

      emit(const ClassicSyncProgress.preparing());
      if (includeSections && await stillCurrent()) {
        emit(
          const ClassicSyncProgress.stage(
            ClassicSyncProgressStage.loadingCourses,
          ),
        );
        var sectionsFresh = false;
        try {
          final sections = await api.courseSections();
          final result = await recordCourseSections(
            scope,
            sections,
            isCurrent: isCurrent,
          );
          validatedResources.add(ClassicCacheResource.courseSections.name);
          anySuccess = true;
          if (result.changed) {
            changed.add(ClassicCacheResource.courseSections.name);
          }
          sectionsFresh = true;
        } catch (error) {
          if (error is ClassicNeedsRelinkException) authRequired = true;
          failures.add(_errorKind(error));
          failedResources.add(ClassicCacheResource.courseSections.name);
          try {
            await _recordFailureOnly(
              scope,
              ClassicCacheResource.courseSections.name,
              errorKind: _errorKind(error),
              authRequired: error is ClassicNeedsRelinkException,
              isCurrent: isCurrent,
            );
          } on Object catch (metadataError) {
            // A secondary metadata write failure must not prevent the section
            // refresh handler from reporting its aggregate status, and neither
            // failure may be swallowed or reported as success.
            failures.add('metaWrite:${_errorKind(metadataError)}');
            appLog(
              'cache: section failure metadata write failed '
              '(${metadataError.runtimeType})',
            );
          }
        }
        sectionsFreshThisRun = sectionsFresh;
      }

      if (includeGrades && await stillCurrent() && !authRequired) {
        emit(
          const ClassicSyncProgress.stage(
            ClassicSyncProgressStage.loadingGrades,
          ),
        );
        final gradesPassId = _newRefreshPassId();
        await markGradesRefreshStarted(
          scope,
          passId: gradesPassId,
          isCurrent: isCurrent,
        );
        var failedSubjects = 0;
        var cancelled = false;
        var writeFailures = 0;
        var successfulSubjectWrites = 0;
        String? gradeErrorKind;
        final pending = <Future<void>>[];
        // Each subject write carries its failure handler from creation: an
        // error must never sit on a success-only future while
        // [ClassicApi.gradeComponents] is still loading other subjects.
        void trackWrite(
          Future<ClassicCacheWriteResult> write, {
          required String courseSectionId,
        }) {
          pending.add(
            write.then(
              (_) {
                successfulSubjectWrites++;
                // Only a subject whose cache write actually succeeded may be
                // published as validated by this run.
                validatedGradeSubjectIds.add(courseSectionId);
              },
              onError: (Object error, StackTrace stackTrace) {
                writeFailures++;
                appLog('cache: grade write failed (${error.runtimeType})');
              },
            ),
          );
        }

        try {
          await api.gradeComponents(
            onProgress: (progress) => emit(
              ClassicSyncProgress(
                stage: ClassicSyncProgressStage.loadingGrades,
                completed: progress.completed,
                total: progress.total,
              ),
            ),
            onGradeLoaded: (courseSectionId, grade) {
              trackWrite(
                recordGradeSuccess(
                  scope,
                  courseSectionId: courseSectionId,
                  description: grade.description,
                  component: grade,
                  isCurrent: isCurrent,
                ),
                courseSectionId: courseSectionId,
              );
            },
            onSubjectEmpty: (courseSectionId, description) {
              trackWrite(
                recordGradeEmpty(
                  scope,
                  courseSectionId: courseSectionId,
                  description: description,
                  isCurrent: isCurrent,
                ),
                courseSectionId: courseSectionId,
              );
            },
            onSubjectFailed: (failure) {
              failedSubjects++;
              if (failure.cancelled) cancelled = true;
              gradeErrorKind ??= failure.kind.name;
              // An expired classic session is an auth condition, not an
              // ordinary partial result: surface it so the UI offers a
              // re-link. Ordinary timeouts keep the partial-result behavior.
              if (failure.kind == ClassicGradeFailureKind.sessionExpired) {
                authRequired = true;
              }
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
        // Drain every subject write: failures were already captured at
        // creation, so one failed write still lets the others settle, the
        // running marker clear, and the complete-pass timestamp stay put.
        await Future.wait(pending);
        if (writeFailures > 0) {
          failedSubjects += writeFailures;
          gradeErrorKind ??= 'writeFailed';
        }
        if (!await stillCurrent()) {
          // Operation superseded (logout/account switch): the precondition in
          // finishGradesRefresh drops this write.
        }
        var succeededAll = !authRequired && !cancelled && failedSubjects == 0;
        // Reconcile BEFORE the complete-pass marker goes fresh: grades may
        // only count as fresh once the snapshot reflects the authoritative
        // roster. A failed reconciliation keeps the successful subject writes
        // but leaves the pass partial.
        if (succeededAll && sectionsFreshThisRun) {
          try {
            await _reconcileGradesWithRoster(scope, isCurrent: isCurrent);
          } on Object catch (reconcileError) {
            succeededAll = false;
            gradeErrorKind ??= 'reconcile:${_errorKind(reconcileError)}';
            appLog(
              'cache: grade roster reconciliation failed '
              '(${reconcileError.runtimeType})',
            );
          }
        }
        final result = await finishGradesRefresh(
          scope,
          passId: gradesPassId,
          succeededAll: succeededAll,
          errorKind: gradeErrorKind,
          authRequired: authRequired,
          anySucceeded: successfulSubjectWrites > 0,
          isCurrent: isCurrent,
        );
        if (succeededAll) {
          anySuccess = true;
          if (result.changed) changed.add(ClassicCacheResource.grades.name);
        } else {
          if (successfulSubjectWrites > 0) anySuccess = true;
          failures.add(gradeErrorKind ?? 'partial');
          failedResources.add(ClassicCacheResource.grades.name);
        }
      } else if (includeGrades && await stillCurrent()) {
        failedResources.add(ClassicCacheResource.grades.name);
        // This run started no grade pass, so it must not release another live
        // pass's ownership: record only the auth-required metadata.
        await _recordGradesAuthRequired(scope, isCurrent: isCurrent);
      }

      if (!await stillCurrent()) {
        return _skippedResult(scope);
      }

      Future<void> refreshSimple<T>({
        required ClassicCacheResource resource,
        required ClassicSyncProgressStage stage,
        required Future<T> Function() fetch,
        required Map<String, dynamic> Function(T) encode,
        required int Function(T) itemCount,
      }) async {
        if (!await stillCurrent() || authRequired) return;
        emit(ClassicSyncProgress.stage(stage));
        try {
          final result = await recordResource<T>(
            scope,
            resource: resource,
            fetch: fetch,
            encode: encode,
            itemCount: itemCount,
            isCurrent: isCurrent,
          );
          validatedResources.add(resource.name);
          anySuccess = true;
          if (result.changed) changed.add(resource.name);
        } catch (error) {
          if (error is ClassicNeedsRelinkException) authRequired = true;
          failures.add(_errorKind(error));
          failedResources.add(resource.name);
        }
      }

      if (includeSummary) {
        await refreshSimple<AcademicSummary>(
          resource: ClassicCacheResource.academicSummary,
          stage: ClassicSyncProgressStage.loadingSummary,
          fetch: api.academicSummary,
          encode: encodeAcademicSummary,
          itemCount: (value) => value.indices.length,
        );
      }
      if (includeNews) {
        await refreshSimple<List<PortalNews>>(
          resource: ClassicCacheResource.portalNews,
          stage: ClassicSyncProgressStage.loadingNews,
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
          stage: ClassicSyncProgressStage.loadingActivities,
          fetch: api.activities,
          encode: (items) => {
            'items': [for (final item in items) encodeActivity(item)],
          },
          itemCount: (items) => items.length,
        );
      }

      if (await stillCurrent()) {
        emit(
          const ClassicSyncProgress.stage(
            ClassicSyncProgressStage.finalizing,
          ),
        );
        await _recordSyncSummary(
          scope,
          failures: failures,
          failedResources: failedResources,
          authRequired: authRequired,
          anySuccess: anySuccess,
          isCurrent: isCurrent,
        );
      }
      // Recheck session currentness after the final awaited operation and
      // before reading or returning the normal snapshot: a stale session
      // returns the established skipped result.
      if (!await stillCurrent()) {
        return _skippedResult(scope);
      }
      final snapshot = await cache.read(scope);
      return ClassicSyncResult(
        skipped: false,
        status: statusFromSnapshot(snapshot),
        snapshot: snapshot,
        changedResources: changed,
        validatedResources: Set<String>.unmodifiable(validatedResources),
        validatedGradeSubjectIds: Set<String>.unmodifiable(validatedGradeSubjectIds),
      );
    }

    if (!waitForOperationLock) {
      final lock = await cache.tryAcquireOperationLock();
      if (lock == null) {
        // Busy: skip without reading the account cache, which would take the
        // account lock another classic operation already holds.
        return ClassicSyncResult(
          skipped: true,
          status: statusFromSnapshot(null),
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

  /// The established skipped result for a superseded run. Reads the account
  /// snapshot only for status reporting (never publishes it as fresh work).
  Future<ClassicSyncResult> _skippedResult(String scope) async {
    return ClassicSyncResult(
      skipped: true,
      status: statusFromSnapshot(await cache.read(scope)),
      snapshot: null,
      changedResources: const [],
    );
  }

  /// Removes cached grade subjects that are no longer members of the
  /// authoritative current sections listing (roster membership), so grades of
  /// dropped courses stop hydrating as current. Only called after a complete
  /// grade pass whose sections listing also succeeded this run.
  Future<void> _reconcileGradesWithRoster(
    String scope, {
    FutureOr<bool> Function()? isCurrent,
  }) async {
    final snapshot = await cache.read(scope);
    final rosterRaw = snapshot.dataFor(
      ClassicCacheResource.courseSections.name,
    )?['sections'];
    final roster = decodeList<CourseSection>(rosterRaw, decodeCourseSection);
    final gradesEntry = snapshot.entry(ClassicCacheResource.grades.name);
    if (roster == null || gradesEntry == null) return;
    final rosterIds = roster.map((section) => section.courseSectionId).toSet();
    final subjects = decodeGradeEntries(gradesEntry.data);
    final stale = subjects.values
        .where((subject) => !rosterIds.contains(subject.courseSectionId))
        .length;
    if (stale == 0) return;
    await cache.mutate(scope, (current) {
      final entry = current.entry(ClassicCacheResource.grades.name);
      final currentRosterRaw = current.dataFor(
        ClassicCacheResource.courseSections.name,
      )?['sections'];
      final currentRoster = decodeList<CourseSection>(
        currentRosterRaw,
        decodeCourseSection,
      );
      if (entry == null || currentRoster == null) {
        return ClassicCacheUpdate(
          entries: Map<String, ClassicCacheEntry>.of(current.entries),
        );
      }
      final currentRosterIds = currentRoster.map((section) => section.courseSectionId).toSet();
      final currentSubjects = decodeGradeEntries(entry.data);
      final kept = currentSubjects.values.where(
        (subject) => currentRosterIds.contains(subject.courseSectionId),
      );
      if (kept.length == currentSubjects.length) {
        return ClassicCacheUpdate(
          entries: Map<String, ClassicCacheEntry>.of(current.entries),
        );
      }
      final updated = entry.copyWith(
        data: encodeGradeEntries({
          for (final subject in kept) subject.courseSectionId: subject,
        }),
      );
      return ClassicCacheUpdate(
        entries: _withEntry(current, updated),
        changeDescriptions: {
          updated.resourceKey:
              'Grades reconciled with current courses '
              '(-${currentSubjects.length - kept.length})',
        },
      );
    }, precondition: (latest) => isCurrent?.call() ?? true);
  }

  /// Records the auth-required outcome for grades without touching any live
  /// pass marker. Used when this run never started a grade pass (for example
  /// the sections listing already required a re-link) so it cannot release
  /// another pass's ownership or settle over its in-flight result.
  Future<void> _recordGradesAuthRequired(
    String scope, {
    FutureOr<bool> Function()? isCurrent,
  }) {
    return cache.mutate(scope, (current) {
      final existing =
          current.entry(ClassicCacheResource.grades.name) ??
          _emptyEntry(ClassicCacheResource.grades.name);
      final entry = existing.copyWith(
        lastAttemptAt: now,
        lastOutcome: ClassicCacheOutcome.authRequired,
        lastErrorKind: 'authRequired',
      );
      return ClassicCacheUpdate(entries: _withEntry(current, entry));
    }, precondition: (latest) => isCurrent?.call() ?? true);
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
        lastOutcome: authRequired ? ClassicCacheOutcome.authRequired : ClassicCacheOutcome.failed,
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
    required Set<String> failedResources,
    required bool authRequired,
    required bool anySuccess,
    FutureOr<bool> Function()? isCurrent,
  }) {
    return cache.mutate(scope, (current) {
      final existing = current.entry(classicCacheSummaryKey);
      final timestamp = now;
      final sortedFailedResources = failedResources.toList()..sort();
      final entry = ClassicCacheEntry(
        resourceKey: classicCacheSummaryKey,
        courseSectionId: null,
        source: classicCacheSource,
        lastAttemptAt: timestamp,
        lastSuccessAt: authRequired || failures.isNotEmpty ? existing?.lastSuccessAt : timestamp,
        lastOutcome: authRequired
            ? ClassicCacheOutcome.authRequired
            : failures.isEmpty
            ? ClassicCacheOutcome.success
            : anySuccess
            ? ClassicCacheOutcome.partial
            : ClassicCacheOutcome.failed,
        completeness: authRequired || failures.isNotEmpty
            ? ClassicCacheCompleteness.partial
            : ClassicCacheCompleteness.complete,
        refreshRunning: false,
        lastErrorKind: failures.isEmpty ? null : failures.first,
        data: {'failedResources': sortedFailedResources},
      );
      return ClassicCacheUpdate(entries: _withEntry(current, entry));
    }, precondition: (latest) => isCurrent?.call() ?? true);
  }
}

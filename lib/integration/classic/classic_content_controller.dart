/// App-owned cache of the classic SIGAA content cards.
///
/// One controller fetches and keeps the data behind the home cards (classes,
/// news, activities, academic indices and attendance). It owns a single
/// [ClassicApi] instance for its lifetime and never shares state through a
/// global singleton; callers create it with the current [ClassicHtmlSource]
/// and dispose it with the session.
///
/// `ensure*` methods are idempotent and de-duplicate concurrent callers;
/// `refresh*` methods always start a new logical operation. Every operation is
/// tagged with a per-slot generation and the controller-wide session epoch so
/// an older completion can never overwrite a newer result or a post-invalidate
/// state.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';

import 'package:spigaa/core/contracts/classic_exceptions.dart';
import 'package:spigaa/core/contracts/classic_source.dart';
import 'package:spigaa/core/models/classic.dart';
import 'package:spigaa/data/classic/classic_api.dart';

/// Builds the API used by the controller. Tests inject this to observe or
/// gate individual calls without touching the real transport.
typedef ClassicApiFactory = ClassicApi Function(ClassicHtmlSource source);

/// Persistence seam for the persistent classic cache. Implementations store
/// only validated classic results; the controller never passes REST data.
abstract interface class ClassicContentCacheSink {
  void recordCourses(List<CourseSection> courses);
  void recordNews(List<PortalNews> items);
  void recordActivities(List<Activity> items);
  void recordAcademicSummary(AcademicSummary summary);
  void recordAttendance(List<SubjectAttendance> items);
}

class ClassicContentController extends ChangeNotifier {
  ClassicContentController({
    required ClassicHtmlSource source,
    ClassicApiFactory? apiFactory,
    this.cacheSink,
  }) : _api = (apiFactory ?? (source) => ClassicApi(source))(source);

  final ClassicApi _api;
  final ClassicContentCacheSink? cacheSink;

  final _courses = _Slot<List<CourseSection>>();
  final _news = _Slot<List<PortalNews>>();
  final _activities = _Slot<List<Activity>>();
  final _academicSummary = _Slot<AcademicSummary>();
  final _attendance = _Slot<List<SubjectAttendance>>();

  AttendanceLoadProgress? _attendanceProgress;
  final _attendanceRetrying = <String>{};
  final _attendanceRetries = <String, Completer<void>>{};

  /// Successful row retries that finished while the summary that produced the
  /// row is still loading. They win over the summary's final list, which may
  /// carry the older failed row.
  final _attendanceRetryOverrides = <String, SubjectAttendance>{};
  int _attendanceRetryEpoch = 0;

  /// Row ids whose visible absence counts came from the persistent cache and
  /// have not been replaced by live reads yet. Tracked per row so a partial
  /// refresh that retains cached counts keeps their cache provenance: a later
  /// failed refresh must not wipe rows that are still cache-backed.
  final _attendanceCacheBackedIds = <String>{};

  int _epoch = 0;
  bool _disposed = false;
  bool _notificationPending = false;

  List<CourseSection>? get courses => _courses.value;
  Object? get coursesError => _courses.error;
  bool get coursesLoading => _courses.loading;

  List<PortalNews>? get news => _news.value;
  Object? get newsError => _news.error;
  bool get newsLoading => _news.loading;

  List<Activity>? get activities => _activities.value;
  Object? get activitiesError => _activities.error;
  bool get activitiesLoading => _activities.loading;

  AcademicSummary? get academicSummary => _academicSummary.value;
  Object? get academicSummaryError => _academicSummary.error;
  bool get academicSummaryLoading => _academicSummary.loading;

  List<SubjectAttendance>? get attendance => _attendance.value;
  Object? get attendanceError => _attendance.error;
  bool get attendanceLoading => _attendance.loading;
  AttendanceLoadProgress? get attendanceProgress => _attendanceProgress;

  /// Class ids with a page read in flight, as an unmodifiable snapshot.
  Set<String> get attendanceRetrying => Set<String>.unmodifiable(_attendanceRetrying);

  /// Whether any row failed because the SIGAA session needs a re-link.
  bool get attendanceNeedsRelink =>
      _attendance.value?.any(
        (subject) => subject.error is ClassicNeedsRelinkException,
      ) ??
      false;

  // ---------------------------------------------------------------- classes

  Future<void> ensureCourses() {
    if (_disposed) return Future<void>.value();
    return _ensure(_courses, refreshCourses);
  }

  Future<void> refreshCourses() {
    if (_disposed) return Future<void>.value();
    return _begin(
      _courses,
      _api.courseSections,
      onSuccess: (v) => cacheSink?.recordCourses(v),
    );
  }

  // ------------------------------------------------------------------- news

  Future<void> ensureNews() {
    if (_disposed) return Future<void>.value();
    return _ensure(_news, refreshNews);
  }

  Future<void> refreshNews() {
    if (_disposed) return Future<void>.value();
    return _begin(
      _news,
      _api.portalNews,
      onSuccess: (v) => cacheSink?.recordNews(v),
    );
  }

  // ------------------------------------------------------------- activities

  Future<void> ensureActivities() {
    if (_disposed) return Future<void>.value();
    return _ensure(_activities, refreshActivities);
  }

  Future<void> refreshActivities() {
    if (_disposed) return Future<void>.value();
    return _begin(
      _activities,
      _api.activities,
      onSuccess: (v) => cacheSink?.recordActivities(v),
    );
  }

  // ------------------------------------------------------- academic summary

  Future<void> ensureAcademicSummary() {
    if (_disposed) return Future<void>.value();
    return _ensure(_academicSummary, refreshAcademicSummary);
  }

  Future<void> refreshAcademicSummary() {
    if (_disposed) return Future<void>.value();
    return _begin(
      _academicSummary,
      _api.academicSummary,
      onSuccess: (v) => cacheSink?.recordAcademicSummary(v),
    );
  }

  // ------------------------------------------------------------- attendance

  Future<void> ensureAttendance() {
    if (_disposed) return Future<void>.value();
    return _ensure(_attendance, refreshAttendance);
  }

  Future<void> refreshAttendance() {
    if (_disposed) return Future<void>.value();
    return _loadAttendance();
  }

  /// Re-reads one class's attendance page. Calls for the same class share one
  /// operation; different classes run independently.
  ///
  /// A retry only makes sense for a row that is already visible; before the
  /// summary produced rows there is nothing to update, so this is a no-op
  /// rather than a request whose result would be silently dropped.
  Future<void> retryAttendance(CourseSection section) {
    if (_disposed) return Future<void>.value();
    final id = section.courseSectionId;
    final existing = _attendanceRetries[id];
    if (existing != null) return existing.future;

    final current = _attendance.value;
    if (current == null) return Future<void>.value();
    final rowIndex = current.indexWhere(
      (item) => item.courseSection.courseSectionId == id,
    );
    if (rowIndex < 0) return Future<void>.value();
    // Keep the identity of the row the user tapped, even if another instance
    // with the same id was passed in.
    final effectiveSection = current[rowIndex].courseSection;

    final epoch = _epoch;
    final retryEpoch = _attendanceRetryEpoch;
    final summaryGeneration = _attendance.generation;
    final completer = Completer<void>();
    _attendanceRetries[id] = completer;
    _attendanceRetrying.add(id);
    _notify();

    unawaited(() async {
      SubjectAttendance result;
      try {
        result = await _api.attendanceFor(effectiveSection);
      } catch (error) {
        result = SubjectAttendance(
          courseSection: effectiveSection,
          error: error,
        );
      }

      if (_epoch == epoch && _attendanceRetryEpoch == retryEpoch) {
        final rows = _attendance.value;
        if (rows != null) {
          final next = List<SubjectAttendance>.of(rows);
          final index = next.indexWhere(
            (item) => item.courseSection.courseSectionId == id,
          );
          if (index >= 0) {
            next[index] = result;
            _attendance.value = List<SubjectAttendance>.unmodifiable(next);
            // A live retry result replaces that row's cached counts; when no
            // cache-backed row remains the slot is fully live again.
            if (result.absences != null && _attendanceCacheBackedIds.remove(id)) {
              if (_attendanceCacheBackedIds.isEmpty) _attendance.fromCache = false;
            }
          }
        }
        // The summary that owned this row may still be loading and would
        // overwrite the retry with its older result; keep the retry as an
        // override until that summary completes.
        if (_attendance.generation == summaryGeneration && _attendance.loading) {
          _attendanceRetryOverrides[id] = result;
        }
        _attendanceRetrying.remove(id);
        _notify();
        if (result.absences != null) {
          cacheSink?.recordAttendance([result]);
        }
      }

      if (identical(_attendanceRetries[id], completer)) {
        _attendanceRetries.remove(id);
      }
      if (!completer.isCompleted) completer.complete();
    }());

    return completer.future;
  }

  Future<void> _loadAttendance() {
    final slot = _attendance;
    final epoch = _epoch;
    final generation = ++slot.generation;
    final preserveOnFailure = slot.preserveOnFailure;
    slot.preserveOnFailure = false;
    slot
      ..error = null
      ..loading = true;
    // Cached rows stay visible while an explicit refresh runs: provenance is
    // only dropped when live data replaces it (or on failure when the value
    // was never cache-backed).
    if (!preserveOnFailure && !slot.fromCache) slot.value = null;
    _attendanceProgress = null;
    _invalidateAttendanceRetries();

    final completer = Completer<void>();
    slot.inFlight = completer;
    _notify();

    unawaited(() async {
      try {
        final result = await _api.attendanceSummary(
          onProgress: (progress) {
            if (!_isCurrent(slot, epoch, generation)) return;
            _attendanceProgress = progress;
            _notify();
          },
          onSubjectLoaded: (subject) {
            if (!_isCurrent(slot, epoch, generation)) return;
            final id = subject.courseSection.courseSectionId;
            // A retry that already finished for this row wins over the
            // summary's version of it.
            final effective = _attendanceRetryOverrides[id] ?? subject;
            final current = slot.value;
            final next = current == null
                ? <SubjectAttendance>[]
                : List<SubjectAttendance>.of(current);
            final index = next.indexWhere(
              (item) =>
                  item.courseSection.courseSectionId == effective.courseSection.courseSectionId,
            );
            if (index >= 0) {
              final existing = next[index];
              // Merge by section identity: a known-good row (live or cached)
              // must not be replaced by a failed revalidation result for the
              // same class. The overall summary failure stays on the slot.
              if (effective.absences == null && existing.absences != null) {
                // Keep the known-good counts while surfacing this failure's
                // error alongside them.
                next[index] = SubjectAttendance(
                  courseSection: existing.courseSection,
                  absences: existing.absences,
                  error: effective.error ?? existing.error,
                );
              } else {
                next[index] = effective;
              }
            } else {
              next.add(effective);
            }
            slot.value = List<SubjectAttendance>.unmodifiable(next);
            _notify();
          },
        );
        if (!_isCurrent(slot, epoch, generation)) return;
        // Start from the summary result, then preserve known-good rows that
        // were already visible (cache/progress) when the final summary row for
        // the same subject lacks absences. Use section identity so a failed
        // revalidation can never erase a good row.
        final knownGood = <String, SubjectAttendance>{
          for (final row in slot.value ?? const <SubjectAttendance>[])
            if (row.absences != null) row.courseSection.courseSectionId: row,
        };
        final merged = <SubjectAttendance>[];
        // Counts retained from an earlier load when a revalidation failed are
        // not fresh success for the cache: exclude them so their original
        // freshness metadata is preserved.
        final retainedIds = <String>{};
        // Rows still carrying cache-derived counts after this load keep their
        // provenance; live counts (including retry results) consume it.
        final nextCacheBackedIds = <String>{};
        for (final row in result) {
          final id = row.courseSection.courseSectionId;
          final preserved = knownGood[id];
          if (row.absences == null && preserved != null) {
            retainedIds.add(id);
            if (_attendanceCacheBackedIds.contains(id)) {
              nextCacheBackedIds.add(id);
            }
            merged.add(
              SubjectAttendance(
                courseSection: preserved.courseSection,
                absences: preserved.absences,
                error: row.error ?? preserved.error,
              ),
            );
          } else {
            merged.add(row);
          }
        }
        for (final entry in _attendanceRetryOverrides.entries) {
          final index = merged.indexWhere(
            (item) => item.courseSection.courseSectionId == entry.key,
          );
          if (index >= 0) {
            // Same known-good guard as the progress callback: a failed retry
            // must not erase a row that already carries absences.
            final existing = merged[index];
            if (entry.value.absences == null && existing.absences != null) {
              // Keep the known-good counts while surfacing the retry error.
              merged[index] = SubjectAttendance(
                courseSection: existing.courseSection,
                absences: existing.absences,
                error: entry.value.error ?? existing.error,
              );
            } else {
              merged[index] = entry.value;
              retainedIds.remove(entry.key);
              nextCacheBackedIds.remove(entry.key);
            }
          } else {
            merged.add(entry.value);
          }
        }
        _attendanceCacheBackedIds
          ..clear()
          ..addAll(nextCacheBackedIds);
        slot
          ..value = List<SubjectAttendance>.unmodifiable(merged)
          ..fromCache = _attendanceCacheBackedIds.isNotEmpty
          ..loading = false;
        _attendanceProgress = null;
        _attendanceRetryOverrides.clear();
        _notify();
        cacheSink?.recordAttendance(
          retainedIds.isEmpty
              ? slot.value!
              : slot.value!
                    .where(
                      (row) => !retainedIds.contains(
                        row.courseSection.courseSectionId,
                      ),
                    )
                    .toList(growable: false),
        );
      } catch (error) {
        if (!_isCurrent(slot, epoch, generation)) return;
        slot
          ..error = error
          ..loading = false;
        // Same mid-flight-hydration guard as [_begin]: a value hydrated from
        // the persistent cache while this load ran is known-good fallback.
        if (!preserveOnFailure && !slot.fromCache) slot.value = null;
        _attendanceProgress = null;
        _notify();
      } finally {
        if (_isCurrent(slot, epoch, generation) && identical(slot.inFlight, completer)) {
          slot.inFlight = null;
        }
        if (!completer.isCompleted) completer.complete();
      }
    }());

    return completer.future;
  }

  void _invalidateAttendanceRetries() {
    _attendanceRetryEpoch++;
    for (final pending in _attendanceRetries.values) {
      if (!pending.isCompleted) pending.complete();
    }
    _attendanceRetries.clear();
    _attendanceRetrying.clear();
    _attendanceRetryOverrides.clear();
  }

  /// Seeds slots from the persistent classic cache so data is visible before
  /// any network round-trip. Existing live values/errors are never overwritten.
  void hydrateFromCache({
    List<CourseSection>? courses,
    List<PortalNews>? news,
    List<Activity>? activities,
    AcademicSummary? academicSummary,
    List<SubjectAttendance>? attendance,
  }) {
    if (_disposed) return;
    var changed = false;
    if (courses != null && _courses.value == null && _courses.error == null) {
      _courses
        ..value = courses
        ..fromCache = true;
      changed = true;
    }
    if (news != null && _news.value == null && _news.error == null) {
      _news
        ..value = news
        ..fromCache = true;
      changed = true;
    }
    if (activities != null && _activities.value == null && _activities.error == null) {
      _activities
        ..value = activities
        ..fromCache = true;
      changed = true;
    }
    if (academicSummary != null &&
        _academicSummary.value == null &&
        _academicSummary.error == null) {
      _academicSummary
        ..value = academicSummary
        ..fromCache = true;
      changed = true;
    }
    if (attendance != null && _attendance.value == null && _attendance.error == null) {
      _attendance
        ..value = attendance
        ..fromCache = true;
      _attendanceCacheBackedIds
        ..clear()
        ..addAll([
          for (final row in attendance)
            if (row.absences != null) row.courseSection.courseSectionId,
        ]);
      changed = true;
    }
    if (changed) _notify();
  }

  /// Publishes refresh results (e.g. an explicit manual refresh that scraped
  /// fresh SIGAA data into the persistent cache) into the visible slots.
  ///
  /// Unlike [hydrateFromCache] this is not seed-only: it overwrites existing
  /// values so a refresh result is never hidden behind already-loaded data.
  /// A slot with an operation in flight is skipped — that operation owns the
  /// slot and its own completion publishes fresher data.
  void publishRefreshedContent({
    List<CourseSection>? courses,
    List<PortalNews>? news,
    List<Activity>? activities,
    AcademicSummary? academicSummary,
  }) {
    if (_disposed) return;
    void publish<T>(_Slot<T> slot, T? value) {
      if (value == null) return;
      if (slot.inFlight != null) return;
      slot
        ..value = value
        ..fromCache = false
        ..error = null
        ..loading = false;
    }

    publish(_courses, courses);
    publish(_news, news);
    publish(_activities, activities);
    publish(_academicSummary, academicSummary);
    _notify();
  }

  // ------------------------------------------------------------------ shared

  /// Returns the existing data immediately, joins an operation already in
  /// flight, or starts the first load. An error is left untouched: retrying is
  /// always an explicit UI action.
  Future<void> _ensure<T>(_Slot<T> slot, Future<void> Function() refresh) {
    final inFlight = slot.inFlight;
    if (inFlight != null) return inFlight.future;
    if (slot.value != null) {
      // Cache-first: the first ensure after hydration validates it in the
      // background while keeping the cached data visible if that fails. The
      // cached provenance is NOT consumed here — it survives failed
      // refresh attempts until live data replaces the value.
      if (slot.fromCache && !slot.revalidated) {
        slot.revalidated = true;
        slot.preserveOnFailure = true;
        return refresh();
      }
      return Future<void>.value();
    }
    if (slot.error != null) return Future<void>.value();
    return refresh();
  }

  /// Starts one logical load for [slot]. Starting a newer operation bumps the
  /// slot generation, so the previous one can no longer write anything.
  Future<void> _begin<T>(
    _Slot<T> slot,
    Future<T> Function() fetch, {
    void Function(T value)? onSuccess,
  }) {
    final epoch = _epoch;
    final generation = ++slot.generation;
    final preserveOnFailure = slot.preserveOnFailure;
    slot
      ..preserveOnFailure = false
      ..loading = true
      ..error = null;

    final completer = Completer<void>();
    slot.inFlight = completer;
    _notify();

    unawaited(() async {
      try {
        final value = await fetch();
        if (!_isCurrent(slot, epoch, generation)) return;
        slot
          ..value = value
          ..fromCache = false
          ..loading = false;
        onSuccess?.call(value);
        _notify();
      } catch (error) {
        if (!_isCurrent(slot, epoch, generation)) return;
        // Drop stale data on failure so the error (and retry affordance) is
        // visible instead of being hidden behind the old list. A hydrated
        // cache value is kept as known-good fallback when validation fails —
        // including a value that was hydrated while this load was already
        // running (its `fromCache` flag is still set at failure time).
        if (!preserveOnFailure && !slot.fromCache) slot.value = null;
        slot
          ..error = error
          ..loading = false;
        _notify();
      } finally {
        if (_isCurrent(slot, epoch, generation) && identical(slot.inFlight, completer)) {
          slot.inFlight = null;
        }
        if (!completer.isCompleted) completer.complete();
      }
    }());

    return completer.future;
  }

  bool _isCurrent<T>(_Slot<T> slot, int epoch, int generation) =>
      !_disposed && _epoch == epoch && slot.generation == generation;

  /// Drops every cached value and operation, e.g. on logout or re-link.
  void invalidateAll() {
    _epoch++;
    _resetState();
    _notify();
  }

  void _resetState() {
    _courses.reset();
    _news.reset();
    _activities.reset();
    _academicSummary.reset();
    _attendance.reset();
    _attendanceCacheBackedIds.clear();
    _attendanceProgress = null;
    _invalidateAttendanceRetries();
  }

  /// Notifies listeners without rebuilding a locked tree mid-frame. The
  /// controller is shared by several widgets, and an `ensure*` call can start
  /// from `initState` of a card while a sibling is still being built.
  @override
  void notifyListeners() {
    if (_disposed) return;
    if (SchedulerBinding.instance.schedulerPhase == SchedulerPhase.persistentCallbacks) {
      if (_notificationPending) return;
      _notificationPending = true;
      SchedulerBinding.instance.addPostFrameCallback((_) {
        _notificationPending = false;
        if (!_disposed) super.notifyListeners();
      });
      return;
    }
    super.notifyListeners();
  }

  void _notify() => notifyListeners();

  @override
  void dispose() {
    _disposed = true;
    _epoch++;
    _resetState();
    super.dispose();
  }
}

class _Slot<T> {
  T? value;
  Object? error;
  bool loading = false;

  /// Whether the current [value] came from the persistent cache. Stays true
  /// across refresh attempts until live data replaces it, so a failed refresh
  /// keeps the known-good fallback attached to the slot.
  bool fromCache = false;

  /// Whether the automatic cache-first validation already ran, tracked
  /// separately from [fromCache]: a revalidation consumes the automatic pass
  /// without consuming the cached provenance.
  bool revalidated = false;
  bool preserveOnFailure = false;
  Completer<void>? inFlight;
  int generation = 0;

  void reset() {
    final pending = inFlight;
    inFlight = null;
    value = null;
    error = null;
    loading = false;
    fromCache = false;
    revalidated = false;
    preserveOnFailure = false;
    // Release awaiters of an operation whose result is now guaranteed to be
    // discarded, instead of making them wait for the transport to return.
    if (pending != null && !pending.isCompleted) pending.complete();
  }
}

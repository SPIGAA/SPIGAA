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

import '../../core/models/classic.dart';
import '../../data/classic/classic.dart';
import '../../data/cache/cache_repository.dart';
import '../../data/logging.dart';
import '../../data/sync/classic_operation_queue.dart';
import '../../data/sync/resource_spec.dart';
import '../../data/sync/sync_coordinator.dart';
import '../../data/sync/sync_state.dart';

/// Builds the API used by the controller. Tests inject this to observe or
/// gate individual calls without touching the real transport.
typedef ClassicApiFactory = ClassicApi Function(ClassicHtmlSource source);

class ClassicContentController extends ChangeNotifier {
  ClassicContentController({
    required ClassicHtmlSource source,
    ClassicApiFactory? apiFactory,
    ClassicOperationQueue? operationQueue,
    SyncCoordinator? coordinator,
  }) : _api = (apiFactory ?? (source) => ClassicApi(source))(source),
       _queue = operationQueue ?? ClassicOperationQueue(),
       // ignore: prefer_initializing_formals
       _coordinator = coordinator;

  final ClassicApi _api;

  /// Queue that serializes the logical operations sharing the SIGAA WebView.
  ///
  /// It is owned by `AppState` and shared with the grade loader, so a content
  /// load and a grade load can never interleave. A controller built without
  /// one gets a private queue, which only serializes its own operations.
  final ClassicOperationQueue _queue;

  /// Optional sync coordinator for offline cache and background refresh.
  final SyncCoordinator? _coordinator;

  /// Accessor for the sync coordinator (tests and observers).
  SyncCoordinator? get syncCoordinator => _coordinator;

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
  Set<String> get attendanceRetrying =>
      Set<String>.unmodifiable(_attendanceRetrying);

  /// Whether any row failed because the SIGAA session needs a re-link.
  bool get attendanceNeedsRelink =>
      _attendance.value?.any(
        (subject) => subject.error is ClassicNeedsRelinkException,
      ) ??
      false;

  // ---------------------------------------------------------------- classes

  Future<void> ensureCourses() {
    if (_disposed) return Future<void>.value();
    return _ensure(
      _courses,
      ResourceCatalog.courses,
      () => _beginQueued(
        _courses,
        'courses',
        ClassicOperationPriority.foreground,
        _api.courseSections,
        spec: ResourceCatalog.courses,
      ),
    );
  }

  Future<void> refreshCourses() {
    if (_disposed) return Future<void>.value();
    return _beginQueued(
      _courses,
      'courses',
      ClassicOperationPriority.user,
      _api.courseSections,
      spec: ResourceCatalog.courses,
      force: true,
    );
  }

  // ------------------------------------------------------------------- news

  Future<void> ensureNews() {
    if (_disposed) return Future<void>.value();
    return _ensure(
      _news,
      ResourceCatalog.portalNews,
      () => _beginQueued(
        _news,
        'portal-news',
        ClassicOperationPriority.foreground,
        _api.portalNews,
        spec: ResourceCatalog.portalNews,
      ),
    );
  }

  Future<void> refreshNews() {
    if (_disposed) return Future<void>.value();
    return _beginQueued(
      _news,
      'portal-news',
      ClassicOperationPriority.user,
      _api.portalNews,
      spec: ResourceCatalog.portalNews,
      force: true,
    );
  }

  // ------------------------------------------------------------- activities

  Future<void> ensureActivities() {
    if (_disposed) return Future<void>.value();
    return _ensure(
      _activities,
      ResourceCatalog.activities,
      () => _beginQueued(
        _activities,
        'activities',
        ClassicOperationPriority.foreground,
        _api.activities,
        spec: ResourceCatalog.activities,
      ),
    );
  }

  Future<void> refreshActivities() {
    if (_disposed) return Future<void>.value();
    return _beginQueued(
      _activities,
      'activities',
      ClassicOperationPriority.user,
      _api.activities,
      spec: ResourceCatalog.activities,
      force: true,
    );
  }

  // ------------------------------------------------------- academic summary

  Future<void> ensureAcademicSummary() {
    if (_disposed) return Future<void>.value();
    return _ensure(
      _academicSummary,
      ResourceCatalog.academicSummary,
      () => _beginQueued(
        _academicSummary,
        'academic-summary',
        ClassicOperationPriority.foreground,
        _api.academicSummary,
        spec: ResourceCatalog.academicSummary,
      ),
    );
  }

  Future<void> refreshAcademicSummary() {
    if (_disposed) return Future<void>.value();
    return _beginQueued(
      _academicSummary,
      'academic-summary',
      ClassicOperationPriority.user,
      _api.academicSummary,
      spec: ResourceCatalog.academicSummary,
      force: true,
    );
  }

  // ------------------------------------------------------------- attendance

  Future<void> ensureAttendance() {
    if (_disposed) return Future<void>.value();
    return _ensureAttendanceCached();
  }

  Future<void> refreshAttendance() {
    if (_disposed) return Future<void>.value();
    return _loadAttendance(
      priority: ClassicOperationPriority.user,
      force: true,
    );
  }

  /// Reads attendance cache first, then triggers a refresh if stale.
  Future<void> _ensureAttendanceCached() {
    final slot = _attendance;
    final inFlight = slot.inFlight;
    if (inFlight != null) return inFlight.future;
    if (slot.value != null || slot.error != null) return Future<void>.value();
    final coordinator = _coordinator;
    if (coordinator == null || coordinator.accountKey == null) {
      return _loadAttendance(priority: ClassicOperationPriority.foreground);
    }
    final epoch = _epoch;
    final generation = ++slot.generation;
    slot.loading = true;
    final completer = Completer<void>();
    slot.inFlight = completer;
    _notify();
    unawaited(() async {
      try {
        List<CacheRecord<SubjectAttendance>> records = const [];
        try {
          records = await coordinator.readAllCachedAndHydrate(
            ResourceCatalog.attendance,
          );
        } catch (_) {}
        if (!_isCurrent(slot, epoch, generation)) return;
        if (records.isNotEmpty) {
          slot
            ..value = List<SubjectAttendance>.unmodifiable(
              records.map((r) => r.value),
            )
            ..loading = false;
          _notify();
        }
        if (!_isCurrent(slot, epoch, generation)) return;
        final needsRefresh =
            records.isEmpty ||
            records.any(
              (r) => coordinator.needsRefresh(ResourceCatalog.attendance, r),
            );
        if (!needsRefresh) {
          slot.loading = false;
          _notify();
          return;
        }
        await _loadAttendance(
          priority: ClassicOperationPriority.foreground,
          force: true,
        );
      } finally {
        if (!completer.isCompleted) completer.complete();
        if (identical(slot.inFlight, completer)) slot.inFlight = null;
      }
    }());
    return completer.future;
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

    // A retry is a composite operation too: it brackets the unscoped
    // `attendance` key so the attendance surface can report that a refresh is
    // in progress. The token keeps a retry and a running batch apart.
    final coordinator = _coordinator;
    final activityToken = coordinator?.beginCompositeActivity(
      ResourceCatalog.attendance.id,
    );

    unawaited(() async {
      try {
        SubjectAttendance? result;
        try {
          result = await _runOperationValue<SubjectAttendance>(
            'attendance-retry',
            ClassicOperationPriority.user,
            () => _api.attendanceFor(effectiveSection),
          );
        } catch (error) {
          result = SubjectAttendance(
            courseSection: effectiveSection,
            error: error,
          );
        }

        if (result == null) {
          // The operation was refused (session transition or poisoned
          // transport): leave the visible row untouched.
          _attendanceRetrying.remove(id);
          if (identical(_attendanceRetries[id], completer)) {
            _attendanceRetries.remove(id);
          }
          if (!completer.isCompleted) completer.complete();
          return;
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
            }
          }
          // The summary that owned this row may still be loading and would
          // overwrite the retry with its older result; keep the retry as an
          // override until that summary completes.
          if (_attendance.generation == summaryGeneration &&
              _attendance.loading) {
            _attendanceRetryOverrides[id] = result;
          }
          _attendanceRetrying.remove(id);
          _notify();
        }

        // A missing `.listing` scaffold is incomplete: keep the previous cached
        // row and count this attempt for this section only. The retry performed
        // its own read, so this is a new result — not a duplicate.
        if (result.error is ClassicIncompleteException &&
            _epoch == epoch &&
            _attendanceRetryEpoch == retryEpoch &&
            _coordinator != null &&
            _coordinator.accountKey != null) {
          _coordinator.recordIncomplete(
            spec: ResourceCatalog.attendance,
            scope: id,
          );
        }

        // Persist successful retry row to cache only when it still belongs to
        // the current session/retry epoch.
        if (result.error == null &&
            _epoch == epoch &&
            _attendanceRetryEpoch == retryEpoch &&
            _coordinator != null &&
            _coordinator.accountKey != null) {
          try {
            await _coordinator.record(
              spec: ResourceCatalog.attendance,
              value: result,
              scope: id,
            );
          } catch (_) {}
        }

        if (identical(_attendanceRetries[id], completer)) {
          _attendanceRetries.remove(id);
        }
        if (!completer.isCompleted) completer.complete();
      } finally {
        // Every terminal path ends here: success, failure, exception and a
        // refused operation.
        if (coordinator != null && activityToken != null) {
          coordinator.endCompositeActivity(
            ResourceCatalog.attendance.id,
            activityToken,
          );
        }
      }
    }());

    return completer.future;
  }

  Future<void> _loadAttendance({
    required ClassicOperationPriority priority,
    bool force = false,
  }) {
    final slot = _attendance;
    final epoch = _epoch;
    final generation = ++slot.generation;
    // Keep a previously shown list while the refresh runs: a failed refresh
    // must never turn cached attendance into an empty/error state.
    slot
      ..error = null
      ..loading = true;
    _attendanceProgress = null;
    _invalidateAttendanceRetries();

    final completer = Completer<void>();
    slot.inFlight = completer;
    _notify();

    // The attendance batch is one composite operation over many scoped
    // fetches, so its progress is reported on the unscoped `attendance` key.
    // The token keeps overlapping operations apart: the activity returns to
    // idle only when the last one finishes.
    final coordinator = _coordinator;
    final activityToken = coordinator?.beginCompositeActivity(
      ResourceCatalog.attendance.id,
    );

    unawaited(() async {
      var ran = false;
      try {
        await _queue.run<void>(
          label: 'attendance',
          priority: priority,
          body: (token) async {
            ran = true;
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
                        item.courseSection.courseSectionId ==
                        effective.courseSection.courseSectionId,
                  );
                  if (index >= 0) {
                    next[index] = effective;
                  } else {
                    next.add(effective);
                  }
                  slot.value = List<SubjectAttendance>.unmodifiable(next);
                  _notify();
                },
              );
              if (!_isCurrent(slot, epoch, generation)) return;
              final merged = List<SubjectAttendance>.of(result);
              for (final entry in _attendanceRetryOverrides.entries) {
                final index = merged.indexWhere(
                  (item) => item.courseSection.courseSectionId == entry.key,
                );
                if (index >= 0) {
                  merged[index] = entry.value;
                } else {
                  merged.add(entry.value);
                }
              }
              // Persist first, then publish: a failed persistence must not
              // make the screen believe the new list is safely stored.
              if (_coordinator != null && _coordinator.accountKey != null) {
                for (final subject in merged) {
                  final id = subject.courseSection.courseSectionId;
                  // A row that came from a retry was already reported by the
                  // retry itself: counting it again would count one failed
                  // attempt twice.
                  final reportedByRetry = _attendanceRetryOverrides.containsKey(
                    id,
                  );
                  if (subject.error != null) {
                    // A missing `.listing` scaffold is incomplete, not a value:
                    // keep the previous record and let the coordinator escalate
                    // after three consecutive incompletes.
                    if (!reportedByRetry &&
                        subject.error is ClassicIncompleteException) {
                      _coordinator.recordIncomplete(
                        spec: ResourceCatalog.attendance,
                        scope: id,
                      );
                    }
                    continue;
                  }
                  try {
                    await _coordinator.record(
                      spec: ResourceCatalog.attendance,
                      value: subject,
                      scope: id,
                    );
                  } catch (_) {}
                }
              }
              if (!_isCurrent(slot, epoch, generation)) return;

              slot
                ..value = List<SubjectAttendance>.unmodifiable(merged)
                ..loading = false;
              _attendanceProgress = null;
              _attendanceRetryOverrides.clear();
              _notify();
            } catch (error) {
              if (!_isCurrent(slot, epoch, generation)) return;
              // Stale-while-revalidate: keep cached value on failure
              if (slot.value != null) {
                slot.loading = false;
                _attendanceProgress = null;
                _notify();
              } else {
                slot
                  ..error = error
                  ..loading = false;
                _attendanceProgress = null;
                _notify();
              }
            }
          },
        );
      } on ClassicOperationRejected catch (error) {
        appLog('classicContent: "attendance" refused (${error.runtimeType})');
      } on ClassicOperationUnhealthy {
        appLog('classicContent: "attendance" skipped, transport unhealthy');
      } finally {
        // Every terminal path ends here: success, failure, exception,
        // cancellation, a refused queue and an unhealthy transport.
        if (coordinator != null && activityToken != null) {
          coordinator.endCompositeActivity(
            ResourceCatalog.attendance.id,
            activityToken,
          );
        }
        if (!ran && _isCurrent(slot, epoch, generation)) {
          // The operation never started: the slot must not stay loading.
          slot.loading = false;
          _notify();
        }
        if (_isCurrent(slot, epoch, generation) &&
            identical(slot.inFlight, completer)) {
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

  // ------------------------------------------------------------------ shared

  /// Runs [body] as one logical operation and returns its value.
  ///
  /// Returns null when the operation was refused, so the caller can leave the
  /// visible data untouched.
  Future<T?> _runOperationValue<T>(
    String label,
    ClassicOperationPriority priority,
    Future<T> Function() body,
  ) async {
    try {
      return await _queue.run<T>(
        label: label,
        priority: priority,
        body: (token) => body(),
      );
    } on ClassicOperationRejected catch (error) {
      appLog('classicContent: "$label" refused (${error.runtimeType})');
      return null;
    } on ClassicOperationUnhealthy {
      appLog('classicContent: "$label" skipped, transport unhealthy');
      return null;
    }
  }

  /// Cache-first ensure: reads from cache, publishes if available, then refreshes if stale.
  Future<void> _ensure<T>(
    _Slot<T> slot,
    ResourceSpec<T> spec,
    Future<void> Function() load,
  ) {
    final inFlight = slot.inFlight;
    if (inFlight != null) return inFlight.future;
    if (slot.value != null || slot.error != null) return Future<void>.value();
    final coordinator = _coordinator;
    if (coordinator == null || coordinator.accountKey == null) return load();
    final epoch = _epoch;
    final generation = ++slot.generation;
    slot.loading = true;
    final completer = Completer<void>();
    slot.inFlight = completer;
    _notify();
    unawaited(() async {
      try {
        CacheRecord<T>? record;
        try {
          record = await coordinator.readCached(spec);
        } catch (_) {
          record = null;
        }
        if (!_isCurrent(slot, epoch, generation)) return;
        if (record != null) {
          slot
            ..value = record.value
            ..loading = false;
          _notify();
        }
        if (!_isCurrent(slot, epoch, generation)) return;
        if (!coordinator.needsRefresh(spec, record)) {
          slot.loading = false;
          _notify();
          return;
        }
        await load();
      } finally {
        if (!completer.isCompleted) completer.complete();
        if (identical(slot.inFlight, completer)) slot.inFlight = null;
      }
    }());
    return completer.future;
  }

  /// Starts one logical load for [slot] under the queue permit.
  ///
  /// The slot is prepared synchronously, so concurrent callers join this
  /// operation instead of starting a second one; the fetch itself runs
  /// inside the queue body, which holds the permit for the whole call.
  ///
  /// Starting a newer operation bumps the slot generation, so the previous
  /// one can no longer write anything.
  Future<void> _beginQueued<T>(
    _Slot<T> slot,
    String label,
    ClassicOperationPriority priority,
    Future<T> Function() fetch, {
    ResourceSpec<T>? spec,
    bool force = false,
  }) {
    final epoch = _epoch;
    final generation = ++slot.generation;
    slot
      ..loading = true
      ..error = null;

    final completer = Completer<void>();
    slot.inFlight = completer;
    _notify();

    unawaited(() async {
      var ran = false;
      try {
        await _queue.run<void>(
          label: label,
          priority: priority,
          body: (token) async {
            ran = true;
            final coordinator = _coordinator;
            if (coordinator != null &&
                coordinator.accountKey != null &&
                spec != null) {
              // Use sync coordinator for cache write and stale-while-revalidate
              final result = await coordinator.sync<T>(
                spec: spec,
                fetch: fetch,
                force: force,
                isStale: () => !_isCurrent(slot, epoch, generation),
              );
              if (!_isCurrent(slot, epoch, generation)) return;
              if (result.value != null) {
                slot
                  ..value = result.value
                  ..loading = false;
                _notify();
              } else if (slot.value != null) {
                // Stale-while-revalidate: keep cached data on failed refresh
                slot.loading = false;
                _notify();
              } else if (result.outcome == SyncOutcome.cancelled) {
                // Cancelled: just stop loading, don't set error
                slot.loading = false;
                _notify();
              } else {
                slot
                  ..error =
                      result.error ?? StateError('sync ${result.outcome.name}')
                  ..loading = false;
                _notify();
              }
            } else {
              // Direct fetch without coordinator
              try {
                final value = await fetch();
                if (!_isCurrent(slot, epoch, generation)) return;
                slot
                  ..value = value
                  ..loading = false;
                _notify();
              } catch (error) {
                if (!_isCurrent(slot, epoch, generation)) return;
                // Stale-while-revalidate: keep cached value on failure
                if (slot.value != null) {
                  slot.loading = false;
                  _notify();
                } else {
                  slot
                    ..value = null
                    ..error = error
                    ..loading = false;
                  _notify();
                }
              }
            }
          },
        );
      } on ClassicOperationRejected catch (error) {
        appLog('classicContent: "$label" refused (${error.runtimeType})');
      } on ClassicOperationUnhealthy {
        appLog('classicContent: "$label" skipped, transport unhealthy');
      } finally {
        if (!ran && _isCurrent(slot, epoch, generation)) {
          // The operation never started: the slot must not stay loading.
          slot.loading = false;
          _notify();
        }
        if (_isCurrent(slot, epoch, generation) &&
            identical(slot.inFlight, completer)) {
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
    // Every attendance operation is invalidated here, so the composite
    // activity must not outlive them.
    _coordinator?.cancelCompositeActivity(ResourceCatalog.attendance.id);
    _resetState();
    _notify();
  }

  void _resetState() {
    _courses.reset();
    _news.reset();
    _activities.reset();
    _academicSummary.reset();
    _attendance.reset();
    _attendanceProgress = null;
    _invalidateAttendanceRetries();
  }

  /// Notifies listeners without rebuilding a locked tree mid-frame. The
  /// controller is shared by several widgets, and an `ensure*` call can start
  /// from `initState` of a card while a sibling is still being built.
  @override
  void notifyListeners() {
    if (_disposed) return;
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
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
  Completer<void>? inFlight;
  int generation = 0;

  void reset() {
    final pending = inFlight;
    inFlight = null;
    value = null;
    error = null;
    loading = false;
    // Release awaiters of an operation whose result is now guaranteed to be
    // discarded, instead of making them wait for the transport to return.
    if (pending != null && !pending.isCompleted) pending.complete();
  }
}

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
import '../../data/classic/classic_cache.dart';
import '../../data/classic/classic_cache_codec.dart';
import '../../data/classic/classic_errors.dart';
import '../../data/logging.dart';

/// Builds the API used by the controller. Tests inject this to observe or
/// gate individual calls without touching the real transport.
typedef ClassicApiFactory = ClassicApi Function(ClassicHtmlSource source);

class ClassicContentController extends ChangeNotifier {
  ClassicContentController({
    required ClassicHtmlSource source,
    ClassicApiFactory? apiFactory,
    ClassicCacheRepository? cacheRepository,
  }) : _api = (apiFactory ?? (source) => ClassicApi(source))(source),
       _cache = cacheRepository;

  final ClassicApi _api;
  final ClassicCacheRepository? _cache;

  static const _portalTtl = Duration(minutes: 5);
  static const _attendanceTtl = Duration(minutes: 10);
  static const _academicSummaryTtl = Duration(minutes: 15);

  List<ClassicCacheChange> get cacheChanges => _cache?.changes ?? const [];
  int get unseenCacheChangeCount => _cache?.unseenChangeCount ?? 0;

  bool get coursesCacheIsStale => _isCachedResourceStale('courses', _portalTtl);
  bool get newsCacheIsStale => _isCachedResourceStale('news', _portalTtl);
  bool get activitiesCacheIsStale =>
      _isCachedResourceStale('activities', _portalTtl);
  bool get academicSummaryCacheIsStale =>
      _isCachedResourceStale('academicSummary', _academicSummaryTtl);
  bool get attendanceCacheIsStale =>
      _isCachedResourceStale('attendance', _attendanceTtl);

  bool _isCachedResourceStale(String resource, Duration ttl) {
    if (_cache?.updatedAt(resource) == null) return false;
    return !(_cache?.isFresh(resource, ttl) ?? true);
  }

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
  bool _offlineOnly = false;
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

  /// Disables automatic and manual SIGAA list requests while the app is
  /// showing its durable offline fallback. Turning this off lets the next
  /// ensure call revalidate stale or missing resources normally.
  void setOfflineOnly(bool value) {
    if (_offlineOnly == value || _disposed) return;
    _offlineOnly = value;
    _notify();
  }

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
    return _ensure(_courses, 'courses', _portalTtl, refreshCourses);
  }

  Future<void> refreshCourses() {
    if (_disposed) return Future<void>.value();
    return _begin(
      _courses,
      _api.courseSections,
      resource: 'courses',
      encode: ClassicCacheCodec.encodeCourses,
    );
  }

  // ------------------------------------------------------------------- news

  Future<void> ensureNews() {
    if (_disposed) return Future<void>.value();
    return _ensure(_news, 'news', _portalTtl, refreshNews);
  }

  Future<void> refreshNews() {
    if (_disposed) return Future<void>.value();
    return _begin(
      _news,
      _api.portalNews,
      resource: 'news',
      encode: ClassicCacheCodec.encodeNews,
    );
  }

  // ------------------------------------------------------------- activities

  Future<void> ensureActivities() {
    if (_disposed) return Future<void>.value();
    return _ensure(_activities, 'activities', _portalTtl, refreshActivities);
  }

  Future<void> refreshActivities() {
    if (_disposed) return Future<void>.value();
    return _begin(
      _activities,
      _api.activities,
      resource: 'activities',
      encode: ClassicCacheCodec.encodeActivities,
    );
  }

  // ------------------------------------------------------- academic summary

  Future<void> ensureAcademicSummary() {
    if (_disposed) return Future<void>.value();
    return _ensure(
      _academicSummary,
      'academicSummary',
      _academicSummaryTtl,
      refreshAcademicSummary,
    );
  }

  Future<void> refreshAcademicSummary() {
    if (_disposed) return Future<void>.value();
    return _begin(
      _academicSummary,
      _api.academicSummary,
      resource: 'academicSummary',
      encode: ClassicCacheCodec.encodeAcademicSummary,
    );
  }

  // ------------------------------------------------------------- attendance

  Future<void> ensureAttendance() {
    if (_disposed) return Future<void>.value();
    return _ensure(
      _attendance,
      'attendance',
      _attendanceTtl,
      refreshAttendance,
    );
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
    if (_disposed || _offlineOnly) return Future<void>.value();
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
            final effective = _preserveCachedAttendanceOnError(
              result,
              next[index],
            );
            next[index] = effective;
            _attendance.value = List<SubjectAttendance>.unmodifiable(next);
          }
        }
        // The summary that owned this row may still be loading and would
        // overwrite the retry with its older result; keep the retry as an
        // override until that summary completes.
        if (_attendance.generation == summaryGeneration &&
            _attendance.loading) {
          final currentRows = _attendance.value ?? const <SubjectAttendance>[];
          SubjectAttendance? previous;
          for (final row in currentRows) {
            if (row.courseSection.courseSectionId == id) {
              previous = row;
              break;
            }
          }
          _attendanceRetryOverrides[id] =
              _preserveCachedAttendanceOnError(result, previous);
        }
        _attendanceRetrying.remove(id);
        _persistAttendanceRow(result);
        _persistAttendanceIfComplete();
        _notify();
      }

      if (identical(_attendanceRetries[id], completer)) {
        _attendanceRetries.remove(id);
      }
      if (!completer.isCompleted) completer.complete();
    }());

    return completer.future;
  }

  Future<void> _loadAttendance() {
    if (_disposed) return Future<void>.value();
    if (_offlineOnly) {
      _attendance
        ..loading = false
        ..error = const ClassicOfflineCacheMissException();
      _notify();
      return Future<void>.value();
    }
    final slot = _attendance;
    final epoch = _epoch;
    final generation = ++slot.generation;
    slot
      ..error = null
      ..loading = true;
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
            final current = slot.value;
            final next = current == null
                ? <SubjectAttendance>[]
                : List<SubjectAttendance>.of(current);
            final index = next.indexWhere(
              (item) =>
                  item.courseSection.courseSectionId ==
                  subject.courseSection.courseSectionId,
            );
            final previous = index >= 0 ? next[index] : null;
            final incoming = _attendanceRetryOverrides[id] ?? subject;
            final effective = _preserveCachedAttendanceOnError(
              incoming,
              previous,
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
        final previousRows = slot.value ?? const <SubjectAttendance>[];
        final merged = List<SubjectAttendance>.of(result);
        for (var i = 0; i < merged.length; i++) {
          final row = merged[i];
          SubjectAttendance? previous;
          for (final candidate in previousRows) {
            if (candidate.courseSection.courseSectionId ==
                row.courseSection.courseSectionId) {
              previous = candidate;
              break;
            }
          }
          merged[i] = _preserveCachedAttendanceOnError(row, previous);
        }
        for (final entry in _attendanceRetryOverrides.entries) {
          final index = merged.indexWhere(
            (item) => item.courseSection.courseSectionId == entry.key,
          );
          if (index >= 0) {
            merged[index] = _preserveCachedAttendanceOnError(
              entry.value,
              merged[index],
            );
          } else {
            merged.add(entry.value);
          }
        }
        slot
          ..value = List<SubjectAttendance>.unmodifiable(merged)
          ..loading = false;
        _attendanceProgress = null;
        _attendanceRetryOverrides.clear();
        _persistAttendanceIfComplete();
        _notify();
      } catch (error) {
        if (!_isCurrent(slot, epoch, generation)) return;
        slot
          ..error = error
          ..loading = false;
        _attendanceProgress = null;
        _notify();
      } finally {
        if (_isCurrent(slot, epoch, generation) &&
            identical(slot.inFlight, completer)) {
          slot.inFlight = null;
        }
        if (!completer.isCompleted) completer.complete();
      }
    }());

    return completer.future;
  }

  SubjectAttendance _preserveCachedAttendanceOnError(
    SubjectAttendance incoming,
    SubjectAttendance? previous,
  ) {
    if (incoming.error != null &&
        incoming.absences == null &&
        previous?.absences != null) {
      return SubjectAttendance(
        courseSection: incoming.courseSection,
        absences: previous!.absences,
        error: incoming.error,
      );
    }
    return incoming;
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

  /// Hydrates all available snapshots for the active SIGAA account. This is
  /// called before the linked WebView starts fetching, so offline screens can
  /// render immediately after app startup.
  Future<void> hydrateFromCache() async {
    if (_disposed || _cache == null || !_cache.isActive) return;
    final courses = _cache.readResource('courses');
    final news = _cache.readResource('news');
    final activities = _cache.readResource('activities');
    final summary = _cache.readResource('academicSummary');
    final attendance = _cache.readResource('attendance');

    if (courses != null) {
      try {
        _courses.value = ClassicCacheCodec.decodeCourses(courses);
      } catch (error) {
        appLog('classicCache: courses snapshot ignored (${error.runtimeType})');
      }
    }
    if (news != null) {
      try {
        _news.value = ClassicCacheCodec.decodeNews(news);
      } catch (error) {
        appLog('classicCache: news snapshot ignored (${error.runtimeType})');
      }
    }
    if (activities != null) {
      try {
        _activities.value = ClassicCacheCodec.decodeActivities(activities);
      } catch (error) {
        appLog(
          'classicCache: activities snapshot ignored (${error.runtimeType})',
        );
      }
    }
    if (summary != null) {
      try {
        _academicSummary.value =
            ClassicCacheCodec.decodeAcademicSummary(summary);
      } catch (error) {
        appLog(
          'classicCache: academic summary snapshot ignored (${error.runtimeType})',
        );
      }
    }
    if (attendance != null) {
      try {
        _attendance.value = ClassicCacheCodec.decodeAttendance(attendance);
      } catch (error) {
        appLog(
          'classicCache: attendance snapshot ignored (${error.runtimeType})',
        );
      }
    }
    _notify();
  }

  /// Persists a successfully retried row even when another class currently
  /// has an error. This keeps the offline snapshot and its change history
  /// accurate without replacing unrelated rows with transient failures.
  void _persistAttendanceRow(SubjectAttendance row) {
    if (row.error != null || _cache?.isActive != true) return;
    final previous = _cache!.readResource('attendance') ?? const {'items': []};
    final items = previous['items'];
    final rows = items is List
        ? items
              .whereType<Map>()
              .map((item) => Map<String, dynamic>.from(item))
              .toList()
        : <Map<String, dynamic>>[];
    final encoded = ClassicCacheCodec.encodeAttendance([row]);
    final nextItem = (encoded['items'] as List).single as Map<String, dynamic>;
    final id = row.courseSection.courseSectionId;
    final index = rows.indexWhere((item) {
      final course = item['course'];
      return course is Map && course['courseSectionId'] == id;
    });
    if (index >= 0) {
      rows[index] = nextItem;
    } else {
      rows.add(nextItem);
    }
    unawaited(
      _cache!.writeResource(
        'attendance',
        {'items': rows},
        // A row retry updates only part of the summary, so the whole resource
        // must be revalidated before its TTL can suppress another scrape.
        complete: false,
      ),
    );
  }

  /// Persists a complete attendance snapshot only. Partial/error rows describe
  /// a failed scrape and must never replace the previous successful snapshot.
  void _persistAttendanceIfComplete() {
    final rows = _attendance.value;
    if (rows == null || rows.any((row) => row.error != null)) return;
    unawaited(
      _cache?.writeResource(
            'attendance',
            ClassicCacheCodec.encodeAttendance(rows),
          ) ??
          Future<void>.value(),
    );
  }

  /// Marks detected changes as seen after the user dismisses the overview card.
  Future<void> markCacheChangesSeen() async {
    await _cache?.markChangesSeen();
    _notify();
  }

  // ------------------------------------------------------------------ shared

  /// Returns the existing data immediately, joins an operation already in
  /// flight, or starts the first load. An error is left untouched: retrying is
  /// always an explicit UI action.
  Future<void> _ensure<T>(
    _Slot<T> slot,
    String resource,
    Duration ttl,
    Future<void> Function() refresh,
  ) {
    if (_offlineOnly) {
      if (slot.value == null && slot.error == null) {
        slot.error = const ClassicOfflineCacheMissException();
        _notify();
      }
      return Future<void>.value();
    }
    final inFlight = slot.inFlight;
    if (inFlight != null) return inFlight.future;
    if (slot.value != null) {
      // A failed refresh is surfaced to the UI and must not be retried on every
      // rebuild. Manual pull-to-refresh remains available.
      if (slot.error != null) return Future<void>.value();
      // Serve the persisted snapshot immediately. A stale snapshot triggers a
      // background refresh; callers never have to wait for SIGAA to render it.
      if (_cache?.isFresh(resource, ttl) == false && !slot.loading) {
        unawaited(refresh());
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
    String? resource,
    Map<String, dynamic> Function(T value)? encode,
  }) {
    if (_offlineOnly) {
      slot
        ..loading = false
        ..error = const ClassicOfflineCacheMissException();
      _notify();
      return Future<void>.value();
    }
    final epoch = _epoch;
    final generation = ++slot.generation;
    slot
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
          ..loading = false;
        if (resource != null && encode != null) {
          unawaited(
            _cache?.writeResource(resource, encode(value)) ??
                Future<void>.value(),
          );
        }
        _notify();
      } catch (error) {
        if (!_isCurrent(slot, epoch, generation)) return;
        // Keep the last successful snapshot available when refresh fails.
        // The error remains exposed so the UI can explain that it is stale.
        slot
          ..error = error
          ..loading = false;
        _notify();
      } finally {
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

/// Schema and metadata for the persistent classic-academic cache.
///
/// Pure Dart (no Flutter imports) so storage can be used from background
/// isolates and exercised in plain unit tests.
library;

/// Version of the on-disk snapshot format. Bump only with an explicit
/// migration or invalidation path in [ClassicAcademicCache].
const int classicCacheSchemaVersion = 1;

/// Provenance marker stored with every entry.
///
/// The marker is written by the checked producer paths — the
/// `ClassicAcademicSyncService` record/refresh methods, which only ever
/// persist parsed classic SIGAA models — and is re-verified on read by
/// [ClassicCacheEntry.fromJson], which rejects entries carrying any other
/// source. Storage itself does not police origin: `ClassicAcademicCache.mutate`
/// accepts whatever entry map its callback returns, so every producer must set
/// this source explicitly and REST/provisional data must never create an
/// entry with it.
const String classicCacheSource = 'classicSigaa';

/// Cacheable resources. Each resource has its own entry in the snapshot so a
/// refresh of one never overwrites another.
enum ClassicCacheResource {
  courseSections,
  grades,
  academicSummary,
  portalNews,
  activities,
  attendance,
  lessons,
  participants,
  courseNews,
  tasks,
  quizzes,
}

extension ClassicCacheResourceKey on ClassicCacheResource {
  /// Stable key; subject-scoped resources append `:<courseSectionId>`.
  String keyFor([String? courseSectionId]) {
    final base = name;
    if (courseSectionId == null) return base;
    return '$base:$courseSectionId';
  }
}

/// Outcome of the most recent refresh attempt for a resource.
enum ClassicCacheOutcome { success, partial, empty, failed, authRequired, skipped }

/// Whether the stored data reflects a full successful scrape of the resource.
enum ClassicCacheCompleteness { complete, partial, unknown }

/// Per-subject grade entry. [component] is null only when [status] is
/// [GradeEntryStatus.empty], which means classic SIGAA authoritatively reported
/// that the section has no grade report.
enum GradeEntryStatus { complete, empty }

class CachedGradeEntry {
  const CachedGradeEntry({
    required this.courseSectionId,
    required this.description,
    required this.status,
    required this.scrapedAt,
    this.componentJson,
  });

  final String courseSectionId;
  final String description;
  final GradeEntryStatus status;
  final DateTime scrapedAt;
  final Map<String, dynamic>? componentJson;

  Map<String, dynamic> toJson() => {
    'courseSectionId': courseSectionId,
    'description': description,
    'status': status.name,
    'scrapedAt': scrapedAt.toUtc().toIso8601String(),
    'component': componentJson,
  };

  static CachedGradeEntry? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['courseSectionId'];
    final description = raw['description'];
    final status = GradeEntryStatus.values
        .where((value) => value.name == raw['status'])
        .firstOrNull;
    final rawScrapedAt = raw['scrapedAt'];
    final scrapedAt = rawScrapedAt is String ? DateTime.tryParse(rawScrapedAt) : null;
    if (id is! String ||
        id.isEmpty ||
        description is! String ||
        status == null ||
        scrapedAt == null) {
      return null;
    }
    final component = raw['component'];
    return CachedGradeEntry(
      courseSectionId: id,
      description: description,
      status: status,
      scrapedAt: scrapedAt,
      componentJson: component is Map ? Map<String, dynamic>.from(component) : null,
    );
  }
}

/// Metadata + payload of one cache entry.
class ClassicCacheEntry {
  const ClassicCacheEntry({
    required this.resourceKey,
    required this.courseSectionId,
    required this.source,
    required this.lastAttemptAt,
    required this.lastSuccessAt,
    required this.lastOutcome,
    required this.completeness,
    required this.refreshRunning,
    this.refreshStartedAt,
    this.refreshPasses = 0,
    this.refreshPassIds = const [],
    this.refreshLatestPassId,
    this.lastErrorKind,
    this.data,
  });

  final String resourceKey;
  final String? courseSectionId;
  final String source;
  final DateTime? lastAttemptAt;
  final DateTime? lastSuccessAt;
  final ClassicCacheOutcome? lastOutcome;
  final ClassicCacheCompleteness completeness;
  final bool refreshRunning;
  final DateTime? refreshStartedAt;

  /// Number of grade passes currently running for this resource. A finishing
  /// pass only clears the persisted running marker when this reaches zero.
  final int refreshPasses;

  /// Tokens of the individual refresh passes currently owning this marker.
  /// Each pass releases only its own token; legacy snapshots without tokens
  /// fall back to [refreshPasses].
  final List<String> refreshPassIds;

  /// Most recently started pass token. Only that pass may settle the resource
  /// outcome; older passes finishing late only release their own ownership so
  /// they cannot overwrite a newer pass's result.
  final String? refreshLatestPassId;
  final String? lastErrorKind;

  /// Resource payload. Only parsed, safe domain models (JSON) are stored.
  final Map<String, dynamic>? data;

  bool get hasData => data != null;

  ClassicCacheEntry copyWith({
    DateTime? lastAttemptAt,
    Object? lastSuccessAt = _keep,
    Object? lastOutcome = _keep,
    ClassicCacheCompleteness? completeness,
    bool? refreshRunning,
    Object? refreshStartedAt = _keep,
    Object? refreshPasses = _keep,
    Object? refreshPassIds = _keep,
    Object? refreshLatestPassId = _keep,
    Object? lastErrorKind = _keep,
    Object? data = _keep,
  }) => ClassicCacheEntry(
    resourceKey: resourceKey,
    courseSectionId: courseSectionId,
    source: source,
    lastAttemptAt: lastAttemptAt ?? this.lastAttemptAt,
    lastSuccessAt: identical(lastSuccessAt, _keep)
        ? this.lastSuccessAt
        : lastSuccessAt as DateTime?,
    lastOutcome: identical(lastOutcome, _keep)
        ? this.lastOutcome
        : lastOutcome as ClassicCacheOutcome?,
    completeness: completeness ?? this.completeness,
    refreshRunning: refreshRunning ?? this.refreshRunning,
    refreshStartedAt: identical(refreshStartedAt, _keep)
        ? this.refreshStartedAt
        : refreshStartedAt as DateTime?,
    refreshPasses: identical(refreshPasses, _keep) ? this.refreshPasses : refreshPasses as int,
    refreshPassIds: identical(refreshPassIds, _keep)
        ? this.refreshPassIds
        : refreshPassIds as List<String>,
    refreshLatestPassId: identical(refreshLatestPassId, _keep)
        ? this.refreshLatestPassId
        : refreshLatestPassId as String?,
    lastErrorKind: identical(lastErrorKind, _keep) ? this.lastErrorKind : lastErrorKind as String?,
    data: identical(data, _keep) ? this.data : data as Map<String, dynamic>?,
  );

  Map<String, dynamic> toJson() => {
    'resourceKey': resourceKey,
    'courseSectionId': courseSectionId,
    'source': source,
    'lastAttemptAt': lastAttemptAt?.toUtc().toIso8601String(),
    'lastSuccessAt': lastSuccessAt?.toUtc().toIso8601String(),
    'lastOutcome': lastOutcome?.name,
    'completeness': completeness.name,
    'refreshRunning': refreshRunning,
    'refreshStartedAt': refreshStartedAt?.toUtc().toIso8601String(),
    'refreshPasses': refreshPasses,
    'refreshPassIds': refreshPassIds,
    'refreshLatestPassId': refreshLatestPassId,
    'lastErrorKind': lastErrorKind,
    'data': data,
  };

  static ClassicCacheEntry? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final resourceKey = raw['resourceKey'];
    if (resourceKey is! String || resourceKey.isEmpty) return null;
    final source = raw['source'];
    if (source is! String || source != classicCacheSource) return null;

    final completenessName = raw['completeness'];
    if (completenessName is! String) return null;
    final completeness = ClassicCacheCompleteness.values
        .where((value) => value.name == completenessName)
        .firstOrNull;
    if (completeness == null) return null;

    final courseSectionId = raw['courseSectionId'];
    if (courseSectionId != null && courseSectionId is! String) return null;

    final outcomeName = raw['lastOutcome'];
    if (outcomeName != null && outcomeName is! String) return null;
    final outcome = outcomeName == null
        ? null
        : ClassicCacheOutcome.values.where((v) => v.name == outcomeName).firstOrNull;
    if (outcomeName != null && outcome == null) return null;

    DateTime? parseNullableDate(Object? value, String field) {
      if (value == null) return null;
      if (value is! String) return null;
      return DateTime.tryParse(value);
    }

    final lastAttemptAt = parseNullableDate(raw['lastAttemptAt'], 'lastAttemptAt');
    final lastSuccessAt = parseNullableDate(raw['lastSuccessAt'], 'lastSuccessAt');
    final refreshStartedAt = parseNullableDate(raw['refreshStartedAt'], 'refreshStartedAt');
    if ((raw['lastAttemptAt'] != null && lastAttemptAt == null) ||
        (raw['lastSuccessAt'] != null && lastSuccessAt == null) ||
        (raw['refreshStartedAt'] != null && refreshStartedAt == null)) {
      return null;
    }

    final refreshRunning = raw['refreshRunning'];
    if (refreshRunning is! bool) return null;

    final refreshPassesRaw = raw['refreshPasses'];
    if (refreshPassesRaw != null && (refreshPassesRaw is! int || refreshPassesRaw < 0)) {
      return null;
    }
    // Legacy snapshots predate the active-pass count; a running marker
    // without one represents a single pass.
    final refreshPasses = refreshPassesRaw as int? ?? (refreshRunning ? 1 : 0);

    final refreshPassIdsRaw = raw['refreshPassIds'];
    if (refreshPassIdsRaw != null && refreshPassIdsRaw is! List) return null;
    final refreshPassIds = <String>[];
    if (refreshPassIdsRaw is List) {
      for (final id in refreshPassIdsRaw) {
        if (id is! String || id.isEmpty || refreshPassIds.contains(id)) {
          return null;
        }
        refreshPassIds.add(id);
      }
    }
    final refreshLatestPassIdRaw = raw['refreshLatestPassId'];
    if (refreshLatestPassIdRaw != null &&
        (refreshLatestPassIdRaw is! String || refreshLatestPassIdRaw.isEmpty)) {
      return null;
    }

    final lastErrorKind = raw['lastErrorKind'];
    if (lastErrorKind != null && lastErrorKind is! String) return null;

    final data = raw['data'];
    if (data != null && data is! Map) return null;

    return ClassicCacheEntry(
      resourceKey: resourceKey,
      courseSectionId: courseSectionId as String?,
      source: source,
      lastAttemptAt: lastAttemptAt,
      lastSuccessAt: lastSuccessAt,
      lastOutcome: outcome,
      completeness: completeness,
      refreshRunning: refreshRunning,
      refreshStartedAt: refreshStartedAt,
      refreshPasses: refreshPasses,
      refreshPassIds: List<String>.unmodifiable(refreshPassIds),
      refreshLatestPassId: refreshLatestPassIdRaw as String?,
      lastErrorKind: lastErrorKind as String?,
      data: data is Map ? Map<String, dynamic>.from(data) : null,
    );
  }
}

/// Decodes the [ClassicCacheEntry.data] map into a `Map<String, CachedGradeEntry>`.
/// Returns an empty map when `data` is null, so callers can safely iterate
/// without null checks.
Map<String, CachedGradeEntry> decodeGradeEntries(Map<String, dynamic>? data) {
  if (data == null) return {};
  final result = <String, CachedGradeEntry>{};
  data.forEach((courseSectionId, rawEntry) {
    final entry = CachedGradeEntry.fromJson(rawEntry);
    // Subject identity is the entry's own courseSectionId; a corrupted map key
    // that disagrees with it must never re-home one subject's grades under
    // another subject's identity.
    if (entry != null && entry.courseSectionId == courseSectionId) {
      result[courseSectionId] = entry;
    }
  });
  return result;
}

/// Encodes a `Map<String, CachedGradeEntry>` into the `Map<String, dynamic>` format
/// stored in a [ClassicCacheEntry.data] field. Each entry is serialized via [CachedGradeEntry.toJson].
Map<String, dynamic> encodeGradeEntries(Map<String, CachedGradeEntry> subjects) {
  final result = <String, dynamic>{};
  for (final entry in subjects.values) {
    result[entry.courseSectionId] = entry.toJson();
  }
  return result;
}

const Object _keep = Object();

/// A meaningful change detected between two classic snapshots of one resource.
class ClassicCacheChange {
  const ClassicCacheChange({
    required this.resourceKey,
    required this.detectedAt,
    required this.description,
  });

  final String resourceKey;
  final DateTime detectedAt;
  final String description;

  Map<String, dynamic> toJson() => {
    'resourceKey': resourceKey,
    'detectedAt': detectedAt.toUtc().toIso8601String(),
    'description': description,
  };

  static ClassicCacheChange? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final key = raw['resourceKey'];
    final detectedAt = DateTime.tryParse(raw['detectedAt'] as String? ?? '');
    final description = raw['description'];
    if (key is! String || detectedAt == null || description is! String) return null;
    return ClassicCacheChange(
      resourceKey: key,
      detectedAt: detectedAt,
      description: description,
    );
  }
}

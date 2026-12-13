/// The Tier 1 resource registry (plan §1.1, §2, §6).
///
/// One [ResourceSpec] is the single declaration of everything the cache and
/// the sync coordinator need to know about a resource: its cache codec, its
/// three time policies, its prefetch priority, its dependencies and whether a
/// change is worth surfacing to the user.
///
/// Tier 2 resources are deliberately absent (plan §1.2, §13): they need a live
/// JSF document and are not written by this phase.
library;

import '../../core/models/classic.dart';
import '../../core/models/grades.dart';
import '../../core/models/schedule.dart';
import '../../core/models/user.dart';
import '../cache/cache_codec.dart';
import '../cache/codecs/api_models.dart';
import '../cache/codecs/classic_models.dart';
import 'classic_operation_queue.dart';

/// Declarative metadata for one cacheable resource.
///
/// [isComplete] evaluates a fetched value, not a raw page: the existing
/// parsers already throw when their structural scaffold is missing, so a
/// successful fetch is structurally complete. The predicate exists for
/// authoritative-empty checks and for tests that inject malformed values.
class ResourceSpec<T> {
  /// Creates a resource declaration.
  const ResourceSpec({
    required this.id,
    required this.codec,
    required this.softTtl,
    required this.maxTrustedAge,
    this.dependencies = const <String>[],
    this.priority = ClassicOperationPriority.foreground,
    this.notifyOnChange = true,
    this.isComplete,
  });

  /// Stable cache resource name, matching [CacheCodec.resource] and the
  /// `resource` field of the persisted envelope.
  final String id;

  /// Encoder/decoder/digest owner for this resource.
  final CacheCodec<T> codec;

  /// Age at which the value becomes [stale] and a refresh is scheduled.
  /// Crossing it never deletes data.
  final Duration softTtl;

  /// Age at which the value becomes unverified. Crossing it never deletes
  /// data.
  final Duration maxTrustedAge;

  /// Resource ids that should be fetched first (coordination order only; it is
  /// not a hard data dependency).
  final List<String> dependencies;

  /// Logical operation priority used when a fetch is coordinated.
  final ClassicOperationPriority priority;

  /// Whether a meaningful digest change should produce a [SyncNotice].
  final bool notifyOnChange;

  /// Optional completeness predicate applied to the fetched value.
  final bool Function(T value)? isComplete;

  /// Whether [value] is structurally complete. Defaults to true.
  bool isValueComplete(T value) => isComplete?.call(value) ?? true;

  @override
  String toString() => 'ResourceSpec($id)';
}

/// The nine Tier 1 resources with the time policies from plan §1.3.
abstract final class ResourceCatalog {
  /// Profile from meu IFSC. Not user-notified (identity changes are rare and a
  /// relink covers them).
  static const ResourceSpec<UserProfile> profile = ResourceSpec<UserProfile>(
    id: 'profile',
    codec: ProfileCodec(),
    softTtl: Duration(days: 7),
    maxTrustedAge: Duration(days: 30),
    notifyOnChange: false,
  );

  /// Current enrollments. Notified on a semester change (digest change).
  static const ResourceSpec<List<Enrollment>> enrollments =
      ResourceSpec<List<Enrollment>>(
        id: 'enrollments',
        codec: EnrollmentListCodec(),
        softTtl: Duration(hours: 24),
        maxTrustedAge: Duration(days: 30),
        dependencies: <String>['profile'],
      );

  /// Weekly schedule. Depends on the enrollment's student id.
  static const ResourceSpec<List<ScheduleDay>> schedule =
      ResourceSpec<List<ScheduleDay>>(
        id: 'schedule',
        codec: ScheduleListCodec(),
        softTtl: Duration(hours: 12),
        maxTrustedAge: Duration(days: 30),
        dependencies: <String>['enrollments'],
        notifyOnChange: true,
      );

  /// Enrolled classes ("Componente Curricular").
  static const ResourceSpec<List<CourseSection>> courses =
      ResourceSpec<List<CourseSection>>(
        id: 'courses',
        codec: CourseSectionsCodec(),
        softTtl: Duration(hours: 6),
        maxTrustedAge: Duration(days: 30),
        dependencies: <String>['enrollments'],
      );

  /// Portal news previews. Coordination-only change notification.
  static const ResourceSpec<List<PortalNews>> portalNews =
      ResourceSpec<List<PortalNews>>(
        id: 'portal_news',
        codec: PortalNewsListCodec(),
        softTtl: Duration(minutes: 30),
        maxTrustedAge: Duration(days: 14),
        notifyOnChange: false,
      );

  /// Portal activities.
  static const ResourceSpec<List<Activity>> activities =
      ResourceSpec<List<Activity>>(
        id: 'activities',
        codec: ActivitiesCodec(),
        softTtl: Duration(minutes: 15),
        maxTrustedAge: Duration(days: 14),
      );

  /// Academic indices singleton.
  static const ResourceSpec<AcademicSummary> academicSummary =
      ResourceSpec<AcademicSummary>(
        id: 'academic_summary',
        codec: AcademicSummaryCodec(),
        softTtl: Duration(hours: 24),
        maxTrustedAge: Duration(days: 30),
        notifyOnChange: false,
      );

  /// One class's attendance. The cache key is scoped by `courseSectionId`.
  static const ResourceSpec<SubjectAttendance> attendance =
      ResourceSpec<SubjectAttendance>(
        id: 'attendance',
        codec: AttendanceCodec(),
        softTtl: Duration(minutes: 30),
        maxTrustedAge: Duration(days: 14),
        dependencies: <String>['courses'],
        // An error row is a failed read, never a value to persist. A class with
        // no attendance submenu has `absences == null` and `error == null`,
        // which is authoritative empty and may clear the previous record.
        isComplete: _attendanceComplete,
      );

  /// One subject's grade report. Scoped by `courseSectionId`.
  static const ResourceSpec<GradeComponent> grades =
      ResourceSpec<GradeComponent>(
        id: 'grades',
        codec: GradesCodec(),
        softTtl: Duration(minutes: 30),
        maxTrustedAge: Duration(days: 14),
        dependencies: <String>['courses'],
        // The parser already enforces the report table and row scaffold and
        // throws [ClassicIncompleteException] when it is missing, so a parsed
        // value with a description is structurally complete. An empty units
        // list is authoritative empty and is allowed to clear the record.
        isComplete: _gradesComplete,
      );

  static bool _attendanceComplete(SubjectAttendance value) => value.error == null;

  static bool _gradesComplete(GradeComponent value) =>
      value.description.isNotEmpty;

  /// Every Tier 1 resource, in startup order (profile → … → attendance).
  static const List<ResourceSpec<Object?>> tier1 = <ResourceSpec<Object?>>[
    profile,
    enrollments,
    schedule,
    courses,
    grades,
    attendance,
    portalNews,
    activities,
    academicSummary,
  ];

  /// Looks a resource up by its stable id.
  static ResourceSpec<Object?>? byId(String id) {
    for (final spec in tier1) {
      if (spec.id == id) return spec;
    }
    return null;
  }

  /// Returns [specs] ordered so that every dependency precedes its dependents.
  ///
  /// The input order is preserved between unrelated resources, which keeps the
  /// startup plan deterministic (plan §7.1). Unknown dependencies are ignored.
  static List<ResourceSpec<Object?>> orderByDependencies(
    Iterable<ResourceSpec<Object?>> specs,
  ) {
    final remaining = <ResourceSpec<Object?>>[...specs];
    final ordered = <ResourceSpec<Object?>>[];
    final done = <String>{};
    while (remaining.isNotEmpty) {
      var progressed = false;
      for (var i = 0; i < remaining.length; i++) {
        final spec = remaining[i];
        if (spec.dependencies.every(done.contains)) {
          ordered.add(spec);
          done.add(spec.id);
          remaining.removeAt(i);
          progressed = true;
          break;
        }
      }
      if (!progressed) {
        // A dependency cycle or a missing dependency would otherwise loop
        // forever. Keep the remaining input order; coordination is best-effort.
        ordered.addAll(remaining);
        break;
      }
    }
    return ordered;
  }
}

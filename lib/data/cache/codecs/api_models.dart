/// Codecs for persisted models returned by the provider's JSON API.
///
/// Covers the profile, enrollment, and schedule resources (plan §1.1). The
/// models themselves stay serialization-free; this file owns the on-disk
/// shape. Every decoder funnels its values through the helpers in
/// `cache_codec.dart`, so malformed input surfaces as a `CacheCodecException`
/// rather than a raw `TypeError` or `CastError`.
library;

import '../../../models.dart';
import '../cache_codec.dart';

/// Encodes and decodes a [UserProfile] under the `profile` resource.
///
/// The encoded payload is a map of the four identity fields. Round trip:
/// encode → decode preserves every field. All fields are required, so a
/// missing key throws instead of becoming an empty string.
class ProfileCodec implements CacheCodec<UserProfile> {
  /// Creates a stateless profile codec.
  const ProfileCodec();

  @override
  String get resource => 'profile';

  @override
  Map<String, Object?> encode(UserProfile value) {
    return <String, Object?>{
      'username': value.username,
      'name': value.name,
      'surname': value.surname,
      'email': value.email,
    };
  }

  @override
  UserProfile decode(Map<String, Object?> json) {
    return UserProfile(
      username: decodeString(json['username'], 'username'),
      name: decodeString(json['name'], 'name'),
      surname: decodeString(json['surname'], 'surname'),
      email: decodeString(json['email'], 'email'),
    );
  }

  /// Hashes the encoded profile; the field set has no ordering concerns.
  @override
  String digest(UserProfile value) => digestOf(encode(value));
}

/// Encodes and decodes a list of [Enrollment]s under the `enrollments`
/// resource.
///
/// The cache envelope stores a map, so the list lives under `items`. The
/// sibling order returned by the API is not meaningful, therefore [digest]
/// sorts the projection by `(year, term, enrollmentNumber)` before hashing.
/// Round trip: encode → decode preserves every field.
class EnrollmentListCodec implements CacheCodec<List<Enrollment>> {
  /// Creates a stateless enrollment-list codec.
  const EnrollmentListCodec();

  @override
  String get resource => 'enrollments';

  @override
  Map<String, Object?> encode(List<Enrollment> value) {
    return <String, Object?>{
      'items': value.map(_encodeEnrollment).toList(growable: false),
    };
  }

  @override
  List<Enrollment> decode(Map<String, Object?> json) {
    return decodeList(
      json['items'],
      'items',
    ).map(_decodeEnrollment).toList(growable: false);
  }

  /// Hashes the entries in a semantic order, independent of API sibling order.
  @override
  String digest(List<Enrollment> value) {
    final sorted = [...value]..sort(_compareEnrollments);
    return digestOf(sorted.map(_encodeEnrollment).toList(growable: false));
  }

  Map<String, Object?> _encodeEnrollment(Enrollment value) {
    return <String, Object?>{
      'enrollmentNumber': value.enrollmentNumber,
      'studentId': value.studentId,
      'course': value.course,
      'year': value.year,
      'term': value.term,
    };
  }

  Enrollment _decodeEnrollment(Object? raw) {
    final json = decodeMap(raw, 'enrollment');
    return Enrollment(
      enrollmentNumber: decodeInt(json['enrollmentNumber'], 'enrollmentNumber'),
      studentId: decodeInt(json['studentId'], 'studentId'),
      course: decodeString(json['course'], 'course'),
      year: decodeInt(json['year'], 'year'),
      term: decodeInt(json['term'], 'term'),
    );
  }

  /// Orders by the declared identity first, then by remaining fields so the
  /// digest is deterministic even for otherwise equal identities.
  int _compareEnrollments(Enrollment a, Enrollment b) {
    var result = a.year.compareTo(b.year);
    if (result != 0) {
      return result;
    }
    result = a.term.compareTo(b.term);
    if (result != 0) {
      return result;
    }
    result = a.enrollmentNumber.compareTo(b.enrollmentNumber);
    if (result != 0) {
      return result;
    }
    result = a.studentId.compareTo(b.studentId);
    if (result != 0) {
      return result;
    }
    return a.course.compareTo(b.course);
  }
}

/// Encodes and decodes a weekly [ScheduleDay] list under the `schedule`
/// resource.
///
/// The cache envelope stores a map, so the day list lives under `days`. Each
/// day carries its classes as a list of maps; `start`/`end` remain strings and
/// are never parsed into times. [digest] sorts days by `weekday` and classes
/// by `order` then `courseName`, because neither ordering is semantic for the
/// user. Round trip: encode → decode preserves every field.
class ScheduleListCodec implements CacheCodec<List<ScheduleDay>> {
  /// Creates a stateless schedule codec.
  const ScheduleListCodec();

  @override
  String get resource => 'schedule';

  @override
  Map<String, Object?> encode(List<ScheduleDay> value) {
    return <String, Object?>{
      'days': value.map(_encodeDay).toList(growable: false),
    };
  }

  @override
  List<ScheduleDay> decode(Map<String, Object?> json) {
    return decodeList(
      json['days'],
      'days',
    ).map(_decodeDay).toList(growable: false);
  }

  /// Hashes the schedule in a semantic order, independent of API ordering.
  @override
  String digest(List<ScheduleDay> value) {
    final sortedDays = [...value]..sort(_compareDays);
    final projection = sortedDays
        .map((day) {
          final classes = [...day.classes]..sort(_compareClasses);
          return <String, Object?>{
            'weekday': day.weekday,
            'weekdayLabel': day.weekdayLabel,
            'classes': classes.map(_encodeClass).toList(growable: false),
          };
        })
        .toList(growable: false);
    return digestOf(projection);
  }

  Map<String, Object?> _encodeDay(ScheduleDay value) {
    return <String, Object?>{
      'weekday': value.weekday,
      'weekdayLabel': value.weekdayLabel,
      'classes': value.classes.map(_encodeClass).toList(growable: false),
    };
  }

  Map<String, Object?> _encodeClass(ClassSession value) {
    return <String, Object?>{
      'courseName': value.courseName,
      'active': value.active,
      'location': value.location,
      'start': value.start,
      'end': value.end,
      'order': value.order,
    };
  }

  ScheduleDay _decodeDay(Object? raw) {
    final json = decodeMap(raw, 'schedule day');
    return ScheduleDay(
      weekday: decodeInt(json['weekday'], 'weekday'),
      weekdayLabel: decodeString(json['weekdayLabel'], 'weekdayLabel'),
      classes: decodeList(
        json['classes'],
        'classes',
      ).map(_decodeClass).toList(growable: false),
    );
  }

  ClassSession _decodeClass(Object? raw) {
    final json = decodeMap(raw, 'class');
    return ClassSession(
      courseName: decodeString(json['courseName'], 'courseName'),
      active: decodeBool(json['active'], 'active'),
      location: decodeString(json['location'], 'location'),
      start: decodeString(json['start'], 'start'),
      end: decodeString(json['end'], 'end'),
      order: decodeInt(json['order'], 'order'),
    );
  }

  /// Orders days by their provider weekday; the label only breaks ties.
  int _compareDays(ScheduleDay a, ScheduleDay b) {
    final result = a.weekday.compareTo(b.weekday);
    if (result != 0) {
      return result;
    }
    return a.weekdayLabel.compareTo(b.weekdayLabel);
  }

  /// Orders classes by slot and course name, then by the remaining fields so
  /// the digest is deterministic even for otherwise equal classes.
  int _compareClasses(ClassSession a, ClassSession b) {
    var result = a.order.compareTo(b.order);
    if (result != 0) {
      return result;
    }
    result = a.courseName.compareTo(b.courseName);
    if (result != 0) {
      return result;
    }
    result = a.start.compareTo(b.start);
    if (result != 0) {
      return result;
    }
    result = a.end.compareTo(b.end);
    if (result != 0) {
      return result;
    }
    result = a.location.compareTo(b.location);
    if (result != 0) {
      return result;
    }
    if (a.active == b.active) {
      return 0;
    }
    return a.active ? -1 : 1;
  }
}

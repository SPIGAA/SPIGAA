/// Cache codecs for the models parsed from the SIGAA (JSF) website.
///
/// Each codec persists only the fields the app needs to render offline.
/// Navigation metadata ([JsfForm]) is never encoded (plan §5.1).
library;

import '../cache_codec.dart';
import '../../../models.dart';

/// Codec for the enrolled-class list (portal "Componente Curricular").
///
/// Round-trips [CourseSection] values. The list is encoded as
/// `{items: [{id, name, location, schedule}]}`; [digest] sorts by `id`
/// because the portal's display order is not semantic.
class CourseSectionsCodec implements CacheCodec<List<CourseSection>> {
  /// Creates a stateless course-section codec.
  const CourseSectionsCodec();

  @override
  String get resource => 'courses';

  @override
  Map<String, Object?> encode(List<CourseSection> value) {
    return <String, Object?>{
      'items': <Object?>[
        for (final section in value) _encodeCourseSection(section),
      ],
    };
  }

  @override
  List<CourseSection> decode(Map<String, Object?> json) {
    final items = decodeList(json['items'], 'items');
    return <CourseSection>[
      for (final item in items)
        _decodeCourseSection(decodeMap(item, 'items[]')),
    ];
  }

  @override
  String digest(List<CourseSection> value) {
    final items = _encodedItems(encode(value))
      ..sort(
        (a, b) =>
            decodeString(a['id'], 'id').compareTo(decodeString(b['id'], 'id')),
      );
    return digestOf(<String, Object?>{'items': items});
  }
}

/// Codec for the portal-news preview list.
///
/// Round-trips [PortalNews] values as
/// `{items: [{id, title, description, link, coordination}]}`. [link] is a
/// [Uri] encoded via `toString()`. [digest] sorts by `id`; the portal's
/// ordering is not semantic.
class PortalNewsListCodec implements CacheCodec<List<PortalNews>> {
  /// Creates a stateless portal-news codec.
  const PortalNewsListCodec();

  @override
  String get resource => 'portal_news';

  @override
  Map<String, Object?> encode(List<PortalNews> value) {
    return <String, Object?>{
      'items': <Object?>[
        for (final news in value)
          <String, Object?>{
            'id': news.id,
            'title': news.title,
            'description': news.description,
            'link': news.link?.toString(),
            'coordination': news.coordination,
          },
      ],
    };
  }

  @override
  List<PortalNews> decode(Map<String, Object?> json) {
    final items = decodeList(json['items'], 'items');
    return <PortalNews>[
      for (final item in items) _decodePortalNews(decodeMap(item, 'items[]')),
    ];
  }

  @override
  String digest(List<PortalNews> value) {
    final items = _encodedItems(encode(value))
      ..sort(
        (a, b) =>
            decodeString(a['id'], 'id').compareTo(decodeString(b['id'], 'id')),
      );
    return digestOf(<String, Object?>{'items': items});
  }
}

/// Codec for the portal activities list.
///
/// Round-trips [Activity] values as
/// `{items: [{courseName, type, title, dateText, date, completed}]}`;
/// [Activity.date] is a [DateTime] encoded as epoch milliseconds. [digest]
/// sorts by `(courseName, type, title, dateText)` so row order is ignored.
class ActivitiesCodec implements CacheCodec<List<Activity>> {
  /// Creates a stateless activities codec.
  const ActivitiesCodec();

  @override
  String get resource => 'activities';

  @override
  Map<String, Object?> encode(List<Activity> value) {
    return <String, Object?>{
      'items': <Object?>[
        for (final activity in value)
          <String, Object?>{
            'courseName': activity.courseName,
            'type': activity.type,
            'title': activity.title,
            'dateText': activity.dateText,
            'date': encodeDate(activity.date),
            'completed': activity.completed,
          },
      ],
    };
  }

  @override
  List<Activity> decode(Map<String, Object?> json) {
    final items = decodeList(json['items'], 'items');
    return <Activity>[
      for (final item in items) _decodeActivity(decodeMap(item, 'items[]')),
    ];
  }

  @override
  String digest(List<Activity> value) {
    final items = _encodedItems(encode(value))..sort(_compareActivityMaps);
    return digestOf(<String, Object?>{'items': items});
  }
}

/// Codec for the academic summary singleton.
///
/// Round-trips [AcademicSummary] as
/// `{indices: [{acronym, title, value}], integralization: {...} | null}`.
/// `indicesDetailForm` is a [JsfForm] and is deliberately not encoded, so
/// [decode] always restores it as `null` (plan §5.1).
class AcademicSummaryCodec implements CacheCodec<AcademicSummary> {
  /// Creates a stateless academic-summary codec.
  const AcademicSummaryCodec();

  @override
  String get resource => 'academic_summary';

  @override
  Map<String, Object?> encode(AcademicSummary value) {
    final integralization = value.integralization;
    return <String, Object?>{
      'indices': <Object?>[
        for (final index in value.indices)
          <String, Object?>{
            'acronym': index.acronym,
            'title': index.title,
            'value': index.value,
          },
      ],
      'integralization': integralization == null
          ? null
          : <String, Object?>{
              'pendingRequiredHours': integralization.pendingRequiredHours,
              'pendingElectiveHours': integralization.pendingElectiveHours,
              'totalCurriculumHours': integralization.totalCurriculumHours,
              'percentComplete': integralization.percentComplete == null
                  ? null
                  : encodeNum(integralization.percentComplete!),
              'percentText': integralization.percentText,
            },
    };
  }

  @override
  AcademicSummary decode(Map<String, Object?> json) {
    final indices = decodeList(json['indices'], 'indices');
    final integralizationRaw = json['integralization'];
    return AcademicSummary(
      indices: <AcademicIndex>[
        for (final item in indices)
          _decodeAcademicIndex(decodeMap(item, 'indices[]')),
      ],
      integralization: integralizationRaw == null
          ? null
          : _decodeIntegralization(
              decodeMap(integralizationRaw, 'integralization'),
            ),
      indicesDetailForm: null,
    );
  }

  @override
  String digest(AcademicSummary value) => digestOf(encode(value));
}

/// Codec for one subject's attendance summary.
///
/// Round-trips [SubjectAttendance] as
/// `{courseSection: {id, name, location, schedule}, absences: {...} | null}`.
/// [SubjectAttendance.error] is never persisted: [decode] restores it as
/// `null`, and a subject that failed with an error is encoded as
/// `absences: null` (the error is dropped by design). [digest] sorts each
/// absence list by `(dateText, numOfAbsences)` before hashing.
class AttendanceCodec implements CacheCodec<SubjectAttendance> {
  /// Creates a stateless attendance codec.
  const AttendanceCodec();

  @override
  String get resource => 'attendance';

  @override
  Map<String, Object?> encode(SubjectAttendance value) {
    final absences = value.absences;
    return <String, Object?>{
      'courseSection': _encodeCourseSection(value.courseSection),
      'absences': absences == null
          ? null
          : <String, Object?>{
              'list': <Object?>[
                for (final day in absences.list)
                  <String, Object?>{
                    'dateText': day.dateText,
                    'date': encodeDate(day.date),
                    'numOfAbsences': day.numOfAbsences,
                  },
              ],
              'totalAbsences': absences.totalAbsences,
              'maxAbsences': absences.maxAbsences,
            },
    };
  }

  @override
  SubjectAttendance decode(Map<String, Object?> json) {
    final courseSection = _decodeCourseSection(
      decodeMap(json['courseSection'], 'courseSection'),
    );
    final absencesRaw = json['absences'];
    return SubjectAttendance(
      courseSection: courseSection,
      absences: absencesRaw == null
          ? null
          : _decodeAbsenceList(decodeMap(absencesRaw, 'absences')),
      error: null,
    );
  }

  @override
  String digest(SubjectAttendance value) {
    final encoded = encode(value);
    final absences = encoded['absences'];
    if (absences is Map<String, Object?>) {
      final list = absences['list'];
      if (list is List<Object?>) {
        absences['list'] = <Object?>[...list]..sort(_compareAbsenceMaps);
      }
    }
    return digestOf(encoded);
  }
}

/// Codec for one subject's grade report.
///
/// Round-trips [GradeComponent] as
/// `{description, officialAverage, finalResult, year, term, units: [...]}`.
/// Every numeric value is a `num` encoded via `encodeNum`, preserving the raw
/// value exactly (plan §5.3: no fixed-point ×100 scaling). Unit and
/// assessment order is preserved and is not sorted for [digest], since it is
/// the report's sequence.
class GradesCodec implements CacheCodec<GradeComponent> {
  /// Creates a stateless grades codec.
  const GradesCodec();

  @override
  String get resource => 'grades';

  @override
  Map<String, Object?> encode(GradeComponent value) {
    return <String, Object?>{
      'description': value.description,
      'officialAverage': value.officialAverage == null
          ? null
          : encodeNum(value.officialAverage!),
      'finalResult': value.finalResult == null
          ? null
          : encodeNum(value.finalResult!),
      'year': value.year,
      'term': value.term,
      'units': <Object?>[
        for (final unit in value.units)
          <String, Object?>{
            'grade': unit.grade == null ? null : encodeNum(unit.grade!),
            'isRecovery': unit.isRecovery,
            'assessments': <Object?>[
              for (final assessment in unit.assessments)
                <String, Object?>{
                  'abbreviation': assessment.abbreviation,
                  'name': assessment.name,
                  'grade': assessment.grade == null
                      ? null
                      : encodeNum(assessment.grade!),
                  'weight': assessment.weight == null
                      ? null
                      : encodeNum(assessment.weight!),
                },
            ],
          },
      ],
    };
  }

  @override
  GradeComponent decode(Map<String, Object?> json) {
    final units = decodeList(json['units'], 'units');
    return GradeComponent(
      description: decodeString(json['description'], 'description'),
      officialAverage: decodeNumOrNull(
        json['officialAverage'],
        'officialAverage',
      ),
      finalResult: decodeNumOrNull(json['finalResult'], 'finalResult'),
      year: decodeInt(json['year'], 'year'),
      term: decodeInt(json['term'], 'term'),
      units: <GradeUnit>[
        for (final item in units) _decodeGradeUnit(decodeMap(item, 'units[]')),
      ],
    );
  }

  @override
  String digest(GradeComponent value) => digestOf(encode(value));
}

// --- Course sections -------------------------------------------------------

Map<String, Object?> _encodeCourseSection(CourseSection section) {
  return <String, Object?>{
    'id': section.courseSectionId,
    'name': section.name,
    'location': section.location,
    'schedule': section.scheduleText,
  };
}

CourseSection _decodeCourseSection(Map<String, Object?> json) {
  return CourseSection(
    courseSectionId: decodeString(json['id'], 'id'),
    name: decodeString(json['name'], 'name'),
    location: decodeStringOrNull(json['location'], 'location'),
    scheduleText: decodeStringOrNull(json['schedule'], 'schedule'),
  );
}

// --- Digest helpers --------------------------------------------------------

/// Returns the encoded `items` list as mutable string-keyed maps.
List<Map<String, Object?>> _encodedItems(Map<String, Object?> encoded) {
  final items = encoded['items'];
  if (items is! List<Object?>) {
    throw const CacheCodecException('Encoded "items" is not a list');
  }
  return <Map<String, Object?>>[
    for (final item in items)
      if (item is Map<String, Object?>)
        item
      else
        throw const CacheCodecException('Encoded "items[]" is not a map'),
  ];
}

int _compareActivityMaps(Map<String, Object?> a, Map<String, Object?> b) {
  final courseName = decodeString(
    a['courseName'],
    'courseName',
  ).compareTo(decodeString(b['courseName'], 'courseName'));
  if (courseName != 0) return courseName;
  final type = decodeString(
    a['type'],
    'type',
  ).compareTo(decodeString(b['type'], 'type'));
  if (type != 0) return type;
  final title = decodeString(
    a['title'],
    'title',
  ).compareTo(decodeString(b['title'], 'title'));
  if (title != 0) return title;
  return decodeString(
    a['dateText'],
    'dateText',
  ).compareTo(decodeString(b['dateText'], 'dateText'));
}

int _compareAbsenceMaps(Object? a, Object? b) {
  final left = decodeMap(a, 'absences.list[]');
  final right = decodeMap(b, 'absences.list[]');
  final dateText = decodeString(
    left['dateText'],
    'dateText',
  ).compareTo(decodeString(right['dateText'], 'dateText'));
  if (dateText != 0) return dateText;
  return decodeInt(
    left['numOfAbsences'],
    'numOfAbsences',
  ).compareTo(decodeInt(right['numOfAbsences'], 'numOfAbsences'));
}

// --- Portal news -----------------------------------------------------------

PortalNews _decodePortalNews(Map<String, Object?> json) {
  return PortalNews(
    id: decodeString(json['id'], 'id'),
    title: decodeString(json['title'], 'title'),
    description: decodeString(json['description'], 'description'),
    link: _decodeUriOrNull(json['link'], 'link'),
    coordination: decodeBool(json['coordination'], 'coordination'),
  );
}

Uri? _decodeUriOrNull(Object? value, String field) {
  final text = decodeStringOrNull(value, field);
  if (text == null) return null;
  try {
    return Uri.parse(text);
  } on FormatException {
    throw CacheCodecException('Invalid URI in "$field"');
  }
}

// --- Activities ------------------------------------------------------------

Activity _decodeActivity(Map<String, Object?> json) {
  return Activity(
    courseName: decodeString(json['courseName'], 'courseName'),
    type: decodeString(json['type'], 'type'),
    title: decodeString(json['title'], 'title'),
    dateText: decodeString(json['dateText'], 'dateText'),
    date: decodeDate(json['date'], 'date'),
    completed: decodeBool(json['completed'], 'completed'),
  );
}

// --- Academic summary ------------------------------------------------------

AcademicIndex _decodeAcademicIndex(Map<String, Object?> json) {
  return AcademicIndex(
    acronym: decodeString(json['acronym'], 'acronym'),
    title: decodeString(json['title'], 'title'),
    value: decodeString(json['value'], 'value'),
  );
}

CourseIntegralization _decodeIntegralization(Map<String, Object?> json) {
  return CourseIntegralization(
    pendingRequiredHours: decodeStringOrNull(
      json['pendingRequiredHours'],
      'pendingRequiredHours',
    ),
    pendingElectiveHours: decodeStringOrNull(
      json['pendingElectiveHours'],
      'pendingElectiveHours',
    ),
    totalCurriculumHours: decodeStringOrNull(
      json['totalCurriculumHours'],
      'totalCurriculumHours',
    ),
    percentComplete: decodeNumOrNull(
      json['percentComplete'],
      'percentComplete',
    )?.toDouble(),
    percentText: decodeStringOrNull(json['percentText'], 'percentText'),
  );
}

// --- Attendance ------------------------------------------------------------

AbsenceList _decodeAbsenceList(Map<String, Object?> json) {
  final list = decodeList(json['list'], 'absences.list');
  return AbsenceList(
    list: <AbsenceDay>[
      for (final item in list)
        _decodeAbsenceDay(decodeMap(item, 'absences.list[]')),
    ],
    totalAbsences: decodeInt(json['totalAbsences'], 'totalAbsences'),
    maxAbsences: decodeInt(json['maxAbsences'], 'maxAbsences'),
  );
}

AbsenceDay _decodeAbsenceDay(Map<String, Object?> json) {
  return AbsenceDay(
    dateText: decodeString(json['dateText'], 'dateText'),
    date: decodeDate(json['date'], 'date'),
    numOfAbsences: decodeInt(json['numOfAbsences'], 'numOfAbsences'),
  );
}

// --- Grades ----------------------------------------------------------------

GradeUnit _decodeGradeUnit(Map<String, Object?> json) {
  final assessments = decodeList(json['assessments'], 'assessments');
  return GradeUnit(
    grade: decodeNumOrNull(json['grade'], 'grade'),
    isRecovery: decodeBoolOrNull(json['isRecovery'], 'isRecovery') ?? false,
    assessments: <Assessment>[
      for (final item in assessments)
        _decodeAssessment(decodeMap(item, 'assessments[]')),
    ],
  );
}

Assessment _decodeAssessment(Map<String, Object?> json) {
  return Assessment(
    abbreviation: decodeString(json['abbreviation'], 'abbreviation'),
    name: decodeString(json['name'], 'name'),
    grade: decodeNumOrNull(json['grade'], 'grade'),
    weight: decodeNumOrNull(json['weight'], 'weight'),
  );
}

/// Safe JSON codecs for the parsed SIGAA models that can be served offline.
///
/// These codecs intentionally omit all JSF navigation state (`JsfForm`),
/// response HTML, error objects and other transport/session data.
library;

import '../../core/models/classic.dart';
import '../../core/models/grades.dart';
import '../../core/models/schedule.dart';
import '../../core/models/user.dart';

class ClassicCacheCodec {
  const ClassicCacheCodec._();

  static Map<String, dynamic> encodeEnrollments(List<Enrollment> value) => {
    'items': [
      for (final item in value)
        {
          'enrollmentNumber': item.enrollmentNumber,
          'studentId': item.studentId,
          'course': item.course,
          'year': item.year,
          'term': item.term,
        },
    ],
  };

  static List<Enrollment> decodeEnrollments(Map<String, dynamic> value) => [
    for (final item in _list(value['items']))
      Enrollment(
        enrollmentNumber: item['enrollmentNumber'] as int? ?? 0,
        studentId: item['studentId'] as int? ?? 0,
        course: item['course'] as String? ?? '',
        year: item['year'] as int? ?? 0,
        term: item['term'] as int? ?? 0,
      ),
  ];

  static Map<String, dynamic> encodeSchedule(List<ScheduleDay> value) => {
    'items': [
      for (final day in value)
        {
          'weekday': day.weekday,
          'weekdayLabel': day.weekdayLabel,
          'classes': [
            for (final item in day.classes)
              {
                'courseName': item.courseName,
                'active': item.active,
                'location': item.location,
                'start': item.start,
                'end': item.end,
                'order': item.order,
              },
          ],
        },
    ],
  };

  static List<ScheduleDay> decodeSchedule(Map<String, dynamic> value) => [
    for (final day in _list(value['items']))
      ScheduleDay(
        weekday: day['weekday'] as int? ?? 0,
        weekdayLabel: day['weekdayLabel'] as String? ?? '',
        classes: [
          for (final item in _list(day['classes']))
            ClassSession(
              courseName: item['courseName'] as String? ?? '',
              active: item['active'] as bool? ?? false,
              location: item['location'] as String? ?? '',
              start: item['start'] as String? ?? '',
              end: item['end'] as String? ?? '',
              order: item['order'] as int? ?? 0,
            ),
        ],
      ),
  ];

  static Map<String, dynamic> encodeLessons(List<LessonPlanEntry> value) => {
    'items': [
      for (final lesson in value)
        {
          'identity': '${lesson.title}\u0000${lesson.dateText ?? ''}',
          'title': lesson.title,
          'content': lesson.content,
          'dateText': lesson.dateText,
          'start': lesson.start?.toIso8601String(),
          'end': lesson.end?.toIso8601String(),
          // JSF attachment commands and external action URLs are session-bound
          // navigation metadata; keep only the attachment labels for offline
          // display.
          'attachments': [
            for (final attachment in lesson.attachments)
              {'name': attachment.name},
          ],
        },
    ],
  };

  static List<LessonPlanEntry> decodeLessons(Map<String, dynamic> value) => [
    for (final item in _list(value['items']))
      LessonPlanEntry(
        title: item['title'] as String? ?? '',
        content: item['content'] as String? ?? '',
        dateText: item['dateText'] as String?,
        start: _date(item['start']),
        end: _date(item['end']),
        attachments: [
          for (final attachment in _list(item['attachments']))
            Attachment(name: attachment['name'] as String? ?? ''),
        ],
      ),
  ];

  static Map<String, dynamic> encodeParticipants(ParticipantsPage value) => {
    'teachers': [for (final item in value.teachers) _participantToJson(item)],
    'students': [for (final item in value.students) _participantToJson(item)],
  };

  static ParticipantsPage decodeParticipants(Map<String, dynamic> value) =>
      ParticipantsPage(
        teachers: [
          for (final item in _list(value['teachers']))
            _participantFromJson(item),
        ],
        students: [
          for (final item in _list(value['students']))
            _participantFromJson(item),
        ],
      );

  static Map<String, dynamic> encodeCourseNews(List<CourseNews> value) => {
    'items': [
      for (final item in value)
        {
          'id': item.id,
          'title': item.title,
          'dateText': item.dateText,
          // `openForm` is intentionally not persisted.
        },
    ],
  };

  static List<CourseNews> decodeCourseNews(Map<String, dynamic> value) => [
    for (final item in _list(value['items']))
      CourseNews(
        id: item['id'] as String? ?? '',
        title: item['title'] as String? ?? '',
        dateText: item['dateText'] as String?,
      ),
  ];

  static Map<String, dynamic> encodeCourseNewsDetail(CourseNewsDetail value) => {
    'content': value.content,
    'dateText': value.dateText,
    'date': value.date?.toIso8601String(),
  };

  static CourseNewsDetail decodeCourseNewsDetail(Map<String, dynamic> value) =>
      CourseNewsDetail(
        content: value['content'] as String? ?? '',
        dateText: value['dateText'] as String?,
        date: _date(value['date']),
      );

  static Map<String, dynamic> encodeAbsences(AbsenceList? value) => {
    'unavailable': value == null,
    'data': value == null ? null : _absenceListToJson(value),
  };

  static AbsenceList? decodeAbsences(Map<String, dynamic> value) {
    if (value['unavailable'] == true) return null;
    final data = value['data'];
    if (data is! Map) throw const FormatException('Invalid cached absences');
    return _absenceListFromJson(Map<String, dynamic>.from(data));
  }

  static Map<String, dynamic> encodeTasks(List<Task> value) => {
    'items': [
      for (final item in value)
        {
          'identity': '${item.title}\u0000${item.dateText}',
          'title': item.title,
          'description': item.description,
          'dateText': item.dateText,
          'start': item.start?.toIso8601String(),
          'end': item.end?.toIso8601String(),
          'hasGrade': item.hasGrade,
          'isGroupTask': item.isGroupTask,
          'submitted': item.submitted,
          'canSubmit': item.canSubmit,
          'isPastDeadline': item.isPastDeadline,
          'status': item.status.name,
          // Submission and delivery forms are never cached.
        },
    ],
  };

  static List<Task> decodeTasks(Map<String, dynamic> value) => [
    for (final item in _list(value['items']))
      Task(
        title: item['title'] as String? ?? '',
        description: item['description'] as String? ?? '',
        dateText: item['dateText'] as String? ?? '',
        start: _date(item['start']),
        end: _date(item['end']),
        hasGrade: item['hasGrade'] as bool? ?? false,
        isGroupTask: item['isGroupTask'] as bool? ?? false,
        submitted: item['submitted'] as bool? ?? false,
        canSubmit: item['canSubmit'] as bool? ?? false,
        isPastDeadline: item['isPastDeadline'] as bool? ?? false,
        status: _enumValue(
          TaskStatus.values,
          item['status'],
          TaskStatus.unavailable,
        ),
      ),
  ];

  static Map<String, dynamic> encodeQuizzes(List<Quiz> value) => {
    'items': [
      for (final item in value)
        {
          'identity': '${item.title}\u0000${item.startText}\u0000${item.endText}',
          'title': item.title,
          'startText': item.startText,
          'endText': item.endText,
          'start': item.start?.toIso8601String(),
          'end': item.end?.toIso8601String(),
          'submitted': item.submitted,
          'canRespond': item.canRespond,
          'isPastDeadline': item.isPastDeadline,
          'status': item.status.name,
          // Quiz JSF forms are deliberately omitted.
        },
    ],
  };

  static List<Quiz> decodeQuizzes(Map<String, dynamic> value) => [
    for (final item in _list(value['items']))
      Quiz(
        title: item['title'] as String? ?? '',
        startText: item['startText'] as String? ?? '',
        endText: item['endText'] as String? ?? '',
        start: _date(item['start']),
        end: _date(item['end']),
        submitted: item['submitted'] as bool? ?? false,
        canRespond: item['canRespond'] as bool? ?? false,
        isPastDeadline: item['isPastDeadline'] as bool? ?? false,
        status: _enumValue(
          QuizStatus.values,
          item['status'],
          QuizStatus.unavailable,
        ),
      ),
  ];

  static Map<String, dynamic> _participantToJson(Participant value) => {
    'name': value.name,
    'role': value.role.name,
    'education': value.education,
  };

  static Participant _participantFromJson(Map<String, dynamic> value) =>
      Participant(
        name: value['name'] as String? ?? '',
        role: _enumValue(
          ParticipantRole.values,
          value['role'],
          ParticipantRole.student,
        ),
        // Remote avatars are not academic data and cannot be relied on
        // offline. Avoid persisting photo URLs; UserAvatar renders its local
        // fallback instead.
        photo: null,
        education: value['education'] as String?,
      );

  static T _enumValue<T extends Enum>(List<T> values, Object? raw, T fallback) {
    for (final value in values) {
      if (value.name == raw) return value;
    }
    return fallback;
  }

  static Map<String, dynamic> encodeCourses(List<CourseSection> value) => {
    'items': value.map(_courseToJson).toList(),
  };

  static List<CourseSection> decodeCourses(Map<String, dynamic> value) =>
      _list(value['items']).map(_courseFromJson).toList(growable: false);

  static Map<String, dynamic> encodeNews(List<PortalNews> value) => {
    'items': value.map(_newsToJson).toList(),
  };

  static List<PortalNews> decodeNews(Map<String, dynamic> value) =>
      _list(value['items']).map(_newsFromJson).toList(growable: false);

  static Map<String, dynamic> encodeActivities(List<Activity> value) => {
    'items': value.map(_activityToJson).toList(),
  };

  static List<Activity> decodeActivities(Map<String, dynamic> value) =>
      _list(value['items']).map(_activityFromJson).toList(growable: false);

  static Map<String, dynamic> encodeAcademicSummary(AcademicSummary value) => {
    'indices': [
      for (final item in value.indices)
        {'acronym': item.acronym, 'title': item.title, 'value': item.value},
    ],
    'integralization': value.integralization == null
        ? null
        : _integralizationToJson(value.integralization!),
  };

  static AcademicSummary decodeAcademicSummary(Map<String, dynamic> value) {
    final integralization = value['integralization'];
    return AcademicSummary(
      indices: [
        for (final item in _list(value['indices']))
          AcademicIndex(
            acronym: item['acronym'] as String? ?? '',
            title: item['title'] as String? ?? '',
            value: item['value'] as String? ?? '',
          ),
      ],
      integralization: integralization is Map
          ? _integralizationFromJson(Map<String, dynamic>.from(integralization))
          : null,
      // `indicesDetailForm` is deliberately not persisted.
    );
  }

  /// Rows with errors are omitted: an error describes a transient request, not
  /// academic data. The controller only writes a completed, error-free summary.
  static Map<String, dynamic> encodeAttendance(
    List<SubjectAttendance> value,
  ) => {
    'items': [
      for (final item in value.where((item) => item.error == null))
        {
          'course': _courseToJson(item.courseSection),
          'absences': item.absences == null
              ? null
              : _absenceListToJson(item.absences!),
        },
    ],
  };

  static List<SubjectAttendance> decodeAttendance(Map<String, dynamic> value) =>
      [
        for (final item in _list(value['items']))
          SubjectAttendance(
            courseSection: _courseFromJson(
              _map(item['course']),
            ),
            absences: item['absences'] is Map
                ? _absenceListFromJson(_map(item['absences']))
                : null,
          ),
      ];

  static Map<String, dynamic> encodeGrades(
    Map<String, GradeComponent> value,
  ) => {
    'items': [
      for (final entry in value.entries)
        {
          'courseSectionId': entry.key,
          'description': entry.value.description,
          'grade': _gradeToJson(entry.value),
        },
    ],
  };

  static Map<String, GradeComponent> decodeGrades(Map<String, dynamic> value) {
    final result = <String, GradeComponent>{};
    for (final item in _list(value['items'])) {
      final id = item['courseSectionId'] as String? ?? '';
      final grade = item['grade'];
      if (id.isEmpty || grade is! Map) continue;
      result[id] = _gradeFromJson(Map<String, dynamic>.from(grade));
    }
    return result;
  }

  static Map<String, dynamic> _courseToJson(CourseSection value) => {
    'courseSectionId': value.courseSectionId,
    'name': value.name,
    'location': value.location,
    'scheduleText': value.scheduleText,
  };

  static CourseSection _courseFromJson(Map<String, dynamic> value) =>
      CourseSection(
        courseSectionId: value['courseSectionId'] as String? ?? '',
        name: value['name'] as String? ?? '',
        location: value['location'] as String?,
        scheduleText: value['scheduleText'] as String?,
      );

  static Map<String, dynamic> _newsToJson(PortalNews value) => {
    'id': value.id,
    'title': value.title,
    'description': value.description,
    'link': value.link?.toString(),
    'coordination': value.coordination,
  };

  static PortalNews _newsFromJson(Map<String, dynamic> value) => PortalNews(
    id: value['id'] as String? ?? '',
    title: value['title'] as String? ?? '',
    description: value['description'] as String? ?? '',
    link: _uri(value['link']),
    coordination: value['coordination'] as bool? ?? false,
  );

  static Map<String, dynamic> _activityToJson(Activity value) => {
    'identity': _activityIdentity(value),
    'courseName': value.courseName,
    'type': value.type,
    'title': value.title,
    'dateText': value.dateText,
    'date': value.date?.toIso8601String(),
    'completed': value.completed,
  };

  static Activity _activityFromJson(Map<String, dynamic> value) => Activity(
    courseName: value['courseName'] as String? ?? '',
    type: value['type'] as String? ?? '',
    title: value['title'] as String? ?? '',
    dateText: value['dateText'] as String? ?? '',
    date: _date(value['date']),
    completed: value['completed'] as bool? ?? false,
  );

  static String _activityIdentity(Activity value) =>
      '${value.courseName}\u0000${value.type}\u0000${value.title}';

  static Map<String, dynamic> _integralizationToJson(
    CourseIntegralization value,
  ) => {
    'pendingRequiredHours': value.pendingRequiredHours,
    'pendingElectiveHours': value.pendingElectiveHours,
    'totalCurriculumHours': value.totalCurriculumHours,
    'percentComplete': value.percentComplete,
    'percentText': value.percentText,
  };

  static CourseIntegralization _integralizationFromJson(
    Map<String, dynamic> value,
  ) => CourseIntegralization(
    pendingRequiredHours: value['pendingRequiredHours'] as String?,
    pendingElectiveHours: value['pendingElectiveHours'] as String?,
    totalCurriculumHours: value['totalCurriculumHours'] as String?,
    percentComplete: (value['percentComplete'] as num?)?.toDouble(),
    percentText: value['percentText'] as String?,
  );

  static Map<String, dynamic> _absenceListToJson(AbsenceList value) => {
    'totalAbsences': value.totalAbsences,
    'maxAbsences': value.maxAbsences,
    'days': [
      for (final day in value.list)
        {
          'dateText': day.dateText,
          'date': day.date?.toIso8601String(),
          'numOfAbsences': day.numOfAbsences,
        },
    ],
  };

  static AbsenceList _absenceListFromJson(Map<String, dynamic> value) =>
      AbsenceList(
        totalAbsences: value['totalAbsences'] as int? ?? 0,
        maxAbsences: value['maxAbsences'] as int? ?? 0,
        list: [
          for (final day in _list(value['days']))
            AbsenceDay(
              dateText: day['dateText'] as String? ?? '',
              date: _date(day['date']),
              numOfAbsences: day['numOfAbsences'] as int? ?? 0,
            ),
        ],
      );

  static Map<String, dynamic> _gradeToJson(GradeComponent value) => {
    'description': value.description,
    'officialAverage': value.officialAverage,
    'finalResult': value.finalResult,
    'year': value.year,
    'term': value.term,
    'units': [
      for (final unit in value.units)
        {
          'grade': unit.grade,
          'isRecovery': unit.isRecovery,
          'assessments': [
            for (final assessment in unit.assessments)
              {
                'abbreviation': assessment.abbreviation,
                'name': assessment.name,
                'grade': assessment.grade,
                'weight': assessment.weight,
              },
          ],
        },
    ],
  };

  static GradeComponent _gradeFromJson(Map<String, dynamic> value) =>
      GradeComponent(
        description: value['description'] as String? ?? '',
        officialAverage: value['officialAverage'] as num?,
        finalResult: value['finalResult'] as num?,
        year: value['year'] as int? ?? 0,
        term: value['term'] as int? ?? 0,
        units: [
          for (final unit in _list(value['units']))
            GradeUnit(
              grade: unit['grade'] as num?,
              isRecovery: unit['isRecovery'] as bool? ?? false,
              assessments: [
                for (final assessment in _list(unit['assessments']))
                  Assessment(
                    abbreviation:
                        assessment['abbreviation'] as String? ?? '',
                    name: assessment['name'] as String? ?? '',
                    grade: assessment['grade'] as num?,
                    weight: assessment['weight'] as num?,
                  ),
              ],
            ),
        ],
      );

  static List<Map<String, dynamic>> _list(Object? value) =>
      value is List
          ? [
              for (final item in value)
                if (item is Map) Map<String, dynamic>.from(item),
            ]
          : const [];

  static Map<String, dynamic> _map(Object? value) => value is Map
      ? Map<String, dynamic>.from(value)
      : <String, dynamic>{};

  static DateTime? _date(Object? value) =>
      DateTime.tryParse(value as String? ?? '');

  static Uri? _uri(Object? value) {
    final raw = value as String?;
    if (raw == null || raw.isEmpty) return null;
    return Uri.tryParse(raw);
  }
}

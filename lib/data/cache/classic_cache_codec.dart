/// JSON codecs for the parsed classic-SIGAA models stored in the cache.
///
/// Only safe domain models are encoded. Navigation forms ([JsfForm]) carry
/// short-lived JSF state and are deliberately dropped: cached data is
/// read-only and never replays browser forms.
library;

import 'package:spigaa/core/models/classic.dart';
import 'package:spigaa/core/models/grades.dart';

/// Thrown by the optional-field validators when a JSON field exists but has
/// the wrong type. Every decoder converts it into a `null` (rejected) result
/// so corrupt data is never partially exposed as authoritative.
class _CodecFieldTypeException implements Exception {
  const _CodecFieldTypeException();
}

/// Optional string field: valid nulls pass; any non-string value rejects the
/// entry instead of being cast blindly.
String? _optionalString(Object? value) {
  if (value == null) return null;
  if (value is String) return value;
  throw const _CodecFieldTypeException();
}

/// Optional date field encoded as an ISO-8601 string. Valid nulls pass; a
/// wrong-typed or unparseable value rejects the entry.
DateTime? _optionalDate(Object? value) {
  if (value == null) return null;
  if (value is! String) throw const _CodecFieldTypeException();
  return DateTime.tryParse(value);
}

/// Optional numeric field decoded as [double]. Valid nulls pass; any
/// non-numeric value rejects the entry.
double? _optionalDouble(Object? value) {
  if (value == null) return null;
  if (value is num) return value.toDouble();
  throw const _CodecFieldTypeException();
}

Map<String, dynamic> encodeCourseSection(CourseSection section) => {
  'courseSectionId': section.courseSectionId,
  'name': section.name,
  'location': section.location,
  'scheduleText': section.scheduleText,
};

CourseSection? decodeCourseSection(Object? raw) {
  if (raw is! Map) return null;
  final id = raw['courseSectionId'];
  final name = raw['name'];
  if (id is! String || id.isEmpty || name is! String) return null;
  try {
    return CourseSection(
      courseSectionId: id,
      name: name,
      location: _optionalString(raw['location']),
      scheduleText: _optionalString(raw['scheduleText']),
    );
  } on _CodecFieldTypeException {
    return null;
  }
}

Map<String, dynamic> encodeGradeComponent(GradeComponent component) => {
  'description': component.description,
  'officialAverage': component.officialAverage,
  'finalResult': component.finalResult,
  'year': component.year,
  'term': component.term,
  'units': [
    for (final unit in component.units)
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

GradeComponent? decodeGradeComponent(Object? raw) {
  if (raw is! Map) return null;
  final description = raw['description'];
  if (description is! String) return null;
  final year = raw['year'];
  if (year is! int) return null;
  final term = raw['term'];
  if (term is! int) return null;
  final unitsRaw = raw['units'];
  if (unitsRaw is! List) return null;
  final units = <GradeUnit>[];
  for (final unitRaw in unitsRaw) {
    if (unitRaw is! Map) return null;
    final assessmentsRaw = unitRaw['assessments'];
    if (assessmentsRaw is! List) return null;
    final assessments = <Assessment>[];
    for (final assessmentRaw in assessmentsRaw) {
      if (assessmentRaw is! Map) return null;
      final abbreviation = assessmentRaw['abbreviation'];
      final name = assessmentRaw['name'];
      if (abbreviation is! String || name is! String) return null;
      assessments.add(
        Assessment(
          abbreviation: abbreviation,
          name: name,
          grade: assessmentRaw['grade'] is num ? assessmentRaw['grade'] as num : null,
          weight: assessmentRaw['weight'] is num ? assessmentRaw['weight'] as num : null,
        ),
      );
    }
    final grade = unitRaw['grade'];
    units.add(
      GradeUnit(
        grade: grade is num ? grade : null,
        assessments: assessments,
        isRecovery: unitRaw['isRecovery'] == true,
      ),
    );
  }
  final average = raw['officialAverage'];
  if (average != null && average is! num) return null;
  final finalResult = raw['finalResult'];
  if (finalResult != null && finalResult is! num) return null;
  return GradeComponent(
    description: description,
    officialAverage: average is num ? average : null,
    finalResult: finalResult is num ? finalResult : null,
    year: year,
    term: term,
    units: units,
  );
}

Map<String, dynamic> encodeAcademicSummary(AcademicSummary summary) => {
  'indices': [
    for (final index in summary.indices)
      {'acronym': index.acronym, 'title': index.title, 'value': index.value},
  ],
  'integralization': summary.integralization == null
      ? null
      : {
          'pendingRequiredHours': summary.integralization!.pendingRequiredHours,
          'pendingElectiveHours': summary.integralization!.pendingElectiveHours,
          'totalCurriculumHours': summary.integralization!.totalCurriculumHours,
          'percentComplete': summary.integralization!.percentComplete,
          'percentText': summary.integralization!.percentText,
        },
};

AcademicSummary? decodeAcademicSummary(Object? raw) {
  if (raw is! Map) return null;
  final indicesRaw = raw['indices'];
  if (indicesRaw is! List) return null;
  final indices = <AcademicIndex>[];
  for (final item in indicesRaw) {
    if (item is! Map) return null;
    final acronym = item['acronym'];
    final title = item['title'];
    final value = item['value'];
    if (acronym is! String || title is! String || value is! String) return null;
    indices.add(AcademicIndex(acronym: acronym, title: title, value: value));
  }
  CourseIntegralization? integralization;
  final integralizationRaw = raw['integralization'];
  if (integralizationRaw is Map) {
    try {
      integralization = CourseIntegralization(
        pendingRequiredHours: _optionalString(
          integralizationRaw['pendingRequiredHours'],
        ),
        pendingElectiveHours: _optionalString(
          integralizationRaw['pendingElectiveHours'],
        ),
        totalCurriculumHours: _optionalString(
          integralizationRaw['totalCurriculumHours'],
        ),
        percentComplete: _optionalDouble(integralizationRaw['percentComplete']),
        percentText: _optionalString(integralizationRaw['percentText']),
      );
    } on _CodecFieldTypeException {
      return null;
    }
  }
  return AcademicSummary(indices: indices, integralization: integralization);
}

Map<String, dynamic> encodePortalNews(PortalNews item) => {
  'id': item.id,
  'title': item.title,
  'description': item.description,
  'link': item.link?.toString(),
  'coordination': item.coordination,
};

PortalNews? decodePortalNews(Object? raw) {
  if (raw is! Map) return null;
  final id = raw['id'];
  final title = raw['title'];
  final description = raw['description'];
  if (id is! String || title is! String || description is! String) return null;
  final link = raw['link'];
  return PortalNews(
    id: id,
    title: title,
    description: description,
    link: link is String ? Uri.tryParse(link) : null,
    coordination: raw['coordination'] == true,
  );
}

Map<String, dynamic> encodeActivity(Activity item) => {
  'courseName': item.courseName,
  'type': item.type,
  'title': item.title,
  'dateText': item.dateText,
  'date': item.date?.toUtc().toIso8601String(),
  'completed': item.completed,
};

Activity? decodeActivity(Object? raw) {
  if (raw is! Map) return null;
  final courseName = raw['courseName'];
  final type = raw['type'];
  final title = raw['title'];
  final dateText = raw['dateText'];
  if (courseName is! String || type is! String || title is! String || dateText is! String) {
    return null;
  }
  try {
    return Activity(
      courseName: courseName,
      type: type,
      title: title,
      dateText: dateText,
      date: _optionalDate(raw['date']),
      completed: raw['completed'] == true,
    );
  } on _CodecFieldTypeException {
    return null;
  }
}

Map<String, dynamic> encodeAbsenceList(AbsenceList list) => {
  'totalAbsences': list.totalAbsences,
  'maxAbsences': list.maxAbsences,
  'list': [
    for (final day in list.list)
      {
        'dateText': day.dateText,
        'numOfAbsences': day.numOfAbsences,
        'date': day.date?.toUtc().toIso8601String(),
      },
  ],
};

AbsenceList? decodeAbsenceList(Object? raw) {
  if (raw is! Map) return null;
  final total = raw['totalAbsences'];
  final max = raw['maxAbsences'];
  final daysRaw = raw['list'];
  if (total is! int || max is! int || daysRaw is! List) return null;
  final days = <AbsenceDay>[];
  for (final dayRaw in daysRaw) {
    if (dayRaw is! Map) return null;
    final dateText = dayRaw['dateText'];
    final count = dayRaw['numOfAbsences'];
    if (dateText is! String || count is! int) return null;
    try {
      days.add(
        AbsenceDay(
          dateText: dateText,
          numOfAbsences: count,
          date: _optionalDate(dayRaw['date']),
        ),
      );
    } on _CodecFieldTypeException {
      return null;
    }
  }
  return AbsenceList(list: days, totalAbsences: total, maxAbsences: max);
}

Map<String, dynamic> encodeLesson(LessonPlanEntry lesson) => {
  'title': lesson.title,
  'content': lesson.content,
  'dateText': lesson.dateText,
  'start': lesson.start?.toUtc().toIso8601String(),
  'end': lesson.end?.toUtc().toIso8601String(),
  'attachments': [
    for (final attachment in lesson.attachments)
      {'name': attachment.name, 'link': attachment.link?.toString()},
  ],
};

LessonPlanEntry? decodeLesson(Object? raw) {
  if (raw is! Map) return null;
  final title = raw['title'];
  final content = raw['content'];
  if (title is! String || content is! String) return null;
  final attachmentsRaw = raw['attachments'];
  final attachments = <Attachment>[];
  if (attachmentsRaw is List) {
    for (final item in attachmentsRaw) {
      if (item is! Map) continue;
      final name = item['name'];
      if (name is! String) continue;
      final link = item['link'];
      attachments.add(
        Attachment(name: name, link: link is String ? Uri.tryParse(link) : null),
      );
    }
  }
  try {
    return LessonPlanEntry(
      title: title,
      content: content,
      dateText: _optionalString(raw['dateText']),
      start: _optionalDate(raw['start']),
      end: _optionalDate(raw['end']),
      attachments: attachments,
    );
  } on _CodecFieldTypeException {
    return null;
  }
}

Map<String, dynamic> encodeParticipant(Participant participant) => {
  'name': participant.name,
  'role': participant.role.name,
  'photo': participant.photo?.toString(),
  'education': participant.education,
};

Participant? decodeParticipant(Object? raw) {
  if (raw is! Map) return null;
  final name = raw['name'];
  if (name is! String) return null;
  final role = ParticipantRole.values
      .where((value) => value.name == raw['role'])
      .firstOrNull;
  if (role == null) return null;
  final photo = raw['photo'];
  try {
    return Participant(
      name: name,
      role: role,
      photo: photo is String ? Uri.tryParse(photo) : null,
      education: _optionalString(raw['education']),
    );
  } on _CodecFieldTypeException {
    return null;
  }
}

Map<String, dynamic> encodeParticipantsPage(ParticipantsPage page) => {
  'teachers': [for (final item in page.teachers) encodeParticipant(item)],
  'students': [for (final item in page.students) encodeParticipant(item)],
};

ParticipantsPage? decodeParticipantsPage(Object? raw) {
  if (raw is! Map) return null;
  final teachersRaw = raw['teachers'];
  final studentsRaw = raw['students'];
  if (teachersRaw is! List || studentsRaw is! List) return null;
  // Invalid participants are rejected individually so one corrupt row cannot
  // abort hydration of the valid ones.
  final teachers = <Participant>[];
  final students = <Participant>[];
  for (final item in teachersRaw) {
    final teacher = decodeParticipant(item);
    if (teacher != null) teachers.add(teacher);
  }
  for (final item in studentsRaw) {
    final student = decodeParticipant(item);
    if (student != null) students.add(student);
  }
  return ParticipantsPage(teachers: teachers, students: students);
}

Map<String, dynamic> encodeCourseNews(CourseNews item) => {
  'id': item.id,
  'title': item.title,
  'dateText': item.dateText,
};

CourseNews? decodeCourseNews(Object? raw) {
  if (raw is! Map) return null;
  final id = raw['id'];
  final title = raw['title'];
  if (id is! String || title is! String) return null;
  try {
    return CourseNews(id: id, title: title, dateText: _optionalString(raw['dateText']));
  } on _CodecFieldTypeException {
    return null;
  }
}

Map<String, dynamic> encodeTask(Task task) => {
  'title': task.title,
  'description': task.description,
  'dateText': task.dateText,
  'start': task.start?.toUtc().toIso8601String(),
  'end': task.end?.toUtc().toIso8601String(),
  'hasGrade': task.hasGrade,
  'isGroupTask': task.isGroupTask,
  'submitted': task.submitted,
  'canSubmit': task.canSubmit,
  'isPastDeadline': task.isPastDeadline,
  'status': task.status.name,
};

Task? decodeTask(Object? raw) {
  if (raw is! Map) return null;
  final title = raw['title'];
  final description = raw['description'];
  final dateText = raw['dateText'];
  final status = TaskStatus.values.where((v) => v.name == raw['status']).firstOrNull;
  if (title is! String || description is! String || dateText is! String || status == null) {
    return null;
  }
  try {
    return Task(
      title: title,
      description: description,
      dateText: dateText,
      start: _optionalDate(raw['start']),
      end: _optionalDate(raw['end']),
      hasGrade: raw['hasGrade'] == true,
      isGroupTask: raw['isGroupTask'] == true,
      submitted: raw['submitted'] == true,
      canSubmit: raw['canSubmit'] == true,
      isPastDeadline: raw['isPastDeadline'] == true,
      status: status,
    );
  } on _CodecFieldTypeException {
    return null;
  }
}

Map<String, dynamic> encodeQuiz(Quiz quiz) => {
  'title': quiz.title,
  'startText': quiz.startText,
  'endText': quiz.endText,
  'start': quiz.start?.toUtc().toIso8601String(),
  'end': quiz.end?.toUtc().toIso8601String(),
  'submitted': quiz.submitted,
  'canRespond': quiz.canRespond,
  'isPastDeadline': quiz.isPastDeadline,
  'status': quiz.status.name,
};

Quiz? decodeQuiz(Object? raw) {
  if (raw is! Map) return null;
  final title = raw['title'];
  final startText = raw['startText'];
  final endText = raw['endText'];
  final status = QuizStatus.values.where((v) => v.name == raw['status']).firstOrNull;
  if (title is! String || startText is! String || endText is! String || status == null) {
    return null;
  }
  try {
    return Quiz(
      title: title,
      startText: startText,
      endText: endText,
      start: _optionalDate(raw['start']),
      end: _optionalDate(raw['end']),
      submitted: raw['submitted'] == true,
      canRespond: raw['canRespond'] == true,
      isPastDeadline: raw['isPastDeadline'] == true,
      status: status,
    );
  } on _CodecFieldTypeException {
    return null;
  }
}

/// Decodes a list payload, rejecting invalid items individually so one corrupt
/// entry cannot abort hydration of the valid ones.
List<T>? decodeList<T>(Object? raw, T? Function(Object?) decodeItem) {
  if (raw is! List) return null;
  final result = <T>[];
  for (final item in raw) {
    T? decoded;
    try {
      decoded = decodeItem(item);
    } on _CodecFieldTypeException {
      decoded = null;
    }
    if (decoded != null) result.add(decoded);
  }
  return result;
}

/// JSON codecs for the parsed classic-SIGAA models stored in the cache.
///
/// Only safe domain models are encoded. Navigation forms ([JsfForm]) carry
/// short-lived JSF state and are deliberately dropped: cached data is
/// read-only and never replays browser forms.
library;

import 'package:spigaa/core/models/classic.dart';
import 'package:spigaa/core/models/grades.dart';
import 'package:spigaa/data/cache/classic_cache_schema.dart';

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
  return CourseSection(
    courseSectionId: id,
    name: name,
    location: raw['location'] as String?,
    scheduleText: raw['scheduleText'] as String?,
  );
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
  final year = raw['year'];
  final term = raw['term'];
  final unitsRaw = raw['units'];
  if (description is! String || year is! int || term is! int || unitsRaw is! List) {
    return null;
  }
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
  final finalResult = raw['finalResult'];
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
    final percent = integralizationRaw['percentComplete'];
    integralization = CourseIntegralization(
      pendingRequiredHours: integralizationRaw['pendingRequiredHours'] as String?,
      pendingElectiveHours: integralizationRaw['pendingElectiveHours'] as String?,
      totalCurriculumHours: integralizationRaw['totalCurriculumHours'] as String?,
      percentComplete: percent is num ? percent.toDouble() : null,
      percentText: integralizationRaw['percentText'] as String?,
    );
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
  return Activity(
    courseName: courseName,
    type: type,
    title: title,
    dateText: dateText,
    date: DateTime.tryParse(raw['date'] as String? ?? ''),
    completed: raw['completed'] == true,
  );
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
    days.add(
      AbsenceDay(
        dateText: dateText,
        numOfAbsences: count,
        date: DateTime.tryParse(dayRaw['date'] as String? ?? ''),
      ),
    );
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
  return LessonPlanEntry(
    title: title,
    content: content,
    dateText: raw['dateText'] as String?,
    start: DateTime.tryParse(raw['start'] as String? ?? ''),
    end: DateTime.tryParse(raw['end'] as String? ?? ''),
    attachments: attachments,
  );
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
  return Participant(
    name: name,
    role: role,
    photo: photo is String ? Uri.tryParse(photo) : null,
    education: raw['education'] as String?,
  );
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
  final teachers = <Participant>[];
  final students = <Participant>[];
  for (final item in teachersRaw) {
    final teacher = decodeParticipant(item);
    if (teacher == null) return null;
    teachers.add(teacher);
  }
  for (final item in studentsRaw) {
    final student = decodeParticipant(item);
    if (student == null) return null;
    students.add(student);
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
  return CourseNews(id: id, title: title, dateText: raw['dateText'] as String?);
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
  return Task(
    title: title,
    description: description,
    dateText: dateText,
    start: DateTime.tryParse(raw['start'] as String? ?? ''),
    end: DateTime.tryParse(raw['end'] as String? ?? ''),
    hasGrade: raw['hasGrade'] == true,
    isGroupTask: raw['isGroupTask'] == true,
    submitted: raw['submitted'] == true,
    canSubmit: raw['canSubmit'] == true,
    isPastDeadline: raw['isPastDeadline'] == true,
    status: status,
  );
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
  return Quiz(
    title: title,
    startText: startText,
    endText: endText,
    start: DateTime.tryParse(raw['start'] as String? ?? ''),
    end: DateTime.tryParse(raw['end'] as String? ?? ''),
    submitted: raw['submitted'] == true,
    canRespond: raw['canRespond'] == true,
    isPastDeadline: raw['isPastDeadline'] == true,
    status: status,
  );
}

/// Decodes a list payload, returning null when any item is invalid so a
/// corrupt resource is never partially exposed as authoritative data.
List<T>? decodeList<T>(Object? raw, T? Function(Object?) decodeItem) {
  if (raw is! List) return null;
  final result = <T>[];
  for (final item in raw) {
    final decoded = decodeItem(item);
    if (decoded == null) return null;
    result.add(decoded);
  }
  return result;
}

/// Decodes the per-subject grade map stored under the `grades` resource.
/// Entries whose key does not match their `courseSectionId` are discarded:
/// subject identity is always the exact classic `courseSectionId`.
Map<String, CachedGradeEntry> decodeGradeEntries(Object? raw) {
  if (raw is! Map) return const {};
  final subjectsRaw = raw['subjects'];
  if (subjectsRaw is! Map) return const {};
  final result = <String, CachedGradeEntry>{};
  for (final entry in subjectsRaw.entries) {
    final key = entry.key;
    if (key is! String) continue;
    final decoded = CachedGradeEntry.fromJson(entry.value);
    if (decoded == null || decoded.courseSectionId != key) continue;
    result[key] = decoded;
  }
  return result;
}

/// Encodes the per-subject grade map. Component payloads are validated with
/// the decoder so malformed data can never be written as a complete grade.
Map<String, dynamic> encodeGradeEntries(Map<String, CachedGradeEntry> entries) {
  final subjects = <String, dynamic>{};
  for (final entry in entries.values) {
    if (entry.status == GradeEntryStatus.complete &&
        decodeGradeComponent(entry.componentJson) == null) {
      continue;
    }
    subjects[entry.courseSectionId] = entry.toJson();
  }
  return {'subjects': subjects};
}

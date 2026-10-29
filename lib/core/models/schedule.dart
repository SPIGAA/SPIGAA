/// Weekly schedule entries returned by the provider's API.
library;

class ClassSession {
  const ClassSession({
    required this.courseName,
    required this.active,
    required this.location,
    required this.start,
    required this.end,
    required this.order,
  });

  final String courseName;
  final bool active;
  final String location;
  final String start;
  final String end;
  final int order;

  factory ClassSession.fromJson(Map<String, dynamic> json) => ClassSession(
    courseName: json['nomeDisciplina'] as String? ?? '',
    active: json['ativo'] as bool? ?? false,
    location: json['local'] as String? ?? '',
    start: json['inicio'] as String? ?? '',
    end: json['fim'] as String? ?? '',
    order: json['ordem'] as int? ?? 0,
  );
}

class ScheduleDay {
  const ScheduleDay({
    required this.weekday,
    required this.weekdayLabel,
    required this.classes,
  });

  /// Provider numbering: 1 = Sunday ... 7 = Saturday (not DateTime.weekday).
  final int weekday;
  final String weekdayLabel;
  final List<ClassSession> classes;

  factory ScheduleDay.fromJson(Map<String, dynamic> json) => ScheduleDay(
    weekday: json['dia'] as int? ?? 0,
    weekdayLabel: json['diaExtenso'] as String? ?? '',
    classes: (json['horariosDisciplinas'] as List? ?? [])
        .map((e) => ClassSession.fromJson(e as Map<String, dynamic>))
        .toList(),
  );
}

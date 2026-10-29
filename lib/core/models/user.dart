/// Student identity and enrollment data returned by the provider's API.
library;

class UserProfile {
  const UserProfile({
    required this.username,
    required this.name,
    required this.surname,
    required this.email,
  });

  final String username;
  final String name;
  final String surname;
  final String email;

  String get fullName => '$name $surname'.trim();

  factory UserProfile.fromJson(Map<String, dynamic> json) => UserProfile(
    username: json['usuario'] as String? ?? '',
    name: json['nome'] as String? ?? '',
    surname: json['sobrenome'] as String? ?? '',
    email: json['email'] as String? ?? '',
  );
}

class Enrollment {
  const Enrollment({
    required this.enrollmentNumber,
    required this.studentId,
    required this.course,
    required this.year,
    required this.term,
  });

  final int enrollmentNumber;
  final int studentId;
  final String course;
  final int year;
  final int term;

  factory Enrollment.fromJson(Map<String, dynamic> json) => Enrollment(
    enrollmentNumber: json['matricula'] as int? ?? 0,
    studentId: json['idDiscente'] as int? ?? 0,
    course: json['curso'] as String? ?? '',
    year: json['ano'] as int? ?? 0,
    term: json['periodo'] as int? ?? 0,
  );
}

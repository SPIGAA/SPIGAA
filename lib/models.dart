/// Data models parsed from the sigaaws.ifsc.edu.br / autenticador responses.
///
/// A barrel so existing imports of `package:student_portal/models.dart` keep
/// working; the real code is split by domain in the `core/models/` subfolder.
library;

export 'core/models/classic.dart';
export 'core/models/grades.dart';
export 'core/models/quiz.dart';
export 'core/models/schedule.dart';
export 'core/models/user.dart';

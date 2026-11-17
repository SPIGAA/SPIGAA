// Checks the formula against a locally authorized live session without
// printing personal academic details.
import 'dart:convert';

import 'package:student_portal/domain/grades_calc.dart';
import 'package:student_portal/models.dart';
import 'package:student_portal/data/services.dart';

import 'tool_credentials.dart';

Future<void> main() async {
  final auth = AuthService();
  final session = await loginUsingEnvironmentCredentials(auth);
  final api = ApiClient(auth: auth, session: session);
  final id = (await api.getEnrollments()).first.studentId;

  final raw = await api.getRaw('/v1/notas/$id');
  final components = (jsonDecode(raw) as List)
      .map((e) => GradeComponent.fromJson(e as Map<String, dynamic>))
      .toList();

  print('Checking computed averages against official values (values omitted).');
  for (final c in components) {
    // Every unit SIGAA graded must match our weighted formula exactly.
    for (final u in c.units) {
      final mine = weightedUnitGrade(u.assessments);
      if (u.grade != null && mine != null && mine != u.grade) {
        print('  !! mismatch in one unit (grades omitted)');
      }
    }
  }

  final pa = periodAverage(components);
  print(
    '\nCompared ${components.length} components; '
    '${pa.gradedSubjects}/${pa.totalSubjects} have grades.',
  );
}

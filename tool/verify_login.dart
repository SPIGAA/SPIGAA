// End-to-end check of the full 6-hop login + all 3 API calls.
import 'package:student_portal/data/services.dart';

import 'tool_credentials.dart';

Future<void> main() async {
  final auth = AuthService();
  final session = await loginUsingEnvironmentCredentials(auth);
  print(
    'login succeeded; '
    'expires in ${session.expiresAt.difference(DateTime.now()).inMinutes} min',
  );

  final api = ApiClient(auth: auth, session: session);

  await api.getUserProfile();
  print('\n/user -> profile received');

  final mats = await api.getEnrollments();
  print('/v1/matriculas -> ${mats.length} enrollment(s) received');

  final id = mats.first.studentId;
  final schedule = await api.getSchedule(id);
  final totalClasses = schedule.fold<int>(
    0,
    (sum, d) => sum + d.classes.length,
  );
  print('/v1/horarios -> ${schedule.length} days, $totalClasses classes');

  final grades = await api.getGrades(id);
  print('/v1/notas -> ${grades.length} components received');

  print(
    '\nOK: full login + all API endpoints verified against the live servers.',
  );
}

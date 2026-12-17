// End-to-end check of the full 6-hop login + the Meu IFSC API endpoints.
// Note: /v1/notas is incomplete; displayed grades come from SIGAA via the
// classic data path (ClassicApi.gradeComponents). The call below only verifies
// that the endpoint responds.
import 'dart:convert';

import 'package:spigaa/data/services.dart';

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

  final grades = jsonDecode(await api.getRaw('/v1/notas/$id'));
  final componentCount = grades is List ? grades.length : 0;
  print('/v1/notas -> $componentCount components received');

  print(
    '\nOK: full login + all Meu IFSC API endpoints verified against the live servers.',
  );
}

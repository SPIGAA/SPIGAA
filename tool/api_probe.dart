// Cheap 404-tolerance probes for endpoints that might expose credit hours
// (needed to weight subjects against each other) or historical grades
// (official `officialAverage` values, to validate the subject-level average formula).
import 'package:student_portal/data/services.dart';

import 'tool_credentials.dart';

Future<void> main() async {
  final auth = AuthService();
  final session = await loginUsingEnvironmentCredentials(auth);
  final api = ApiClient(auth: auth, session: session);
  final id = (await api.getEnrollments()).first.studentId;

  final paths = [
    '/v1/historico/$id',
    '/v1/historico',
    '/v1/notas',
    '/v1/componentes/$id',
    '/v1/matriculas/$id',
    '/v1/discentes/$id/notas',
    '/v1/aulas/$id',
    '/v1/disciplinas/$id',
    '/v1/carga-horaria/$id',
    '/v1/user',
  ];

  for (final p in paths) {
    final safePath = p.replaceAll('$id', '<student-id>');
    try {
      final raw = await api.getRaw(p);
      print('OK    $safePath -> ${raw.length} bytes');
    } catch (e) {
      final status = RegExp(r'HTTP (\d+)').firstMatch('$e')?.group(1) ?? '?';
      print('FAIL  $safePath -> HTTP $status');
    }
  }
}

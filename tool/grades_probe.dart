// Probes whether /v1/notas accepts period filters, targeting the semester
// immediately before the signed-in enrollment. Historical periods may expose
// official averages not yet available for the current period. No
// account-specific year is embedded in this diagnostic.
import 'dart:convert';

import 'package:spigaa/data/services.dart';

import 'tool_credentials.dart';

Future<void> main() async {
  final auth = AuthService();
  final session = await loginUsingEnvironmentCredentials(auth);
  final api = ApiClient(auth: auth, session: session);
  final enrollments = await api.getEnrollments();
  if (enrollments.isEmpty) {
    print('No enrollment returned; cannot determine a previous period.');
    return;
  }
  final enrollment = enrollments.first;
  if (enrollment.year <= 0 || enrollment.term <= 0) {
    print(
      'Enrollment period is unavailable; cannot determine a previous period.',
    );
    return;
  }
  final previousYear = enrollment.term == 1 ? enrollment.year - 1 : enrollment.year;
  final previousTerm = enrollment.term == 1 ? 2 : enrollment.term - 1;
  final id = enrollment.studentId;

  print('Enrollment resolved; probing supported filter shapes.');

  final candidates = [
    '/v1/notas/$id',
    '/v1/notas/$id?ano=$previousYear&periodo=$previousTerm',
    '/v1/notas/$id?ano=$previousYear',
    '/v1/notas/$id?periodo=$previousTerm',
    '/v1/notas/$id/$previousYear/$previousTerm',
    '/v1/notas?discente=$id&ano=$previousYear&periodo=$previousTerm',
    '/v1/notas/$id/historico',
  ];

  for (final path in candidates) {
    try {
      final raw = await api.getRaw(path);
      final decoded = jsonDecode(raw);
      if (decoded is! List) {
        print('Response shape was not a list; payload omitted.');
        continue;
      }
      final components = decoded.whereType<Map<String, dynamic>>().toList();
      if (components.length != decoded.length) {
        print('Response contained non-object entries; payload omitted.');
        continue;
      }
      final withMedia = components.where((e) => e['media'] != null).length;
      final periods = components.map((e) => '${e['ano']}.${e['periodo']}').toSet();
      print(
        'OK -> ${components.length} components; '
        'official media values: $withMedia; period count: ${periods.length}',
      );
    } catch (e) {
      print('FAIL -> request failed');
    }
  }
}

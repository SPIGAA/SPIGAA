// Reports aggregate properties of the /v1/grades response without persisting
// the payload or printing personal academic details.
import 'dart:convert';

import 'package:student_portal/data/services.dart';

import 'tool_credentials.dart';

Future<void> main() async {
  final auth = AuthService();
  final session = await loginUsingEnvironmentCredentials(auth);
  final api = ApiClient(auth: auth, session: session);
  final id = (await api.getEnrollments()).first.studentId;

  // Inspect only aggregate properties; never persist live grades or identifiers.
  final raw = await api.getRaw('/v1/notas/$id');
  final date = jsonDecode(raw) as List<dynamic>;

  final withMedia = date.where((c) => c['media'] != null).length;
  print('\ncomponents=${date.length} withOfficialMedia=$withMedia');
}

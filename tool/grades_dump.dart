// Reports aggregate properties of the /v1/grades response without persisting
// the payload or printing personal academic details.
import 'dart:convert';

import 'package:spigaa/data/services.dart';

import 'tool_credentials.dart';

Future<void> main() async {
  final auth = AuthService();
  final session = await loginUsingEnvironmentCredentials(auth);
  final api = ApiClient(auth: auth, session: session);
  final id = (await api.getEnrollments()).first.studentId;

  // Inspect only aggregate properties; never persist live grades or identifiers.
  final raw = await api.getRaw('/v1/notas/$id');
  final decoded = jsonDecode(raw);
  if (decoded is! List) {
    print('\nResponse shape was not a list; payload omitted.');
    return;
  }
  final components = decoded.whereType<Map<String, dynamic>>().toList();
  if (components.length != decoded.length) {
    print('\nResponse contained non-object entries; payload omitted.');
    return;
  }

  final withMedia = components.where((c) => c['media'] != null).length;
  print('\ncomponents=${components.length} withOfficialMedia=$withMedia');
}

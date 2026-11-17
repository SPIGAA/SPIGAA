// Does the SIGAA API expose a profile picture for the logged account?
//
// Answer (checked against the live servers): no. `/user` returns profile fields
// but no photo or avatar URL — and
// every plausible photo endpoint 404s. The original provider app never
// fetched a photo either (docs/authentication-and-api.md). Kept as a re-runnable
// diagnostic alongside tool/api_probe.dart.
//
import 'package:student_portal/core/config.dart';
import 'package:student_portal/data/services.dart';

import 'tool_credentials.dart';

Future<void> main() async {
  final auth = AuthService();
  final session = await loginUsingEnvironmentCredentials(auth);

  final api = ApiClient(auth: auth, session: session);
  final id = (await api.getEnrollments()).first.studentId;
  print('Enrollment resolved.\n');

  print('=== raw /user (auth host): the profile payload ===');
  try {
    await api.getUserProfile();
    print('Profile received (personal fields omitted).');
  } catch (e) {
    print('FAIL $e');
  }

  // Everything a picture could plausibly hang off: the v1 API, the auth host
  // and the classic SIGAA webapp (same host in other IFs).
  final candidates = [
    '${AppConfig.authBase}/user/foto',
    '${AppConfig.authBase}/foto',
    '/v1/discentes/$id',
    '/v1/discentes/$id/foto',
    '/v1/discentes/$id/avatar',
    '/v1/discente/$id',
    '/v1/alunos/$id',
    '/v1/foto/$id',
    '/v1/foto/discente/$id',
    '/v1/fotos/$id',
    '/v1/imagem/$id',
    '/v1/avatar/$id',
    '/v1/user',
    '/v1/perfil',
    '/v1/users/me',
    '${AppConfig.apiBase}/sigaa/',
    '${AppConfig.apiBase}/sigaa/aluno/foto.jsf',
    '${AppConfig.apiBase}/sigaa/image.jsf',
  ];

  print('\n=== candidate photo endpoints ===');
  for (final p in candidates) {
    try {
      final raw = await api.getRaw(p);
      print('OK -> response received (${raw.length} bytes)');
    } catch (e) {
      final status = RegExp(r'HTTP (\d+)').firstMatch('$e')?.group(1) ?? '?';
      print('FAIL -> HTTP $status');
    }
  }

  // Full enumeration would settle it for good, but the API exposes no docs.
  print(
    '\n=== route enumeration (all absent -> guesses are the only option) ===',
  );
  for (final p in [
    '/actuator',
    '/actuator/mappings',
    '/v3/api-docs',
    '/swagger-ui.html',
  ]) {
    try {
      final raw = await api.getRaw(p);
      print('OK -> ${raw.length} bytes');
    } catch (e) {
      final status = RegExp(r'HTTP (\d+)').firstMatch('$e')?.group(1) ?? '?';
      print('FAIL  $p -> HTTP $status');
    }
  }
}

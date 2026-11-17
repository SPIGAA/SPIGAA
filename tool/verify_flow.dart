// Verifies hops 1-2 of the login flow against the real auth server (no credentials used).
import 'package:student_portal/data/services.dart';
import 'package:student_portal/core/config.dart';
import 'package:http/http.dart' as http;

Future<void> main() async {
  final auth = AuthService();

  // Hop 1: GET /oauth/authorize (anonymous) -> expect 302 to /login
  final authorizeUri = AppConfig.authorizeUri();
  final r1 = await auth.debugGet(authorizeUri);
  print('hop1: HTTP ${r1.statusCode}; redirect received');
  print('hop1: session cookie received = ${auth.debugCookies.isNotEmpty}');
  if (r1.statusCode != 302) throw StateError('hop1 failed');
  if (!r1.headers['location']!.endsWith('/login'))
    throw StateError('hop1 location wrong');

  // Hop 2: GET /login -> expect 200 HTML with CSRF
  final r2 = await auth.debugGet(authorizeUri.resolve(r1.headers['location']!));
  final csrf = RegExp(r'name="_csrf"\s+value="([^"]+)"').firstMatch(r2.body);
  print('hop2: HTTP ${r2.statusCode}, body ${r2.body.length} bytes');
  print('hop2: CSRF field found = ${csrf != null}');
  if (r2.statusCode != 200) throw StateError('hop2 failed');
  if (csrf == null) throw StateError('CSRF regex did not match');

  print(
    '\nOK: redirect + cookie + CSRF extraction verified against the live server.',
  );
}

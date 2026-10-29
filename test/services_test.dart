import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:student_portal/core/config.dart';
import 'package:student_portal/data/services.dart';

void main() {
  group('redactLogPath', () {
    test('redacts student-scoped path IDs and discards query values', () {
      expect(
        redactLogPath('/v1/horarios/student-identifier?access_token=secret'),
        '/v1/horarios/[redacted]',
      );
      expect(
        redactLogPath(
          'https://sigaaws.example/v1/notas/enrollment-id?student=private',
        ),
        '/v1/notas/[redacted]',
      );
      expect(redactLogPath('/user?email=private'), '/user');
    });
  });

  group('classifyTransport', () {
    test('DNS failure -> network', () {
      final kind = classifyTransport(
        http.ClientException("Failed host lookup: 'autenticador.ifsc.edu.br'"),
      );
      expect(kind, AuthFailure.network);
      expect(friendlyMessage(kind), contains('internet'));
    });

    test('connection refused -> unreachable', () {
      final kind = classifyTransport(
        const SocketException('Connection refused (os error 111)'),
      );
      expect(kind, AuthFailure.unreachable);
    });

    test('timeout -> timeout', () {
      final kind = classifyTransport(TimeoutException('No data received'));
      expect(kind, AuthFailure.timeout);
      expect(friendlyMessage(kind), contains('timed out'));
    });

    test('certificate failure -> tls', () {
      final kind = classifyTransport(
        http.ClientException('HandshakeException: CERTIFICATE_VERIFY_FAILED'),
      );
      expect(kind, AuthFailure.tls);
    });

    test('network unreachable -> unreachable', () {
      final kind = classifyTransport(
        const SocketException('Network is unreachable (os error 101)'),
      );
      expect(kind, AuthFailure.unreachable);
    });
  });

  group('AuthService.login failure reporting', () {
    /// Drives the real [AuthService.login] against a fake transport.
    Future<AuthException> runLogin(MockClient client) async {
      final auth = AuthService(client: client);
      try {
        await auth.login('usuario', 'senha');
        fail('login should have thrown');
      } on AuthException catch (e) {
        return e;
      }
    }

    test(
      'unreachable host at hop 1 -> network message, hop recorded',
      () async {
        final e = await runLogin(
          MockClient((_) async {
            throw http.ClientException(
              "Failed host lookup: 'autenticador.ifsc.edu.br'",
              AppConfig.authorizeUri(),
            );
          }),
        );
        expect(e.kind, AuthFailure.network);
        expect(e.hop, '1 GET /oauth/authorize');
        expect(e.message, contains('internet'));
        expect(e.cause, 'ClientException');
        expect(e.cause, isNot(contains('autenticador.ifsc.edu.br')));
      },
    );

    test('server 500 at hop 1 -> server message', () async {
      final e = await runLogin(
        MockClient((_) async => http.Response('boom', 500)),
      );
      expect(e.kind, AuthFailure.server);
      expect(e.message, contains('500'));
    });

    test(
      'captive portal (200 instead of redirect) -> explains the cause',
      () async {
        final e = await runLogin(
          MockClient(
            (_) async => http.Response('<html>hotel wifi</html>', 200),
          ),
        );
        expect(e.kind, AuthFailure.session);
        expect(e.message, contains('captive portal'));
      },
    );

    test('rejected credentials at hop 3 -> badCredentials', () async {
      var call = 0;
      final e = await runLogin(
        MockClient((request) async {
          call++;
          if (call == 1) {
            return http.Response(
              '',
              302,
              headers: {'location': '${AppConfig.authBase}/login'},
            );
          }
          if (call == 2) {
            return http.Response(
              '<form><input type="hidden" name="_csrf" value="tok"/></form>',
              200,
            );
          }
          // Spring bounces bad credentials back to /login?error.
          return http.Response(
            '',
            302,
            headers: {'location': '${AppConfig.authBase}/login?error'},
          );
        }),
      );
      expect(e.kind, AuthFailure.badCredentials);
      expect(e.message, 'The username or password is invalid.');
      expect(e.hop, '3 POST /login');
    });

    test(
      'credentials rejected by re-rendering the form -> badCredentials',
      () async {
        var call = 0;
        final e = await runLogin(
          MockClient((request) async {
            call++;
            if (call == 1) {
              return http.Response(
                '',
                302,
                headers: {'location': '${AppConfig.authBase}/login'},
              );
            }
            if (call == 2) {
              return http.Response(
                '<form><input type="hidden" name="_csrf" value="tok"/></form>',
                200,
              );
            }
            return http.Response(
              '<form><input type="hidden" name="_csrf" value="tok"/>bad creds</form>',
              200,
            );
          }),
        );
        expect(e.kind, AuthFailure.badCredentials);
        expect(e.message, 'The username or password is invalid.');
      },
    );

    test('missing CSRF -> session message naming the step', () async {
      final e = await runLogin(
        MockClient((request) async {
          if (request.method == 'GET' &&
              request.url.path == '/oauth/authorize') {
            return http.Response(
              '',
              302,
              headers: {'location': '${AppConfig.authBase}/login'},
            );
          }
          return http.Response('<html>no token here</html>', 200);
        }),
      );
      expect(e.kind, AuthFailure.session);
      expect(e.message, contains('CSRF'));
    });

    test('token endpoint errors do not expose server response text', () async {
      var call = 0;
      final e = await runLogin(
        MockClient((request) async {
          call++;
          if (call == 1) {
            return http.Response(
              '',
              302,
              headers: {'location': '${AppConfig.authBase}/login'},
            );
          }
          if (call == 2) {
            return http.Response(
              '<form><input type="hidden" name="_csrf" value="tok"/></form>',
              200,
            );
          }
          if (call == 3) {
            return http.Response(
              '',
              302,
              headers: {'location': '${AppConfig.authBase}/oauth/authorize'},
            );
          }
          if (call == 4) {
            return http.Response(
              '',
              302,
              headers: {
                'location':
                    'meuIFSC://br.edu.ifsc.dtic.x?code=abc&state=${AppConfig.oAuthState}',
              },
            );
          }
          return http.Response(
            jsonEncode({
              'error': 'invalid_grant',
              'error_description': 'code already used',
            }),
            400,
            headers: {'content-type': 'application/json'},
          );
        }),
      );
      expect(e.kind, AuthFailure.oauth);
      expect(e.message, contains('400'));
      expect(e.message, isNot(contains('code already used')));
    });

    test('timeout during a hop -> timeout message', () async {
      final auth = AuthService(
        client: MockClient((_) async {
          await Future<void>.delayed(const Duration(seconds: 5));
          return http.Response('', 200);
        }),
        timeout: const Duration(milliseconds: 100),
      );
      AuthException thrown;
      try {
        await auth.login('usuario', 'senha');
        fail('login should have thrown');
      } on AuthException catch (e) {
        thrown = e;
      }
      expect(thrown.kind, AuthFailure.timeout);
      expect(thrown.message, contains('timed out'));
      expect(thrown.hop, '1 GET /oauth/authorize');
    });
  });

  group('ApiClient host routing', () {
    // Regression: `_get` once forwarded only `url.path`, so `/user` was
    // re-attached to apiBase (sigaaws) and 404'd — it lives on
    // autenticador.ifsc.edu.br (docs/authentication-and-api.md).
    test(
      'Meu IFSC profile, enrollment, and schedule endpoints are requested',
      () async {
        final requested = <Uri>[];
        final client = MockClient((request) async {
          requested.add(request.url);
          if (request.url.path == '/user') {
            return http.Response(
              '{"usuario":"u","nome":"N","sobrenome":"S","email":"e"}',
              200,
              headers: {'content-type': 'application/json'},
            );
          }
          return http.Response(
            '[]',
            200,
            headers: {'content-type': 'application/json'},
          );
        });

        final api = ApiClient(
          auth: AuthService(client: client),
          session: Session(
            accessToken: 't',
            refreshToken: 'r',
            expiresAt: DateTime.now(),
          ),
          client: client,
        );

        await api.getUserProfile();
        await api.getEnrollments();
        await api.getSchedule(1);

        expect(requested.map((u) => '$u'), [
          '${AppConfig.authBase}/user',
          '${AppConfig.apiBase}/v1/matriculas',
          '${AppConfig.apiBase}/v1/horarios/1',
        ]);
      },
    );

    test(
      'an HTTP error surfaces as AuthException, not as a decode error',
      () async {
        final client = MockClient((_) async => http.Response('Not Found', 404));
        final api = ApiClient(
          auth: AuthService(client: client),
          session: Session(
            accessToken: 't',
            refreshToken: 'r',
            expiresAt: DateTime.now(),
          ),
          client: client,
        );

        await expectLater(
          api.getUserProfile(),
          throwsA(
            isA<AuthException>()
                .having((e) => e.kind, 'kind', AuthFailure.api)
                .having((e) => e.message, 'message', contains('404'))
                .having(
                  (e) => e.message,
                  'is not the decode message',
                  isNot(contains('formato inválido')),
                ),
          ),
        );
      },
    );
  });
}

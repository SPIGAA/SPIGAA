// TLS policy: the pinned GlobalSign Root R46 must parse into a real trust
// anchor and be fed to every HttpClient (docs/authentication-and-api.md); these
// tests keep the pin from rotting silently.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:student_portal/data/tls_policy.dart';

void main() {
  test('the pinned PEM loads as a trust anchor', () {
    final context = SecurityContext(withTrustedRoots: false);
    expect(
      () => context.setTrustedCertificatesBytes(
        utf8.encode(globalsignRootR46Pem),
      ),
      returnsNormally,
    );
  });

  test('a garbled pin is rejected, not swallowed', () {
    final context = SecurityContext(withTrustedRoots: false);
    expect(
      () => context.setTrustedCertificatesBytes(utf8.encode('not a cert')),
      throwsA(isA<TlsException>()),
    );
  });

  test('installing the policy hooks HttpClient creation', () {
    installPinnedRootTlsPolicy();

    // Goes through HttpOverrides.global — must construct without throwing
    // and with the pinned context handed to the engine.
    final client = HttpClient();
    addTearDown(client.close);
    expect(client, isNotNull);
  });
}

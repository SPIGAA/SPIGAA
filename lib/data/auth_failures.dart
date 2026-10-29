/// Why a call failed, so the UI can say something actionable
/// (internet / server / credentials / ...) instead of a raw exception.
///
/// Pure Dart on purpose: no Flutter import, so `tool/` scripts can reuse it.
library;

import 'dart:async';

import 'package:http/http.dart' as http;

enum AuthFailure {
  /// No network at all, or DNS could not resolve the host.
  network,

  /// Host resolved but the connection was refused/reset/unreachable.
  unreachable,

  /// The request was sent but no answer arrived in time.
  timeout,

  /// TLS/handshake/certificate problem.
  tls,

  /// The auth server rejected the username/password.
  badCredentials,

  /// Spring session/CSRF problems (login page shape changed, expired session).
  session,

  /// OAuth hop problems: no `code`, bad `state`, token endpoint refused.
  oauth,

  /// The server answered with an HTTP error (5xx, unexpected 200, ...).
  server,

  /// The authenticated data API returned an error.
  api,

  sessionExpired,
  unknown,
}

class AuthException implements Exception {
  AuthException(
    this.message, {
    this.kind = AuthFailure.unknown,
    this.hop,
    this.cause,
  });

  /// Diagnostic text for the app's expandable error detail and `tool/` scripts.
  ///
  /// The *user-facing* wording is decided in the UI layer, driven by [kind]
  /// and [hop] through the localization library (see `lib/app/l10n.dart`).
  final String message;
  final AuthFailure kind;

  /// Which step of the flow failed (for sanitized diagnostics).
  final String? hop;

  /// Sanitized technical category (never include raw URLs, payloads, or tokens).
  final String? cause;

  @override
  String toString() => message;
}

/// Maps a low-level transport exception to an [AuthFailure].
/// Deliberately avoids `dart:io` so the same code compiles for web.
AuthFailure classifyTransport(Object e) {
  // http.ClientException exposes `message` + `uri`; inner causes ride along in
  // the toString of the wrapped exception, so inspect the combined text.
  final detail = [
    e,
    e.runtimeType,
    if (e is http.ClientException) e.message,
    if (e is http.ClientException) e.uri,
  ].join(' ');
  if (e is TimeoutException ||
      detail.contains('TimeoutException') ||
      detail.contains('timed out')) {
    return AuthFailure.timeout;
  }
  if (detail.contains('HandshakeException') ||
      detail.contains('CertificateException') ||
      detail.contains('CERTIFICATE_VERIFY') ||
      detail.contains('SSL') ||
      detail.contains('TlsException')) {
    return AuthFailure.tls;
  }
  if (detail.contains('SocketException') ||
      detail.contains('ClientException')) {
    if (detail.contains('Failed host lookup') ||
        detail.contains('No address associated') ||
        detail.contains('Name or service not known')) {
      return AuthFailure.network;
    }
    if (detail.contains('Connection refused') ||
        detail.contains('Connection reset') ||
        detail.contains('Network is unreachable') ||
        detail.contains('No route to host') ||
        detail.contains('Connection closed')) {
      return AuthFailure.unreachable;
    }
    return AuthFailure.network;
  }
  return AuthFailure.unknown;
}

/// English diagnostic description of a failure.
///
/// This is a *diagnostic* string (used in [AuthException.message] and `tool/`
/// scripts). The user-visible text is localized separately in the UI layer,
/// so keep this in sync only for logging purposes.
String friendlyMessage(AuthFailure kind, {String? hop}) {
  switch (kind) {
    case AuthFailure.network:
      return 'No internet connection or the server could not be found (DNS). '
          'Check your network and try again.';
    case AuthFailure.unreachable:
      return 'The server refused the connection. Check your network and try again.';
    case AuthFailure.timeout:
      return 'The server timed out. Try again shortly.';
    case AuthFailure.tls:
      return 'The secure TLS/certificate connection to the server failed.';
    case AuthFailure.badCredentials:
      return 'The username or password is invalid.';
    case AuthFailure.session:
      return 'The login session could not be established '
          '${hop == null ? '' : '($hop)'}. Try again.';
    case AuthFailure.oauth:
      return 'The authentication server did not authorize the app. Try again.';
    case AuthFailure.server:
      return 'The server returned an error ${hop == null ? '' : '($hop) '}. '
          'Try again later.';
    case AuthFailure.api:
      return 'The data API returned an error. Try again later.';
    case AuthFailure.sessionExpired:
      return 'Your session expired. Sign in again.';
    case AuthFailure.unknown:
      return 'Unexpected error${hop == null ? '' : ' at $hop'}. Try again.';
  }
}

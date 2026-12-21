/// Replays the IFSC login flow documented in docs/authentication-and-api.md.
///
/// Pure Dart on purpose: no Flutter import, so `tool/` scripts can reuse it.
library;

import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'package:spigaa/core/config.dart';
import 'package:spigaa/data/auth_failures.dart';
import 'package:spigaa/data/logging.dart';
import 'package:spigaa/data/session.dart';
import 'package:spigaa/data/transport.dart';

class AuthService {
  AuthService({http.Client? client, this.timeout = const Duration(seconds: 20)})
    : _client = client ?? http.Client();

  final http.Client _client;

  /// Per-request timeout; injectable so tests don't wait 20s.
  final Duration timeout;
  final Map<String, String> _cookies = {};
  Future<void> _operationTail = Future<void>.value();

  /// Serializes login and refresh operations because both mutate the shared
  /// cookie jar. Primary-session recovery may run while an API refresh is in
  /// flight; sharing the queue prevents one flow from corrupting the other.
  Future<T> _serialize<T>(Future<T> Function() operation) async {
    final previous = _operationTail;
    final gate = Completer<void>();
    _operationTail = gate.future;
    await previous;
    try {
      return await operation();
    } finally {
      gate.complete();
    }
  }

  // Test/diagnostic hooks (tool/verify_flow.dart).
  Map<String, String> get debugCookies => Map.unmodifiable(_cookies);
  Future<http.Response> debugGet(Uri url) => _send(
    http.Request('GET', url)
      ..followRedirects = false
      ..headers.addAll(_browserHeaders),
    hop: 'debug-get',
  );

  static const _browserHeaders = {
    'Accept': 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
    'User-Agent':
        'Mozilla/5.0 (iPhone; CPU iPhone OS 18_6 like Mac OS X) AppleWebKit/605.1.15 '
        '(KHTML, like Gecko) Mobile/15E148',
  };

  /// Sends [request] without following redirects, keeping the cookie jar in sync.
  Future<http.Response> _send(http.BaseRequest request, {required String hop}) {
    if (_cookies.isNotEmpty) {
      request.headers['Cookie'] = _cookies.entries
          .map((e) => '${e.key}=${e.value}')
          .join('; ');
    }
    return timedSend(
      () async {
        final streamed = await _client.send(request);
        final response = await http.Response.fromStream(streamed);
        _absorbCookies(response);
        return response;
      },
      hop: hop,
      timeout: timeout,
    );
  }

  void _absorbCookies(http.Response response) {
    final raw = response.headers['set-cookie'];
    if (raw == null) return;
    // One cookie in practice (JSESSIONID); attributes follow after ';'.
    for (final part in raw.split(RegExp(r',\s*(?=[\w-]+=)'))) {
      final pair = part.split(';').first.trim();
      final eq = pair.indexOf('=');
      if (eq > 0) {
        _cookies[pair.substring(0, eq).trim()] = pair.substring(eq + 1).trim();
      }
    }
  }

  /// Extracts the Location header, classifying non-redirect answers.
  String _requireRedirect(http.Response response, String what) {
    final status = response.statusCode;
    if (status < 300 || status >= 400) {
      // A 200 here usually means a captive portal / proxy answered instead.
      authLog('$what: expected 3xx, received $status');
      if (status >= 500) {
        throw AuthException(
          'The server returned HTTP $status at $what. Try again later.',
          kind: AuthFailure.server,
          hop: what,
          cause: 'status=$status',
        );
      }
      throw AuthException(
        'The server returned HTTP $status instead of redirecting at $what. '
        'A captive portal or network proxy may be intercepting the request.',
        kind: AuthFailure.session,
        hop: what,
        cause: 'status=$status',
      );
    }
    final location = response.headers['location'];
    if (location == null) {
      authLog('$what: 3xx response has no Location header');
      throw AuthException(
        friendlyMessage(AuthFailure.session, hop: what),
        kind: AuthFailure.session,
        hop: what,
        cause: 'missing Location',
      );
    }
    return location;
  }

  /// Logs in with username/password against the IFSC auth server.
  Future<Session> login(String username, String password) =>
      _serialize(() => _login(username, password));

  Future<Session> _login(String username, String password) async {
    authLog('login started @ ${Uri.parse(AppConfig.authBase).host}');
    _cookies.clear();

    // 1. /oauth/authorize -> 302 /login (anonymous)
    var res = await _send(
      http.Request('GET', AppConfig.authorizeUri())
        ..followRedirects = false
        ..headers.addAll(_browserHeaders),
      hop: '1 GET /oauth/authorize',
    );
    final loginUrl = AppConfig.authorizeUri().resolve(
      _requireRedirect(res, '/login'),
    );

    // 2. GET /login -> HTML with hidden CSRF token
    res = await _send(
      http.Request('GET', loginUrl)
        ..followRedirects = false
        ..headers.addAll(_browserHeaders),
      hop: '2 GET /login',
    );
    if (res.statusCode != 200) {
      authLog('2: login page returned HTTP ${res.statusCode}');
      throw AuthException(
        friendlyMessage(AuthFailure.server, hop: 'GET /login'),
        kind: AuthFailure.server,
        hop: '2 GET /login',
        cause: 'status=${res.statusCode}',
      );
    }
    final csrf = RegExp(r'name="_csrf"\s+value="([^"]+)"').firstMatch(res.body);
    if (csrf == null) {
      authLog('2: CSRF token not found in HTML (${res.body.length} bytes)');
      throw AuthException(
        friendlyMessage(AuthFailure.session, hop: 'token CSRF'),
        kind: AuthFailure.session,
        hop: '2 GET /login',
        cause: 'csrf regex miss',
      );
    }
    authLog('2: CSRF token received');

    // 3. POST /login -> 302 back to /oauth/authorize (new JSESSIONID)
    res = await _send(
      http.Request('POST', loginUrl)
        ..followRedirects = false
        ..headers.addAll({
          ..._browserHeaders,
          'Content-Type': 'application/x-www-form-urlencoded',
          'Origin': AppConfig.authBase,
          'Referer': loginUrl.toString(),
        })
        ..bodyFields = {
          '_csrf': csrf.group(1)!,
          'username': username,
          'password': password,
        },
      hop: '3 POST /login',
    );

    // Spring redirects to /login?error (or re-renders the form) on bad credentials.
    if (res.statusCode == 302) {
      final location = res.headers['location'] ?? '';
      if (location.contains('/login')) {
        authLog('3: credentials rejected (redirect to login)');
        throw AuthException(
          'The username or password is invalid.',
          kind: AuthFailure.badCredentials,
          hop: '3 POST /login',
          cause: 'redirected to the login page',
        );
      }
    } else if (res.statusCode == 200 && res.body.contains('name="_csrf"')) {
      authLog('3: login form re-rendered; credentials rejected');
      throw AuthException(
        'The username or password is invalid.',
        kind: AuthFailure.badCredentials,
        hop: '3 POST /login',
        cause: 'status=200 form',
      );
    } else {
      authLog('3: unexpected status ${res.statusCode}');
      throw AuthException(
        friendlyMessage(AuthFailure.server, hop: 'POST /login'),
        kind: AuthFailure.server,
        hop: '3 POST /login',
        cause: 'status=${res.statusCode}',
      );
    }

    // 4. GET /oauth/authorize (authenticated) -> registered callback URI.
    final authorizeUrl = Uri.parse(res.headers['location']!);
    res = await _send(
      http.Request('GET', authorizeUrl)
        ..followRedirects = false
        ..headers.addAll(_browserHeaders),
      hop: '4 GET /oauth/authorize',
    );
    final callback = authorizeUrl.resolve(
      _requireRedirect(res, 'the app callback'),
    );

    final code = callback.queryParameters['code'];
    if (code == null) {
      authLog('4: callback has no authorization code');
      throw AuthException(
        friendlyMessage(AuthFailure.oauth, hop: 'missing authorization code'),
        kind: AuthFailure.oauth,
        hop: '4 GET /oauth/authorize',
        cause: 'authorization code missing from callback',
      );
    }
    if (callback.queryParameters['state'] != AppConfig.oAuthState) {
      authLog('4: callback state mismatch');
      throw AuthException(
        friendlyMessage(AuthFailure.oauth, hop: 'invalid state'),
        kind: AuthFailure.oauth,
        hop: '4 GET /oauth/authorize',
        cause: 'state mismatch',
      );
    }
    authLog('4: authorization code received');

    return _exchangeCode(code);
  }

  Future<Session> _exchangeCode(String code) async {
    final res = await _send(
      http.Request('POST', Uri.parse('${AppConfig.authBase}/oauth/token'))
        ..followRedirects = false
        ..headers.addAll({
          'Authorization':
              'Basic ${base64.encode(utf8.encode('${AppConfig.clientId}:${AppConfig.clientSecret}'))}',
          'Content-Type': 'application/x-www-form-urlencoded; charset=utf-8',
        })
        ..bodyFields = {
          'code': code,
          'grant_type': 'authorization_code',
          'redirect_uri': AppConfig.redirectUri,
          'client_id': AppConfig.clientId,
          'client_secret': AppConfig.clientSecret,
        },
      hop: '5 POST /oauth/token',
    );
    if (res.statusCode != 200) {
      authLog('5: token exchange rejected (HTTP ${res.statusCode})');
      throw AuthException(
        'Could not obtain an access token (HTTP ${res.statusCode}).',
        kind: AuthFailure.oauth,
        hop: '5 POST /oauth/token',
        cause: 'status=${res.statusCode}',
      );
    }
    final session = Session.fromJson(
      jsonDecode(res.body) as Map<String, dynamic>,
    );
    authLog(
      '5: token received; expires in '
      '${session.expiresAt.difference(DateTime.now()).inMinutes} min',
    );
    return session;
  }

  Future<Session> refresh(Session session) =>
      _serialize(() => _refresh(session));

  Future<Session> _refresh(Session session) async {
    final res = await _send(
      http.Request('POST', Uri.parse('${AppConfig.authBase}/oauth/token'))
        ..followRedirects = false
        ..headers.addAll({
          'Authorization':
              'Basic ${base64.encode(utf8.encode('${AppConfig.clientId}:${AppConfig.clientSecret}'))}',
          'Content-Type': 'application/x-www-form-urlencoded; charset=utf-8',
        })
        ..bodyFields = {
          'grant_type': 'refresh_token',
          'refresh_token': session.refreshToken,
          'client_id': AppConfig.clientId,
          'client_secret': AppConfig.clientSecret,
        },
      hop: 'refresh POST /oauth/token',
    );
    if (res.statusCode != 200) {
      authLog('refresh: rejected (HTTP ${res.statusCode})');
      throw AuthException(
        friendlyMessage(AuthFailure.sessionExpired),
        kind: AuthFailure.sessionExpired,
        hop: 'refresh',
        cause: 'status=${res.statusCode}',
      );
    }
    final renewed = Session.fromJson(
      jsonDecode(res.body) as Map<String, dynamic>,
    );
    authLog(
      'refresh: token renewed; expires in '
      '${renewed.expiresAt.difference(DateTime.now()).inMinutes} min',
    );
    return renewed;
  }
}

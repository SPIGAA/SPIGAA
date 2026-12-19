/// Authenticated JSON GETs against the provider's data and profile APIs.
/// On 401 it refreshes the token once and retries.
///
/// Pure Dart on purpose: no Flutter import, so `tool/` scripts can reuse it.
library;

import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:spigaa/core/config.dart';
import 'package:spigaa/data/auth_failures.dart';
import 'package:spigaa/data/auth_service.dart';
import 'package:spigaa/data/logging.dart';
import 'package:spigaa/data/session.dart';
import 'package:spigaa/data/transport.dart';
import 'package:spigaa/models.dart';

class ApiClient {
  ApiClient({required this.auth, required this.session, http.Client? client})
    : _client = client ?? http.Client();

  final AuthService auth;
  Session session;
  final http.Client _client;

  /// GET returning the decoded JSON.
  ///
  /// The full [Uri] is forwarded — never just `url.path`, because `/user`
  /// lives on [AppConfig.authBase] while `/v1/*` lives on [AppConfig.apiBase]
  /// (docs/authentication-and-api.md).
  Future<dynamic> _get(Uri url) async {
    final body = await _getRaw(url);
    try {
      return jsonDecode(body);
    } catch (e) {
      final label = redactLogPath(url.path);
      authLog('GET $label -> response is not JSON: ${e.runtimeType}');
      throw AuthException(
        'The API returned an invalid response format.',
        kind: AuthFailure.api,
        hop: 'GET $label',
        cause: e.runtimeType.toString(),
      );
    }
  }

  /// GET returning the raw body for a path (or absolute URL) on `apiBase`.
  /// Convenience for `tool/` diagnostics; app code uses `_get(Uri)`.
  Future<String> getRaw(String path) => _getRaw(
    Uri.parse(path.startsWith('http') ? path : '${AppConfig.apiBase}$path'),
  );

  /// GET returning the raw body. Throws [AuthException] on failure, so
  /// callers never misreport an HTTP error as a decode error.
  Future<String> _getRaw(Uri url) async {
    final label = redactLogPath(url.path);
    var response = await timedSend(
      () => _client.get(url, headers: _headers()),
      hop: 'GET $label',
    );
    if (response.statusCode == 401) {
      authLog('GET $label -> 401, refreshing token');
      session = await auth.refresh(session);
      response = await timedSend(
        () => _client.get(url, headers: _headers()),
        hop: 'GET $label',
      );
    }
    if (response.statusCode == 401 || response.statusCode == 403) {
      authLog('GET $label -> ${response.statusCode} after refresh');
      throw AuthException(
        friendlyMessage(AuthFailure.sessionExpired),
        kind: AuthFailure.sessionExpired,
        hop: 'GET $label',
      );
    }
    if (response.statusCode != 200) {
      final kind = response.statusCode >= 500
          ? AuthFailure.server
          : AuthFailure.api;
      authLog('GET $label -> HTTP ${response.statusCode}');
      throw AuthException(
        '${friendlyMessage(kind)} (HTTP ${response.statusCode} at $label)',
        kind: kind,
        hop: 'GET $label',
        cause: 'status=${response.statusCode}',
      );
    }
    return response.body;
  }

  Map<String, String> _headers() => {
    'Accept': 'application/json',
    'Authorization': 'Bearer ${session.accessToken}',
  };

  Future<UserProfile> getUserProfile() async => UserProfile.fromJson(
    await _get(Uri.parse('${AppConfig.authBase}/user')) as Map<String, dynamic>,
  );

  Future<List<Enrollment>> getEnrollments() async =>
      (await _get(Uri.parse('${AppConfig.apiBase}/v1/matriculas')) as List)
          .map((e) => Enrollment.fromJson(e as Map<String, dynamic>))
          .toList();

  Future<List<RestGradeRecord>> getGrades(int studentId) async =>
      (await _get(Uri.parse('${AppConfig.apiBase}/v1/notas/$studentId')) as List)
          .map((e) => RestGradeRecord.fromJson(e as Map<String, dynamic>))
          .toList();

  Future<List<ScheduleDay>> getSchedule(int studentId) async =>
      (await _get(Uri.parse('${AppConfig.apiBase}/v1/horarios/$studentId'))
              as List)
          .map((e) => ScheduleDay.fromJson(e as Map<String, dynamic>))
          .toList();
}

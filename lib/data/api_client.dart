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
import 'package:spigaa/data/health/service_health.dart';
import 'package:spigaa/data/logging.dart';
import 'package:spigaa/data/session.dart';
import 'package:spigaa/data/transport.dart';
import 'package:spigaa/models.dart';

class ApiClient {
  ApiClient({
    required this.auth,
    required this.session,
    http.Client? client,
    this.healthObserver,
  }) : _client = client ?? http.Client();

  final AuthService auth;
  Session session;
  final http.Client _client;

  /// Reports outcomes of real authenticated requests to the health tracker.
  final ServiceHealthObserver? healthObserver;

  void _report(ServiceHealthOutcome outcome) {
    healthObserver?.call(
      ServiceHealthObservation(MonitoredService.restApi, outcome),
    );
  }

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
      _report(ServiceHealthOutcome.parseError);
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
    late http.Response response;
    try {
      response = await timedSend(
        () => _client.get(url, headers: _headers()),
        hop: 'GET $label',
      );
    } on AuthException catch (error) {
      _report(serviceOutcomeForAuthFailure(error.kind));
      rethrow;
    }
    if (response.statusCode == 401) {
      authLog('GET $label -> 401, refreshing token');
      try {
        session = await auth.refresh(session);
      } on AuthException catch (error) {
        _report(serviceOutcomeForAuthFailure(error.kind));
        rethrow;
      }
      try {
        response = await timedSend(
          () => _client.get(url, headers: _headers()),
          hop: 'GET $label',
        );
      } on AuthException catch (error) {
        _report(serviceOutcomeForAuthFailure(error.kind));
        rethrow;
      }
    }
    if (response.statusCode == 401) {
      authLog('GET $label -> 401 after refresh');
      _report(ServiceHealthOutcome.authentication);
      throw AuthException(
        friendlyMessage(AuthFailure.sessionExpired),
        kind: AuthFailure.sessionExpired,
        hop: 'GET $label',
      );
    }
    if (response.statusCode == 403) {
      authLog('GET $label -> 403 after refresh');
      _report(ServiceHealthOutcome.authorization);
      throw AuthException(
        friendlyMessage(AuthFailure.sessionExpired),
        kind: AuthFailure.sessionExpired,
        hop: 'GET $label',
      );
    }
    if (response.statusCode != 200) {
      final kind = response.statusCode >= 500 ? AuthFailure.server : AuthFailure.api;
      _report(
        response.statusCode >= 500
            ? ServiceHealthOutcome.serverError
            : ServiceHealthOutcome.clientError,
      );
      authLog('GET $label -> HTTP ${response.statusCode}');
      throw AuthException(
        '${friendlyMessage(kind)} (HTTP ${response.statusCode} at $label)',
        kind: kind,
        hop: 'GET $label',
        cause: 'status=${response.statusCode}',
      );
    }
    _report(ServiceHealthOutcome.success);
    return response.body;
  }

  Map<String, String> _headers() => {
    'Accept': 'application/json',
    'Authorization': 'Bearer ${session.accessToken}',
  };

  Future<UserProfile> getUserProfile() async {
    try {
      return UserProfile.fromJson(
        await _get(Uri.parse('${AppConfig.authBase}/user')) as Map<String, dynamic>,
      );
    } on AuthException {
      rethrow;
    } catch (_) {
      _report(ServiceHealthOutcome.parseError);
      rethrow;
    }
  }

  Future<List<Enrollment>> getEnrollments() async {
    try {
      final raw = await _get(Uri.parse('${AppConfig.apiBase}/v1/matriculas')) as List;
      final items = raw.map((e) => Enrollment.fromJson(e as Map<String, dynamic>)).toList();
      if (items.isEmpty) _report(ServiceHealthOutcome.expectedEmpty);
      return items;
    } on AuthException {
      rethrow;
    } catch (_) {
      _report(ServiceHealthOutcome.parseError);
      rethrow;
    }
  }

  Future<List<RestGradeRecord>> getGrades(int studentId) async {
    try {
      final raw =
          await _get(Uri.parse('${AppConfig.apiBase}/v1/notas/$studentId'))
              as List;
      final items = raw
          .map((e) => RestGradeRecord.fromJson(e as Map<String, dynamic>))
          .toList();
      if (items.isEmpty) _report(ServiceHealthOutcome.expectedEmpty);
      return items;
    } on AuthException {
      rethrow;
    } catch (_) {
      _report(ServiceHealthOutcome.parseError);
      rethrow;
    }
  }

  Future<List<ScheduleDay>> getSchedule(int studentId) async {
    try {
      final raw = await _get(
        Uri.parse('${AppConfig.apiBase}/v1/horarios/$studentId'),
      ) as List;
      final items = raw.map((e) => ScheduleDay.fromJson(e as Map<String, dynamic>)).toList();
      if (items.isEmpty) _report(ServiceHealthOutcome.expectedEmpty);
      return items;
    } on AuthException {
      rethrow;
    } catch (_) {
      _report(ServiceHealthOutcome.parseError);
      rethrow;
    }
  }
}

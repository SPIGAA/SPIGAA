import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:spigaa/core/config.dart';
import 'package:spigaa/data/auth_failures.dart';
import 'package:spigaa/data/health/service_health.dart';
import 'package:spigaa/data/logging.dart';

/// Tracks observed REST/SIGAA outcomes and manually probes backend health.
///
/// Observations come from real requests (no synthetic polling). The actuator
/// probe is throttled and backs off on failures; a failed probe never erases
/// successful real traffic from the other services.
class ServiceHealthController extends ChangeNotifier {
  ServiceHealthController({
    http.Client? client,
    Uri? actuatorUri,
    DateTime Function()? now,
    this.probeTimeout = const Duration(seconds: 5),
    this.freshFor = const Duration(minutes: 5),
    this.failureBackoff = const Duration(seconds: 30),
    this.maxFailureBackoff = const Duration(minutes: 30),
  }) : _client = client ?? http.Client(),
       actuatorUri = actuatorUri ?? Uri.parse('${AppConfig.apiBase}/actuator/health'),
       _now = now ?? DateTime.now,
       _snapshots = {
         for (final service in MonitoredService.values)
           service: ServiceHealthSnapshot(service: service),
       };

  final http.Client _client;
  final Uri actuatorUri;
  final DateTime Function() _now;
  final Duration probeTimeout;
  final Duration freshFor;
  final Duration failureBackoff;
  final Duration maxFailureBackoff;

  final Map<MonitoredService, ServiceHealthSnapshot> _snapshots;
  Future<void>? _probeInFlight;
  DateTime? _actuatorNextAllowedAt;
  bool _disposed = false;

  ServiceHealthSnapshot get restApi => snapshotFor(MonitoredService.restApi);
  ServiceHealthSnapshot get sigaaWeb => snapshotFor(MonitoredService.sigaaWeb);
  ServiceHealthSnapshot get backend => snapshotFor(MonitoredService.backend);

  ServiceHealthSnapshot snapshotFor(MonitoredService service) => _snapshots[service]!;

  /// Whether an actuator probe is currently running.
  bool get probing => _probeInFlight != null;

  /// Next time a non-manual actuator check will be allowed, if one has run.
  DateTime? get actuatorNextAllowedAt => _actuatorNextAllowedAt;

  /// Combined availability that lets real traffic outrank an actuator failure.
  ///
  /// Actuator failure alone can lower the summary to degraded, but never
  /// reports the app unavailable while real REST/SIGAA requests succeed.
  ServiceHealthLevel get overallLevel {
    final real = [
      restApi,
      sigaaWeb,
    ].where((snapshot) => snapshot.level != ServiceHealthLevel.unknown).toList(growable: false);
    if (real.isEmpty) {
      return backend.level == ServiceHealthLevel.unknown
          ? ServiceHealthLevel.unknown
          : (backend.level == ServiceHealthLevel.healthy
                ? ServiceHealthLevel.unknown
                : ServiceHealthLevel.degraded);
    }
    final hasHealthy = real.any(
      (snapshot) => snapshot.level == ServiceHealthLevel.healthy,
    );
    final hasUnavailable = real.any(
      (snapshot) => snapshot.level == ServiceHealthLevel.unavailable,
    );
    final hasDegraded = real.any(
      (snapshot) => snapshot.level == ServiceHealthLevel.degraded,
    );
    if (hasUnavailable && !hasHealthy) return ServiceHealthLevel.unavailable;
    if (hasUnavailable || hasDegraded) return ServiceHealthLevel.degraded;
    if (backend.level == ServiceHealthLevel.unavailable ||
        backend.level == ServiceHealthLevel.degraded) {
      return ServiceHealthLevel.degraded;
    }
    return ServiceHealthLevel.healthy;
  }

  /// Records the outcome of a real request or probe.
  void record(ServiceHealthObservation observation) {
    if (_disposed) return;
    _apply(observation.service, observation.outcome);
    notifyListeners();
  }

  void _apply(
    MonitoredService service,
    ServiceHealthOutcome outcome, {
    DateTime? at,
    Duration? latency,
  }) {
    final checkedAt = at ?? _now();
    final current = _snapshots[service]!;
    final healthy = isHealthyOutcome(outcome);
    _snapshots[service] = ServiceHealthSnapshot(
      service: service,
      level: healthLevelForOutcome(outcome),
      lastOutcome: outcome,
      lastCheckedAt: checkedAt,
      lastSuccessAt: healthy ? checkedAt : current.lastSuccessAt,
      consecutiveFailures: healthy ? 0 : current.consecutiveFailures + 1,
      lastLatency: latency ?? current.lastLatency,
    );
  }

  /// Resets availability learned from account-scoped traffic.
  ///
  /// Called on session transitions so an old account's last outcome does not
  /// stand in for the new session. Backend probe state is kept.
  void resetTraffic() {
    if (_disposed) return;
    var changed = false;
    for (final service in const [
      MonitoredService.restApi,
      MonitoredService.sigaaWeb,
    ]) {
      final current = _snapshots[service]!;
      if (current.level != ServiceHealthLevel.unknown || current.lastOutcome != null) {
        _snapshots[service] = ServiceHealthSnapshot(service: service);
        changed = true;
      }
    }
    if (changed) notifyListeners();
  }

  /// Queries `GET /actuator/health` with a bounded timeout.
  ///
  /// Non-manual calls are throttled: successes wait [freshFor]; failures use
  /// exponential backoff bounded by [maxFailureBackoff]. A manual user action
  /// bypasses the interval but still shares one in-flight probe.
  Future<void> checkActuator({bool manual = false}) {
    if (_disposed) return Future<void>.value();
    final inFlight = _probeInFlight;
    if (inFlight != null) return inFlight;
    final now = _now();
    final nextAllowed = _actuatorNextAllowedAt;
    if (!manual && nextAllowed != null && now.isBefore(nextAllowed)) {
      return Future<void>.value();
    }

    late final Future<void> tracked;
    tracked = _runActuatorProbe().whenComplete(() {
      if (identical(_probeInFlight, tracked)) _probeInFlight = null;
      if (!_disposed) notifyListeners();
    });
    _probeInFlight = tracked;
    notifyListeners();
    return tracked;
  }

  Future<void> _runActuatorProbe() async {
    final stopwatch = Stopwatch()..start();
    ServiceHealthOutcome outcome;
    try {
      final response = await _client
          .get(actuatorUri, headers: const {'Accept': 'application/json'})
          .timeout(probeTimeout);
      outcome = _classifyActuatorResponse(response);
    } catch (error) {
      outcome = _classifyTransportFailure(error);
    }
    stopwatch.stop();
    if (_disposed) return;

    final finishedAt = _now();
    _apply(
      MonitoredService.backend,
      outcome,
      at: finishedAt,
      latency: stopwatch.elapsed,
    );
    if (isHealthyOutcome(outcome)) {
      _actuatorNextAllowedAt = finishedAt.add(freshFor);
    } else {
      final failures = _snapshots[MonitoredService.backend]!.consecutiveFailures;
      var wait = failureBackoff;
      for (var i = 1; i < failures && wait < maxFailureBackoff; i++) {
        wait *= 2;
      }
      if (wait > maxFailureBackoff) wait = maxFailureBackoff;
      _actuatorNextAllowedAt = finishedAt.add(wait);
    }
    appLog(
      'health: backend probe ${outcome.name} '
      '(${stopwatch.elapsedMilliseconds} ms)',
    );
  }

  ServiceHealthOutcome _classifyActuatorResponse(http.Response response) {
    final status = response.statusCode;
    if (status == 401) return ServiceHealthOutcome.authentication;
    if (status == 403) return ServiceHealthOutcome.authorization;
    if (status >= 500) return ServiceHealthOutcome.serverError;
    if (status != 200) {
      return status >= 400 ? ServiceHealthOutcome.clientError : ServiceHealthOutcome.unknown;
    }

    final Object? decoded;
    try {
      decoded = jsonDecode(response.body);
    } catch (_) {
      return ServiceHealthOutcome.parseError;
    }
    if (decoded is! Map) return ServiceHealthOutcome.parseError;
    final rawStatus = decoded['status'];
    if (rawStatus is! String) return ServiceHealthOutcome.parseError;
    return switch (rawStatus.toLowerCase()) {
      'up' => ServiceHealthOutcome.success,
      'down' || 'out_of_service' => ServiceHealthOutcome.serviceDown,
      _ => ServiceHealthOutcome.unknown,
    };
  }

  ServiceHealthOutcome _classifyTransportFailure(Object error) {
    if (error is AuthException) {
      return serviceOutcomeForAuthFailure(error.kind);
    }
    return serviceOutcomeForAuthFailure(classifyTransport(error));
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

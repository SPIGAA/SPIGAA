/// Service availability models shared by REST, SIGAA and health probes.
///
/// Pure Dart (no Flutter imports) so clients, controllers, and tests can use
/// the same taxonomy. Availability is independent from grade completeness and
/// never carries academic payloads.
library;

import 'package:spigaa/data/auth_failures.dart';

/// A service whose availability SPIGAA reports on.
enum MonitoredService {
  /// Authenticated Meu IFSC REST API (`sigaaws.ifsc.edu.br`).
  restApi,

  /// SIGAA classic Web pages fetched through the linked session.
  sigaaWeb,

  /// Backend actuator endpoint (`GET /actuator/health`).
  backend,
}

/// User-visible availability level.
enum ServiceHealthLevel { unknown, healthy, degraded, unavailable }

/// Normalized outcome of a real request or health probe.
///
/// The categories stay distinct so a session expiry, an authorization failure,
/// a transport outage, a parsing mismatch, and an empty-but-valid response are
/// not collapsed into a generic "error".
enum ServiceHealthOutcome {
  success,
  expectedEmpty,
  authentication,
  authorization,
  timeout,
  connection,
  serverError,
  parseError,
  validation,
  clientError,
  serviceDown,
  unknown,
}

bool isHealthyOutcome(ServiceHealthOutcome outcome) =>
    outcome == ServiceHealthOutcome.success || outcome == ServiceHealthOutcome.expectedEmpty;

/// Maps an observation outcome to a health level.
///
/// Auth/session problems and response/validation mismatches mean the service
/// answered but the app could not use it ([ServiceHealthLevel.degraded]).
/// Transport failures and server errors mean the service is unavailable.
ServiceHealthLevel healthLevelForOutcome(ServiceHealthOutcome outcome) {
  return switch (outcome) {
    ServiceHealthOutcome.success ||
    ServiceHealthOutcome.expectedEmpty => ServiceHealthLevel.healthy,
    ServiceHealthOutcome.timeout ||
    ServiceHealthOutcome.connection ||
    ServiceHealthOutcome.serverError ||
    ServiceHealthOutcome.serviceDown => ServiceHealthLevel.unavailable,
    ServiceHealthOutcome.authentication ||
    ServiceHealthOutcome.authorization ||
    ServiceHealthOutcome.parseError ||
    ServiceHealthOutcome.validation ||
    ServiceHealthOutcome.clientError ||
    ServiceHealthOutcome.unknown => ServiceHealthLevel.degraded,
  };
}

/// Maps the existing auth/transport failure enum into health observations.
ServiceHealthOutcome serviceOutcomeForAuthFailure(AuthFailure failure) {
  return switch (failure) {
    AuthFailure.timeout => ServiceHealthOutcome.timeout,
    AuthFailure.network ||
    AuthFailure.unreachable ||
    AuthFailure.tls => ServiceHealthOutcome.connection,
    AuthFailure.server => ServiceHealthOutcome.serverError,
    AuthFailure.badCredentials ||
    AuthFailure.session ||
    AuthFailure.oauth ||
    AuthFailure.sessionExpired => ServiceHealthOutcome.authentication,
    AuthFailure.api => ServiceHealthOutcome.clientError,
    AuthFailure.unknown => ServiceHealthOutcome.unknown,
  };
}

/// Immutable health state for one service.
class ServiceHealthSnapshot {
  const ServiceHealthSnapshot({
    required this.service,
    this.level = ServiceHealthLevel.unknown,
    this.lastOutcome,
    this.lastCheckedAt,
    this.lastSuccessAt,
    this.consecutiveFailures = 0,
    this.lastLatency,
  });

  final MonitoredService service;
  final ServiceHealthLevel level;
  final ServiceHealthOutcome? lastOutcome;
  final DateTime? lastCheckedAt;
  final DateTime? lastSuccessAt;
  final int consecutiveFailures;
  final Duration? lastLatency;

  ServiceHealthSnapshot copyWith({
    ServiceHealthLevel? level,
    ServiceHealthOutcome? lastOutcome,
    DateTime? lastCheckedAt,
    DateTime? lastSuccessAt,
    int? consecutiveFailures,
    Duration? lastLatency,
  }) {
    return ServiceHealthSnapshot(
      service: service,
      level: level ?? this.level,
      lastOutcome: lastOutcome ?? this.lastOutcome,
      lastCheckedAt: lastCheckedAt ?? this.lastCheckedAt,
      lastSuccessAt: lastSuccessAt ?? this.lastSuccessAt,
      consecutiveFailures: consecutiveFailures ?? this.consecutiveFailures,
      lastLatency: lastLatency ?? this.lastLatency,
    );
  }
}

/// One observed request or probe outcome.
class ServiceHealthObservation {
  const ServiceHealthObservation(this.service, this.outcome);

  final MonitoredService service;
  final ServiceHealthOutcome outcome;
}

/// Callback used by request clients to report outcomes without owning state.
typedef ServiceHealthObserver = void Function(ServiceHealthObservation observation);

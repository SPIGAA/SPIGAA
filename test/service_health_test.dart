// Offline coverage for service availability: outcome taxonomy, actuator
// throttling/backoff, real request observers and session-reset behavior.

import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:spigaa/core/config.dart';
import 'package:spigaa/core/models/classic.dart';
import 'package:spigaa/data/classic/classic.dart';
import 'package:spigaa/data/services.dart';
import 'package:spigaa/state/service_health_controller.dart';

import 'classic_fixtures.dart';

void main() {
  group('health outcome taxonomy', () {
    test('keeps success and expected-empty healthy', () {
      expect(
        healthLevelForOutcome(ServiceHealthOutcome.success),
        ServiceHealthLevel.healthy,
      );
      expect(
        healthLevelForOutcome(ServiceHealthOutcome.expectedEmpty),
        ServiceHealthLevel.healthy,
      );
    });

    test('transport and server failures make the service unavailable', () {
      for (final outcome in [
        ServiceHealthOutcome.timeout,
        ServiceHealthOutcome.connection,
        ServiceHealthOutcome.serverError,
        ServiceHealthOutcome.serviceDown,
      ]) {
        expect(
          healthLevelForOutcome(outcome),
          ServiceHealthLevel.unavailable,
          reason: outcome.name,
        );
      }
    });

    test('auth, parsing, validation and client errors degrade only', () {
      for (final outcome in [
        ServiceHealthOutcome.authentication,
        ServiceHealthOutcome.authorization,
        ServiceHealthOutcome.parseError,
        ServiceHealthOutcome.validation,
        ServiceHealthOutcome.clientError,
        ServiceHealthOutcome.unknown,
      ]) {
        expect(
          healthLevelForOutcome(outcome),
          ServiceHealthLevel.degraded,
          reason: outcome.name,
        );
      }
    });

    test('classifies existing auth failure kinds distinctly', () {
      expect(
        serviceOutcomeForAuthFailure(AuthFailure.timeout),
        ServiceHealthOutcome.timeout,
      );
      expect(
        serviceOutcomeForAuthFailure(AuthFailure.unreachable),
        ServiceHealthOutcome.connection,
      );
      expect(
        serviceOutcomeForAuthFailure(AuthFailure.tls),
        ServiceHealthOutcome.connection,
      );
      expect(
        serviceOutcomeForAuthFailure(AuthFailure.server),
        ServiceHealthOutcome.serverError,
      );
      expect(
        serviceOutcomeForAuthFailure(AuthFailure.sessionExpired),
        ServiceHealthOutcome.authentication,
      );
      expect(
        serviceOutcomeForAuthFailure(AuthFailure.api),
        ServiceHealthOutcome.clientError,
      );
    });
  });

  group('ServiceHealthController observations', () {
    test('tracks last outcome, timestamps, latency and failure counts', () {
      var now = DateTime.utc(2026, 1, 1, 12);
      final controller = ServiceHealthController(
        now: () => now,
        client: MockClient((_) async => http.Response('{}', 200)),
      );
      addTearDown(controller.dispose);

      var notifications = 0;
      controller.addListener(() => notifications++);

      controller.record(
        const ServiceHealthObservation(
          MonitoredService.restApi,
          ServiceHealthOutcome.success,
        ),
      );
      expect(controller.restApi.level, ServiceHealthLevel.healthy);
      expect(controller.restApi.lastOutcome, ServiceHealthOutcome.success);
      expect(controller.restApi.lastCheckedAt, now);
      expect(controller.restApi.lastSuccessAt, now);
      expect(controller.restApi.consecutiveFailures, 0);

      now = now.add(const Duration(seconds: 10));
      controller.record(
        const ServiceHealthObservation(
          MonitoredService.restApi,
          ServiceHealthOutcome.serverError,
        ),
      );
      expect(controller.restApi.level, ServiceHealthLevel.unavailable);
      expect(controller.restApi.lastOutcome, ServiceHealthOutcome.serverError);
      expect(controller.restApi.lastCheckedAt, now);
      expect(controller.restApi.lastSuccessAt, DateTime.utc(2026, 1, 1, 12));
      expect(controller.restApi.consecutiveFailures, 1);
      expect(notifications, 2);
    });

    test('expected-empty responses keep a service healthy', () {
      final controller = ServiceHealthController(
        client: MockClient((_) async => http.Response('{}', 200)),
      );
      addTearDown(controller.dispose);

      controller.record(
        const ServiceHealthObservation(
          MonitoredService.sigaaWeb,
          ServiceHealthOutcome.expectedEmpty,
        ),
      );
      expect(controller.sigaaWeb.level, ServiceHealthLevel.healthy);
      expect(controller.sigaaWeb.lastOutcome, ServiceHealthOutcome.expectedEmpty);
    });

    test('resetTraffic clears account-scoped services but keeps backend', () async {
      final controller = ServiceHealthController(
        now: () => DateTime.utc(2026, 1, 1),
        client: MockClient(
          (_) async => http.Response(jsonEncode({'status': 'UP'}), 200),
        ),
      );
      addTearDown(controller.dispose);

      controller.record(
        const ServiceHealthObservation(
          MonitoredService.restApi,
          ServiceHealthOutcome.success,
        ),
      );
      controller.record(
        const ServiceHealthObservation(
          MonitoredService.sigaaWeb,
          ServiceHealthOutcome.authentication,
        ),
      );
      await controller.checkActuator(manual: true);
      expect(controller.backend.level, ServiceHealthLevel.healthy);

      controller.resetTraffic();
      expect(controller.restApi.level, ServiceHealthLevel.unknown);
      expect(controller.restApi.lastOutcome, isNull);
      expect(controller.sigaaWeb.level, ServiceHealthLevel.unknown);
      expect(controller.backend.level, ServiceHealthLevel.healthy);
    });

    test('ignores observations after dispose', () {
      final controller = ServiceHealthController();
      controller.dispose();

      controller.record(
        const ServiceHealthObservation(
          MonitoredService.restApi,
          ServiceHealthOutcome.success,
        ),
      );
      expect(controller.restApi.level, ServiceHealthLevel.unknown);
    });
  });

  group('actuator probe', () {
    test('UP is healthy and non-manual repeats are throttled', () async {
      var now = DateTime.utc(2026, 1, 1, 12);
      var requests = 0;
      final controller = ServiceHealthController(
        now: () => now,
        freshFor: const Duration(minutes: 5),
        client: MockClient((request) async {
          requests++;
          expect(request.url, Uri.parse('${AppConfig.apiBase}/actuator/health'));
          return http.Response(jsonEncode({'status': 'UP'}), 200);
        }),
      );
      addTearDown(controller.dispose);

      await controller.checkActuator();
      expect(requests, 1);
      expect(controller.backend.level, ServiceHealthLevel.healthy);
      expect(controller.backend.lastOutcome, ServiceHealthOutcome.success);
      expect(controller.backend.lastCheckedAt, now);
      expect(controller.actuatorNextAllowedAt, now.add(const Duration(minutes: 5)));

      now = now.add(const Duration(minutes: 4));
      await controller.checkActuator();
      expect(requests, 1);

      now = now.add(const Duration(minutes: 1));
      await controller.checkActuator();
      expect(requests, 2);
    });

    test('failures back off exponentially up to the cap', () async {
      var now = DateTime.utc(2026, 1, 1, 12);
      var requests = 0;
      final controller = ServiceHealthController(
        now: () => now,
        failureBackoff: const Duration(seconds: 30),
        maxFailureBackoff: const Duration(seconds: 100),
        client: MockClient((_) async {
          requests++;
          return http.Response('boom', 503);
        }),
      );
      addTearDown(controller.dispose);

      await controller.checkActuator();
      expect(requests, 1);
      expect(controller.backend.level, ServiceHealthLevel.unavailable);
      expect(controller.backend.consecutiveFailures, 1);
      expect(controller.actuatorNextAllowedAt, now.add(const Duration(seconds: 30)));

      now = now.add(const Duration(seconds: 29));
      await controller.checkActuator();
      expect(requests, 1);

      now = now.add(const Duration(seconds: 1));
      await controller.checkActuator();
      expect(requests, 2);
      expect(controller.backend.consecutiveFailures, 2);
      expect(controller.actuatorNextAllowedAt, now.add(const Duration(seconds: 60)));

      now = now.add(const Duration(seconds: 60));
      await controller.checkActuator();
      expect(requests, 3);
      expect(controller.backend.consecutiveFailures, 3);
      // 30s * 4 exceeds the 100s cap.
      expect(controller.actuatorNextAllowedAt, now.add(const Duration(seconds: 100)));
    });

    test('single-flight shares one request and notifies state', () async {
      final response = Completer<http.Response>();
      var requests = 0;
      final controller = ServiceHealthController(
        client: MockClient((_) {
          requests++;
          return response.future;
        }),
      );
      addTearDown(controller.dispose);

      final first = controller.checkActuator(manual: true);
      final second = controller.checkActuator(manual: true);
      expect(identical(first, second), isTrue);
      expect(controller.probing, isTrue);

      response.complete(http.Response(jsonEncode({'status': 'UP'}), 200));
      await Future.wait([first, second]);
      expect(controller.probing, isFalse);
      expect(requests, 1);
      expect(controller.backend.level, ServiceHealthLevel.healthy);
    });

    test('distinguishes auth, authorization, parsing, down and transport', () async {
      Future<ServiceHealthSnapshot> probeWith(
        Future<http.Response> Function(http.Request request) handler,
      ) async {
        final controller = ServiceHealthController(client: MockClient(handler));
        addTearDown(controller.dispose);
        await controller.checkActuator(manual: true);
        return controller.backend;
      }

      expect(
        (await probeWith((_) async => http.Response('', 401))).lastOutcome,
        ServiceHealthOutcome.authentication,
      );
      expect(
        (await probeWith((_) async => http.Response('', 403))).lastOutcome,
        ServiceHealthOutcome.authorization,
      );
      expect(
        (await probeWith((_) async => http.Response('not json', 200))).lastOutcome,
        ServiceHealthOutcome.parseError,
      );
      expect(
        (await probeWith(
          (_) async => http.Response(jsonEncode({'status': 'OUT_OF_SERVICE'}), 200),
        )).lastOutcome,
        ServiceHealthOutcome.serviceDown,
      );
      expect(
        (await probeWith(
          (_) async => throw TimeoutException('probe timed out'),
        )).lastOutcome,
        ServiceHealthOutcome.timeout,
      );
      expect(
        (await probeWith(
          (_) async => throw http.ClientException('Connection refused'),
        )).lastOutcome,
        ServiceHealthOutcome.connection,
      );
    });

    test('backend failure never makes the app unavailable while real traffic succeeds', () async {
      final controller = ServiceHealthController(
        client: MockClient((_) async => http.Response('boom', 503)),
      );
      addTearDown(controller.dispose);

      controller.record(
        const ServiceHealthObservation(
          MonitoredService.restApi,
          ServiceHealthOutcome.success,
        ),
      );
      controller.record(
        const ServiceHealthObservation(
          MonitoredService.sigaaWeb,
          ServiceHealthOutcome.expectedEmpty,
        ),
      );
      await controller.checkActuator(manual: true);

      expect(controller.backend.level, ServiceHealthLevel.unavailable);
      expect(controller.overallLevel, ServiceHealthLevel.degraded);
      expect(controller.overallLevel, isNot(ServiceHealthLevel.unavailable));
    });

    test(
      'overall stays unknown without observations and degrades only for a failed probe',
      () async {
        var status = 503;
        final controller = ServiceHealthController(
          client: MockClient((_) async => http.Response('{}', status)),
        );
        addTearDown(controller.dispose);

        expect(controller.overallLevel, ServiceHealthLevel.unknown);
        await controller.checkActuator(manual: true);
        expect(controller.overallLevel, ServiceHealthLevel.degraded);

        status = 200;
        final healthy = ServiceHealthController(
          client: MockClient(
            (_) async => http.Response(jsonEncode({'status': 'UP'}), 200),
          ),
        );
        addTearDown(healthy.dispose);
        await healthy.checkActuator(manual: true);
        expect(healthy.overallLevel, ServiceHealthLevel.unknown);
      },
    );
  });

  group('REST request observations', () {
    ApiClient apiWith(
      http.Client client,
      ServiceHealthObserver observer,
    ) {
      return ApiClient(
        auth: AuthService(client: client),
        session: Session(
          accessToken: 't',
          refreshToken: 'r',
          expiresAt: DateTime.now(),
        ),
        client: client,
        healthObserver: observer,
      );
    }

    test('records successful requests and expected-empty lists', () async {
      final outcomes = <ServiceHealthOutcome>[];
      final client = MockClient((request) async {
        if (request.url.path == '/user') {
          return http.Response(
            '{"usuario":"u","nome":"N","sobrenome":"S","email":"e"}',
            200,
          );
        }
        return http.Response('[]', 200);
      });
      final api = apiWith(
        client,
        (o) => outcomes.add(o.outcome),
      );

      await api.getUserProfile();
      await api.getEnrollments();
      await api.getSchedule(1);

      expect(outcomes, [
        ServiceHealthOutcome.success,
        ServiceHealthOutcome.success,
        ServiceHealthOutcome.expectedEmpty,
        ServiceHealthOutcome.success,
        ServiceHealthOutcome.expectedEmpty,
      ]);
    });

    test('separates 401, 403, 5xx, timeout and connection failures', () async {
      Future<List<ServiceHealthOutcome>> outcomesFor(
        http.Client client,
      ) async {
        final outcomes = <ServiceHealthOutcome>[];
        final api = apiWith(client, (o) => outcomes.add(o.outcome));
        await expectLater(api.getEnrollments(), throwsA(isA<AuthException>()));
        return outcomes;
      }

      expect(
        await outcomesFor(MockClient((_) async => http.Response('', 401))),
        [ServiceHealthOutcome.authentication],
      );
      expect(
        await outcomesFor(MockClient((_) async => http.Response('', 403))),
        [ServiceHealthOutcome.authorization],
      );
      expect(
        await outcomesFor(MockClient((_) async => http.Response('', 500))),
        [ServiceHealthOutcome.serverError],
      );
      expect(
        await outcomesFor(
          MockClient((_) async => throw TimeoutException('slow')),
        ),
        [ServiceHealthOutcome.timeout],
      );
      expect(
        await outcomesFor(
          MockClient(
            (_) async => throw http.ClientException('Connection refused'),
          ),
        ),
        [ServiceHealthOutcome.connection],
      );
    });

    test('JSON and model mismatches are parse errors, not transport errors', () async {
      final jsonOutcomes = <ServiceHealthOutcome>[];
      final invalidJson = apiWith(
        MockClient((_) async => http.Response('not json', 200)),
        (o) => jsonOutcomes.add(o.outcome),
      );
      await expectLater(
        invalidJson.getEnrollments(),
        throwsA(isA<AuthException>()),
      );
      expect(
        jsonOutcomes.last,
        ServiceHealthOutcome.parseError,
      );

      final modelOutcomes = <ServiceHealthOutcome>[];
      final invalidModel = apiWith(
        MockClient((_) async => http.Response('[42]', 200)),
        (o) => modelOutcomes.add(o.outcome),
      );
      await expectLater(
        invalidModel.getEnrollments(),
        throwsA(isA<TypeError>()),
      );
      expect(modelOutcomes.last, ServiceHealthOutcome.parseError);
    });
  });

  group('SIGAA request observations', () {
    test('reports success, expected-empty, parse and session outcomes', () async {
      final outcomes = <ServiceHealthOutcome>[];
      final fake = FakeClassicSource();
      final api = ClassicApi(
        fake,
        healthObserver: (o) => outcomes.add(o.outcome),
      );

      fake.onGet(ClassicApi.portalPath, fixture('portal.html'));
      await api.courseSections();
      expect(outcomes.last, ServiceHealthOutcome.success);

      final emptyDoc = parseDocument('<div class="menuTurma"></div>');
      expect(await api.tasks(emptyDoc), isEmpty);
      expect(outcomes.last, ServiceHealthOutcome.expectedEmpty);

      final detailPath = '${ClassicApi.portalNewsDetailPath}?id=1&ajaxRequest=true';
      fake.onGet(detailPath, '<html><body>not a detail page</body></html>');
      await expectLater(
        api.portalNewsDetail(
          const PortalNews(id: '1', title: 'title', description: 'desc'),
        ),
        throwsA(isA<ClassicFormatException>()),
      );
      expect(outcomes.last, ServiceHealthOutcome.parseError);

      final expiredOutcomes = <ServiceHealthOutcome>[];
      final expiredFake = FakeClassicSource()
        ..onGet(
          ClassicApi.portalPath,
          '<html><body>Sessão expirada. <a href="expirada.jsp">entrar</a></body></html>',
        );
      final expiredApi = ClassicApi(
        expiredFake,
        healthObserver: (o) => expiredOutcomes.add(o.outcome),
      );
      await expectLater(
        expiredApi.courseSections(),
        throwsA(isA<ClassicNeedsRelinkException>()),
      );
      expect(expiredOutcomes.last, ServiceHealthOutcome.authentication);
    });
  });
}

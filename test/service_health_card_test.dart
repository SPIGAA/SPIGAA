import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';

import 'package:spigaa/data/services.dart';
import 'package:spigaa/features/profile/service_health_card.dart';
import 'package:spigaa/state/app_state.dart';
import 'package:spigaa/state/service_health_controller.dart';

import 'localized_app.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('shows observed service states and probes backend on request', (
    tester,
  ) async {
    var requests = 0;
    final client = MockClient((_) async {
      requests++;
      return http.Response(jsonEncode({'status': 'DOWN'}), 200);
    });
    final controller = ServiceHealthController(client: client);
    final state = AppState(
      client: client,
      serviceHealthOverride: controller,
    );
    addTearDown(state.dispose);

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

    await pumpLocalized(
      tester,
      Scaffold(body: ServiceHealthCard(state: state)),
    );

    expect(find.text('Status dos serviços'), findsOneWidget);
    expect(find.text('Com instabilidade'), findsNWidgets(2));
    expect(find.text('Sessão expirada (401)'), findsOneWidget);
    expect(find.text('Não verificado'), findsOneWidget);
    expect(requests, 0);

    await tester.tap(find.text('Verificar servidor'));
    await tester.pumpAndSettle();

    expect(requests, 1);
    expect(find.text('Serviço fora do ar'), findsOneWidget);
    expect(find.textContaining('Última verificação:'), findsNWidgets(3));
  });
}

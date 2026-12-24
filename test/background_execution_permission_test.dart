// Android battery-optimization exemption bridge: method-channel mapping,
// explicit opt-in request, system-state reflection, and best-effort failures.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:spigaa/features/profile/classic_card.dart';
import 'package:spigaa/integration/classic/background_execution_permission.dart';

import 'localized_app.dart';

class _FakeClient implements BackgroundExecutionPermissionClient {
  _FakeClient({this.exempt = false, this.requestResult = true});

  bool? exempt;
  bool requestResult;
  int statusCalls = 0;
  int requestCalls = 0;

  @override
  Future<bool?> isIgnoringBatteryOptimizations() async {
    statusCalls++;
    return exempt;
  }

  @override
  Future<bool> requestIgnoreBatteryOptimizations() async {
    requestCalls++;
    if (requestResult) exempt = true;
    return requestResult;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('maps the native battery-optimization operations', () async {
    final calls = <MethodCall>[];
    const channel = MethodChannel(backgroundExecutionChannelName);
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return switch (call.method) {
        'isIgnoringBatteryOptimizations' => true,
        'requestIgnoreBatteryOptimizations' => true,
        _ => null,
      };
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    const client = MethodChannelBackgroundExecutionPermissionClient();
    expect(await client.isIgnoringBatteryOptimizations(), isTrue);
    expect(await client.requestIgnoreBatteryOptimizations(), isTrue);
    expect(
      calls.map((call) => call.method),
      ['isIgnoringBatteryOptimizations', 'requestIgnoreBatteryOptimizations'],
    );
  });

  test('a missing platform bridge is unknown and never throws', () async {
    const client = MethodChannelBackgroundExecutionPermissionClient();
    expect(await client.isIgnoringBatteryOptimizations(), isNull);
    expect(await client.requestIgnoreBatteryOptimizations(), isFalse);
  });

  test('other platforms never touch the bridge', () async {
    final client = _FakeClient();

    expect(
      await isBackgroundExecutionAllowed(
        client: client,
        platform: TargetPlatform.iOS,
      ),
      isNull,
    );
    expect(
      await requestBackgroundExecutionPermission(
        client: client,
        platform: TargetPlatform.iOS,
      ),
      isFalse,
    );
    expect(client.statusCalls, 0);
    expect(client.requestCalls, 0);
  });

  test('a declined opt-in request is reported without throwing', () async {
    final client = _FakeClient(requestResult: false);

    expect(
      await requestBackgroundExecutionPermission(
        client: client,
        platform: TargetPlatform.android,
      ),
      isFalse,
    );
    expect(client.requestCalls, 1);
  });

  testWidgets('notice reflects the current system state and is opt-in', (
    tester,
  ) async {
    final client = _FakeClient(exempt: false);
    await pumpLocalized(
      tester,
      Scaffold(
        body: BackgroundExecutionNotice(
          client: client,
          platform: TargetPlatform.android,
        ),
      ),
    );

    expect(find.text('A sincronização em segundo plano pode atrasar'), findsOneWidget);
    expect(find.textContaining('é opcional'), findsOneWidget);
    expect(find.textContaining('funcionando se você recusar'), findsOneWidget);
    expect(client.requestCalls, 0, reason: 'showing the setting must not prompt');
    expect(client.statusCalls, 1);

    await tester.tap(find.text('Permitir atividade em segundo plano'));
    await tester.pumpAndSettle();
    expect(client.requestCalls, 1);
    expect(client.statusCalls, 2);
    expect(find.text('Atividade em segundo plano permitida'), findsOneWidget);
    expect(find.text('Permitir atividade em segundo plano'), findsNothing);
  });

  testWidgets('declining leaves the limited state visible without error', (
    tester,
  ) async {
    final client = _FakeClient(exempt: false, requestResult: false);
    await pumpLocalized(
      tester,
      Scaffold(
        body: BackgroundExecutionNotice(
          client: client,
          platform: TargetPlatform.android,
        ),
      ),
    );

    await tester.tap(find.text('Permitir atividade em segundo plano'));
    await tester.pumpAndSettle();
    expect(client.requestCalls, 1);
    expect(client.statusCalls, 2);
    expect(find.text('A sincronização em segundo plano pode atrasar'), findsOneWidget);
    expect(find.text('Permitir atividade em segundo plano'), findsOneWidget);
  });

  testWidgets('already allowed state shows status without an action', (
    tester,
  ) async {
    final client = _FakeClient(exempt: true);
    await pumpLocalized(
      tester,
      Scaffold(
        body: BackgroundExecutionNotice(
          client: client,
          platform: TargetPlatform.android,
        ),
      ),
    );

    expect(find.text('Atividade em segundo plano permitida'), findsOneWidget);
    expect(find.text('Permitir atividade em segundo plano'), findsNothing);
    expect(client.requestCalls, 0);
  });

  testWidgets('unsupported platform and unknown state hide the setting', (
    tester,
  ) async {
    final iosClient = _FakeClient();
    await pumpLocalized(
      tester,
      Scaffold(
        body: BackgroundExecutionNotice(
          client: iosClient,
          platform: TargetPlatform.iOS,
        ),
      ),
    );
    expect(find.text('A sincronização em segundo plano pode atrasar'), findsNothing);
    expect(find.text('Atividade em segundo plano permitida'), findsNothing);
    expect(iosClient.statusCalls, 0);
    expect(iosClient.requestCalls, 0);

    final unknownClient = _FakeClient(exempt: null);
    await pumpLocalized(
      tester,
      Scaffold(
        body: BackgroundExecutionNotice(
          client: unknownClient,
          platform: TargetPlatform.android,
        ),
      ),
    );
    expect(find.text('A sincronização em segundo plano pode atrasar'), findsNothing);
    expect(find.text('Atividade em segundo plano permitida'), findsNothing);
    expect(unknownClient.requestCalls, 0);
  });
}

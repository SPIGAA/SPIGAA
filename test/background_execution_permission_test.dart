// Android "run in the background at all times" bridge: method-channel mapping,
// one-time battery-optimization prompt, and best-effort failure handling.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:spigaa/integration/classic/background_execution_permission.dart';

class _FakeClient implements BackgroundExecutionPermissionClient {
  _FakeClient({this.exempt = false, this.requestResult = true});

  bool? exempt;
  bool requestResult;
  int requestCalls = 0;

  @override
  Future<bool?> isIgnoringBatteryOptimizations() async => exempt;

  @override
  Future<bool> requestIgnoreBatteryOptimizations() async {
    requestCalls++;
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

  test('prompts once while not exempt, then stays quiet', () async {
    SharedPreferences.setMockInitialValues({});
    final client = _FakeClient();

    expect(
      await promptBackgroundExecutionOnce(
        client: client,
        platform: TargetPlatform.android,
      ),
      isTrue,
    );
    expect(client.requestCalls, 1);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool(backgroundExecutionPromptedKey), isTrue);

    expect(
      await promptBackgroundExecutionOnce(
        client: client,
        platform: TargetPlatform.android,
      ),
      isFalse,
    );
    expect(client.requestCalls, 1);
  });

  test('never prompts when the app is already exempt', () async {
    SharedPreferences.setMockInitialValues({});
    final client = _FakeClient(exempt: true);

    expect(
      await promptBackgroundExecutionOnce(
        client: client,
        platform: TargetPlatform.android,
      ),
      isTrue,
    );
    expect(client.requestCalls, 0);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool(backgroundExecutionPromptedKey), isNull);
  });

  test('unknown platform state is not treated as denied', () async {
    SharedPreferences.setMockInitialValues({});
    final client = _FakeClient(exempt: null);

    expect(
      await promptBackgroundExecutionOnce(
        client: client,
        platform: TargetPlatform.android,
      ),
      isFalse,
    );
    expect(client.requestCalls, 0);
  });

  test('other platforms never touch the bridge', () async {
    SharedPreferences.setMockInitialValues({});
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
    expect(
      await promptBackgroundExecutionOnce(
        client: client,
        platform: TargetPlatform.iOS,
      ),
      isFalse,
    );
    expect(client.requestCalls, 0);
  });

  test('a denied request is reported without throwing', () async {
    SharedPreferences.setMockInitialValues({});
    final client = _FakeClient(requestResult: false);

    expect(
      await promptBackgroundExecutionOnce(
        client: client,
        platform: TargetPlatform.android,
      ),
      isFalse,
    );
    expect(client.requestCalls, 1);
  });
}

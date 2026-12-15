import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:spigaa/data/api_client.dart';
import 'package:spigaa/data/auth_service.dart';
import 'package:spigaa/data/session.dart';
import 'package:spigaa/integration/launcher/today_widget_sync.dart';
import 'package:workmanager/workmanager.dart';

const _sessionKey = 'session_json';
const _nextClassCacheKey = 'next_class_widget_cache';
const _homeWidgetChannel = MethodChannel('home_widget');
const _appGroupChannel = MethodChannel('spigaa/widget_app_group');

String _encodeSession(String access, String refresh, int expiresAtMs) =>
    '$access|$refresh|$expiresAtMs';

ApiClient _mockApiClient(
  Session session,
  Future<http.Response> Function(http.Request request) handler,
) {
  final client = MockClient(handler);
  return ApiClient(
    auth: AuthService(client: client),
    session: session,
    client: client,
  );
}

Map<String, dynamic> _userJson({String name = 'Student Test'}) => {
  'usuario': 'student.test',
  'nome': name,
  'sobrenome': '',
  'email': 'student@example.edu.br',
};

List<Map<String, dynamic>> _enrollmentsJson({int studentId = 42}) => [
  {
    'idDiscente': studentId,
    'matricula': 2026001,
    'curso': 'Computer Science',
    'ano': 2026,
    'periodo': 1,
  },
];

List<Map<String, dynamic>> _scheduleJson() => [
  {
    'dia': 2,
    'diaExtenso': 'Segunda-feira',
    'horariosDisciplinas': [
      {
        'nomeDisciplina': 'Algorithms',
        'ativo': true,
        'local': 'Lab 1',
        'inicio': '08:00',
        'fim': '10:00',
        'ordem': 1,
      },
    ],
  },
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late List<MethodCall> homeWidgetCalls;
  bool failHomeWidgetSave = false;

  setUp(() {
    homeWidgetCalls = <MethodCall>[];
    failHomeWidgetSave = false;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    SharedPreferences.setMockInitialValues({});

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_homeWidgetChannel, (call) async {
          homeWidgetCalls.add(call);
          if (failHomeWidgetSave && call.method == 'saveWidgetData') {
            throw PlatformException(code: 'save_failed', message: 'disk full');
          }
          return true;
        });

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_appGroupChannel, (call) async {
          if (call.method == 'getAppGroupId') return todayWidgetAppGroupId;
          return null;
        });
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_homeWidgetChannel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_appGroupChannel, null);
  });

  test(
    'logout while background request is pending prevents stale session '
    'persistence and widget publication',
    () async {
      final initialRaw = _encodeSession(
        'old_access',
        'old_refresh',
        1700000000000,
      );
      SharedPreferences.setMockInitialValues({_sessionKey: initialRaw});

      var enrollmentsCalled = false;
      var scheduleCalled = false;

      final ok = await runTodayWidgetBackgroundRefresh(
        apiClientFactory: (session) => _mockApiClient(session, (request) async {
          if (request.url.path == '/user') {
            if (request.headers['Authorization'] == 'Bearer old_access') {
              return http.Response('unauthorized', 401);
            }
            // Simulate logout occurring while the request is in flight.
            await clearTodayWidget();
            return http.Response(jsonEncode(_userJson()), 200);
          }
          if (request.url.path == '/oauth/token') {
            return http.Response(
              jsonEncode({
                'access_token': 'new_access',
                'refresh_token': 'new_refresh',
                'expires_in': 3600,
              }),
              200,
            );
          }
          if (request.url.path == '/v1/matriculas') {
            enrollmentsCalled = true;
            return http.Response(jsonEncode(_enrollmentsJson()), 200);
          }
          if (request.url.path.startsWith('/v1/horarios/')) {
            scheduleCalled = true;
            return http.Response(jsonEncode(_scheduleJson()), 200);
          }
          return http.Response('not found', 404);
        }),
      );

      expect(ok, isTrue);
      expect(enrollmentsCalled, isFalse);
      expect(scheduleCalled, isFalse);

      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      expect(prefs.getString(_sessionKey), isNull);

      // clearTodayWidget() published the logged-out prompt; the worker did not
      // overwrite it with User 1's schedule.
      final saveCalls = homeWidgetCalls
          .where((c) => c.method == 'saveWidgetData')
          .toList();
      final lastTodaySave = saveCalls.lastWhere(
        (c) => (c.arguments as Map)['id'] == todayWidgetDataKey,
      );
      final todayPayload =
          jsonDecode((lastTodaySave.arguments as Map)['data'] as String)
              as Map<String, dynamic>;
      expect(todayPayload['classes'], isEmpty);
      expect(todayPayload['message'], isNotEmpty);
    },
  );

  test(
    'logout during final schedule request prevents widget publication',
    () async {
      final initialRaw = _encodeSession(
        'valid_access',
        'valid_refresh',
        1700000000000,
      );
      SharedPreferences.setMockInitialValues({_sessionKey: initialRaw});

      final ok = await runTodayWidgetBackgroundRefresh(
        apiClientFactory: (session) => _mockApiClient(session, (request) async {
          if (request.url.path == '/user') {
            return http.Response(jsonEncode(_userJson()), 200);
          }
          if (request.url.path == '/v1/matriculas') {
            return http.Response(jsonEncode(_enrollmentsJson()), 200);
          }
          if (request.url.path.startsWith('/v1/horarios/')) {
            final prefs = await SharedPreferences.getInstance();
            await prefs.remove(_sessionKey);
            return http.Response(jsonEncode(_scheduleJson()), 200);
          }
          return http.Response('not found', 404);
        }),
      );

      expect(ok, isTrue);
      expect(
        homeWidgetCalls.where((c) => c.method == 'saveWidgetData'),
        isEmpty,
      );
    },
  );

  test(
    'replaced session must not be overwritten by an older worker',
    () async {
      final worker1Raw = _encodeSession(
        'user1_access',
        'user1_refresh',
        1700000000000,
      );
      final user2Raw = _encodeSession(
        'user2_access',
        'user2_refresh',
        1900000000000,
      );
      SharedPreferences.setMockInitialValues({_sessionKey: worker1Raw});

      final ok = await runTodayWidgetBackgroundRefresh(
        apiClientFactory: (session) => _mockApiClient(session, (request) async {
          if (request.url.path == '/user') {
            if (request.headers['Authorization'] == 'Bearer user1_access') {
              return http.Response('unauthorized', 401);
            }
            // Another account logs in while worker 1 is mid-flight.
            final prefs = await SharedPreferences.getInstance();
            await prefs.setString(_sessionKey, user2Raw);
            return http.Response(jsonEncode(_userJson(name: 'User One')), 200);
          }
          if (request.url.path == '/oauth/token') {
            return http.Response(
              jsonEncode({
                'access_token': 'user1_new_access',
                'refresh_token': 'user1_new_refresh',
                'expires_in': 3600,
              }),
              200,
            );
          }
          return http.Response('not found', 404);
        }),
      );

      expect(ok, isTrue);
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      expect(prefs.getString(_sessionKey), user2Raw);
      expect(
        homeWidgetCalls.where((c) => c.method == 'saveWidgetData'),
        isEmpty,
      );
    },
  );

  test(
    'successful token refresh is persisted before empty-enrollment early return',
    () async {
      final initialRaw = _encodeSession(
        'old_access',
        'old_refresh',
        1700000000000,
      );
      SharedPreferences.setMockInitialValues({_sessionKey: initialRaw});

      final ok = await runTodayWidgetBackgroundRefresh(
        apiClientFactory: (session) => _mockApiClient(session, (request) async {
          if (request.url.path == '/user') {
            if (request.headers['Authorization'] == 'Bearer old_access') {
              return http.Response('unauthorized', 401);
            }
            return http.Response(jsonEncode(_userJson()), 200);
          }
          if (request.url.path == '/oauth/token') {
            return http.Response(
              jsonEncode({
                'access_token': 'refreshed_access',
                'refresh_token': 'refreshed_refresh',
                'expires_in': 3600,
              }),
              200,
            );
          }
          if (request.url.path == '/v1/matriculas') {
            return http.Response(jsonEncode([]), 200);
          }
          return http.Response('not found', 404);
        }),
      );

      expect(ok, isTrue);
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      final stored = prefs.getString(_sessionKey);
      expect(stored, isNotNull);
      expect(stored, startsWith('refreshed_access|refreshed_refresh|'));
    },
  );

  test(
    'successful token refresh is persisted even when a subsequent request fails',
    () async {
      final initialRaw = _encodeSession(
        'old_access',
        'old_refresh',
        1700000000000,
      );
      SharedPreferences.setMockInitialValues({_sessionKey: initialRaw});

      final ok = await runTodayWidgetBackgroundRefresh(
        apiClientFactory: (session) => _mockApiClient(session, (request) async {
          if (request.url.path == '/user') {
            if (request.headers['Authorization'] == 'Bearer old_access') {
              return http.Response('unauthorized', 401);
            }
            return http.Response(jsonEncode(_userJson()), 200);
          }
          if (request.url.path == '/oauth/token') {
            return http.Response(
              jsonEncode({
                'access_token': 'refreshed_access',
                'refresh_token': 'refreshed_refresh',
                'expires_in': 3600,
              }),
              200,
            );
          }
          if (request.url.path == '/v1/matriculas') {
            return http.Response('server error', 500);
          }
          return http.Response('not found', 404);
        }),
      );

      expect(ok, isFalse);
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      final stored = prefs.getString(_sessionKey);
      expect(stored, isNotNull);
      expect(stored, startsWith('refreshed_access|refreshed_refresh|'));
    },
  );

  test(
    'widget publication failure is reported to the background worker while '
    'foreground push remains best-effort',
    () async {
      final initialRaw = _encodeSession(
        'valid_access',
        'valid_refresh',
        1700000000000,
      );
      SharedPreferences.setMockInitialValues({_sessionKey: initialRaw});
      failHomeWidgetSave = true;

      // Foreground callers must not throw.
      await expectLater(
        pushTodayWidget(schedule: const [], todayWeekday: 2),
        completes,
      );
      await expectLater(
        pushNextClassWidget(schedule: const [], loggedIn: true),
        completes,
      );

      // Background worker must report failure.
      final ok = await runTodayWidgetBackgroundRefresh(
        apiClientFactory: (session) => _mockApiClient(session, (request) async {
          if (request.url.path == '/user') {
            return http.Response(jsonEncode(_userJson()), 200);
          }
          if (request.url.path == '/v1/matriculas') {
            return http.Response(jsonEncode(_enrollmentsJson()), 200);
          }
          if (request.url.path.startsWith('/v1/horarios/')) {
            return http.Response(jsonEncode(_scheduleJson()), 200);
          }
          return http.Response('not found', 404);
        }),
      );

      expect(ok, isFalse);
      expect(
        homeWidgetCalls.any((c) => c.method == 'saveWidgetData'),
        isTrue,
      );
    },
  );

  test(
    'pushNextClassWidget and markNextClassWidgetOffline use '
    'nextClassWidgetIOSName on iOS',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;

      await pushNextClassWidget(schedule: const [], loggedIn: true);
      await markNextClassWidgetOffline();

      final updateCalls = homeWidgetCalls
          .where((c) => c.method == 'updateWidget')
          .toList();
      expect(updateCalls, hasLength(2));
      for (final call in updateCalls) {
        final args = call.arguments as Map;
        expect(args['ios'], nextClassWidgetIOSName);
        expect(args['ios'], isNot(todayWidgetIOSName));
      }

      // Sanity check cache was marked offline.
      final prefs = await SharedPreferences.getInstance();
      final cached =
          jsonDecode(prefs.getString(_nextClassCacheKey)!)
              as Map<String, dynamic>;
      expect(cached['offline'], isTrue);
    },
  );

  test('a failing background scheduler never escapes as an error', () async {
    // The plugin registers its host platform implementation when the
    // singleton is first created; create it before installing the fake.
    Workmanager();
    final previous = WorkmanagerPlatform.instance;
    final scheduler = _ThrowingWorkmanager();
    WorkmanagerPlatform.instance = scheduler;
    addTearDown(() => WorkmanagerPlatform.instance = previous);

    // No persisted session: the synchronization path cancels the periodic task.
    await expectLater(
      synchronizeTodayWidgetBackgroundRefresh(),
      completes,
    );
    expect(scheduler.cancelCalls, 1);
  });
}

class _ThrowingWorkmanager extends WorkmanagerPlatform {
  int cancelCalls = 0;

  @override
  Future<void> cancelByUniqueName(String uniqueName) async {
    cancelCalls++;
    throw StateError('systemd unit already removed');
  }
}

import 'dart:async';
import 'dart:convert';
import 'dart:ui' show Locale;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:spigaa/app/l10n.dart';
import 'package:spigaa/data/api_client.dart';
import 'package:spigaa/data/auth_service.dart';
import 'package:spigaa/data/session.dart';
import 'package:spigaa/data/session_record_store.dart';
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
  bool failTodayWidgetSave = false;
  bool rejectTodayWidgetSave = false;
  bool rejectNextClassWidgetSave = false;
  bool todaySaveGateUsed = false;
  String? storedTodayWidgetPayload;
  Completer<void>? todaySaveEntered;
  Completer<void>? releaseTodaySave;
  Completer<void>? appGroupLookupEntered;
  Completer<void>? releaseAppGroupLookup;
  bool appGroupGateUsed = false;

  setUp(() {
    homeWidgetCalls = <MethodCall>[];
    failTodayWidgetSave = false;
    rejectTodayWidgetSave = false;
    rejectNextClassWidgetSave = false;
    todaySaveGateUsed = false;
    storedTodayWidgetPayload = null;
    todaySaveEntered = null;
    releaseTodaySave = null;
    appGroupLookupEntered = null;
    releaseAppGroupLookup = null;
    appGroupGateUsed = false;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    SharedPreferences.setMockInitialValues({});

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_homeWidgetChannel, (call) async {
          homeWidgetCalls.add(call);
          final isTodaySave =
              call.method == 'saveWidgetData' &&
              (call.arguments as Map)['id'] == todayWidgetDataKey;
          final isNextClassSave =
              call.method == 'saveWidgetData' &&
              (call.arguments as Map)['id'] == nextClassWidgetDataKey;
          if (failTodayWidgetSave && isTodaySave) {
            throw PlatformException(code: 'save_failed', message: 'disk full');
          }
          if (isTodaySave) {
            final payload = (call.arguments as Map)['data'] as String;
            final snapshot = jsonDecode(payload) as Map<String, dynamic>;
            if (todaySaveEntered != null &&
                !todaySaveGateUsed &&
                snapshot['message'] == '') {
              todaySaveGateUsed = true;
              todaySaveEntered!.complete();
              await releaseTodaySave!.future;
            }
            if (rejectTodayWidgetSave) return false;
            storedTodayWidgetPayload = payload;
          }
          if (isNextClassSave && rejectNextClassWidgetSave) return false;
          return true;
        });

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_appGroupChannel, (call) async {
          if (call.method == 'getAppGroupId') {
            if (appGroupLookupEntered != null && !appGroupGateUsed) {
              appGroupGateUsed = true;
              appGroupLookupEntered!.complete();
              await releaseAppGroupLookup!.future;
            }
            return todayWidgetAppGroupId;
          }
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

  test('logout while background request is pending prevents stale session '
      'persistence and widget publication', () async {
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
    final todayPayload = jsonDecode(
      (lastTodaySave.arguments as Map)['data'] as String,
    ) as Map<String, dynamic>;
    expect(todayPayload['classes'], isEmpty);
    expect(todayPayload['message'], isNotEmpty);
  });

  test('Next Class publisher stops when its widget save is rejected', () async {
    rejectNextClassWidgetSave = true;

    await pushNextClassWidget(schedule: const [], loggedIn: true);

    expect(
      homeWidgetCalls.any(
        (call) =>
            call.method == 'saveWidgetData' &&
            (call.arguments as Map)['id'] == nextClassWidgetDataKey,
      ),
      isTrue,
    );
    expect(
      homeWidgetCalls.where((call) => call.method == 'updateWidget'),
      isEmpty,
    );
  });

  test('Android widget updates use fully qualified provider names', () async {
    SharedPreferences.setMockInitialValues({
      _sessionKey: _encodeSession(
        'valid_access',
        'valid_refresh',
        1900000000000,
      ),
    });

    await pushTodayWidget(schedule: const [], todayWeekday: 1);
    await pushNextClassWidget(schedule: const [], loggedIn: true);
    await markNextClassWidgetOffline();

    final updateCalls = homeWidgetCalls
        .where((call) => call.method == 'updateWidget')
        .toList();
    expect(updateCalls, hasLength(4));
    expect(
      (updateCalls[0].arguments as Map)['qualifiedAndroidName'],
      todayWidgetAndroidName,
    );
    expect(
      (updateCalls[1].arguments as Map)['qualifiedAndroidName'],
      nextClassWidgetAndroidName,
    );
    expect(
      (updateCalls[2].arguments as Map)['qualifiedAndroidName'],
      nextClassWidgetAndroidName,
    );
    expect(
      (updateCalls[3].arguments as Map)['qualifiedAndroidName'],
      nextClassWidgetAndroidName,
    );
    expect(todayWidgetAndroidName, 'com.SPIGAA.SPIGAA.TodayWidgetProvider');
    expect(
      nextClassWidgetAndroidName,
      'com.SPIGAA.SPIGAA.NextClassWidgetProvider',
    );
  });

  test(
    'desktop logout removes the session without widget cleanup errors',
    () async {
      SharedPreferences.setMockInitialValues({
        _sessionKey: _encodeSession('access', 'refresh', 1900000000000),
      });
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);

      final result = await clearTodayWidget();

      expect(result.sessionRemoved, isTrue);
      expect(result.widgetError, isNull);
      expect(
        (await SharedPreferences.getInstance()).getString(_sessionKey),
        isNull,
      );
      expect(homeWidgetCalls, isEmpty);
    },
  );

  test(
    'offline Next Class publisher stops when its widget save is rejected',
    () async {
      SharedPreferences.setMockInitialValues({
        _sessionKey: _encodeSession(
          'valid_access',
          'valid_refresh',
          1900000000000,
        ),
      });
      await pushNextClassWidget(schedule: const [], loggedIn: true);
      homeWidgetCalls.clear();
      rejectNextClassWidgetSave = true;

      await markNextClassWidgetOffline();

      expect(
        homeWidgetCalls.any(
          (call) =>
              call.method == 'saveWidgetData' &&
              (call.arguments as Map)['id'] == nextClassWidgetDataKey,
        ),
        isTrue,
      );
      expect(
        homeWidgetCalls.where((call) => call.method == 'updateWidget'),
        isEmpty,
      );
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
    'missing session publishes signed-out snapshots for both widgets',
    () async {
      SharedPreferences.setMockInitialValues({});

      expect(await runTodayWidgetBackgroundRefresh(), isTrue);

      final saves = homeWidgetCalls
          .where((call) => call.method == 'saveWidgetData')
          .map((call) => call.arguments as Map)
          .toList();
      expect(saves.map((save) => save['id']), contains(todayWidgetDataKey));
      expect(saves.map((save) => save['id']), contains(nextClassWidgetDataKey));
      final today = jsonDecode(
        saves.lastWhere((save) => save['id'] == todayWidgetDataKey)['data']
            as String,
      ) as Map<String, dynamic>;
      expect(today['classes'], isEmpty);
      expect(today['message'], isNotEmpty);
    },
  );

  test(
    'missing session publishes signed-out snapshots for unsupported locale',
    () async {
      SharedPreferences.setMockInitialValues({});
      final dispatcher = TestWidgetsFlutterBinding.instance.platformDispatcher;
      dispatcher.localeTestValue = const Locale('fr');
      addTearDown(dispatcher.clearLocaleTestValue);

      expect(await runTodayWidgetBackgroundRefresh(), isTrue);

      final todaySave = homeWidgetCalls.singleWhere(
        (call) =>
            call.method == 'saveWidgetData' &&
            (call.arguments as Map)['id'] == todayWidgetDataKey,
      );
      final today = jsonDecode(
        (todaySave.arguments as Map)['data'] as String,
      ) as Map<String, dynamic>;
      final fallback = await AppLocalizations.delegate.load(
        AppLocalizations.supportedLocales.first,
      );
      expect(today['message'], fallback.widgetLoginPrompt);
    },
  );

  test(
    'refresh repairs a pending owner transfer before preparing the next',
    () async {
      final previousRecord = _encodeSession(
        'previous_access',
        'previous_refresh',
        1700000000000,
      );
      final expectedRecord = _encodeSession(
        'expected_access',
        'expected_refresh',
        1800000000000,
      );
      SharedPreferences.setMockInitialValues({_sessionKey: previousRecord});
      await pushNextClassWidget(schedule: const [], loggedIn: true);

      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_sessionKey, expectedRecord);
      await prefs.setString(
        sessionOwnerTransferKey,
        '${sessionOwnerFor(previousRecord)}|${sessionOwnerFor(expectedRecord)}',
      );
      homeWidgetCalls.clear();

      final ok = await runTodayWidgetBackgroundRefresh(
        apiClientFactory: (session) => _mockApiClient(session, (request) async {
          if (request.url.path == '/user') {
            if (request.headers['Authorization'] == 'Bearer expected_access') {
              return http.Response('unauthorized', 401);
            }
            return http.Response(jsonEncode(_userJson()), 200);
          }
          if (request.url.path == '/oauth/token') {
            return http.Response(
              jsonEncode({
                'access_token': 'next_access',
                'refresh_token': 'next_refresh',
                'expires_in': 3600,
              }),
              200,
            );
          }
          if (request.url.path == '/v1/matriculas') {
            return http.Response('unavailable', 503);
          }
          return http.Response('not found', 404);
        }),
      );

      expect(ok, isFalse);
      await prefs.reload();
      final storedRecord = prefs.getString(_sessionKey)!;
      expect(storedRecord, startsWith('next_access|next_refresh|'));
      expect(prefs.getString(sessionOwnerKey), sessionOwnerFor(storedRecord));
      expect(prefs.getString(sessionOwnerTransferKey), isNull);
      final cachedNextClass = jsonDecode(
        prefs.getString(_nextClassCacheKey)!,
      ) as Map<String, dynamic>;
      expect(cachedNextClass['offline'], isTrue);
      expect(
        homeWidgetCalls.any(
          (call) =>
              call.method == 'saveWidgetData' &&
              (call.arguments as Map)['id'] == todayWidgetDataKey,
        ),
        isFalse,
      );
    },
  );

  test(
    'malformed session publishes signed-out snapshots without parsing error',
    () async {
      SharedPreferences.setMockInitialValues({
        _sessionKey: 'malformed-session',
      });

      expect(await runTodayWidgetBackgroundRefresh(), isTrue);

      final saves = homeWidgetCalls
          .where((call) => call.method == 'saveWidgetData')
          .map((call) => call.arguments as Map)
          .toList();
      final today = jsonDecode(
        saves.singleWhere((save) => save['id'] == todayWidgetDataKey)['data']
            as String,
      ) as Map<String, dynamic>;
      final nextClass = jsonDecode(
        saves.singleWhere(
              (save) => save['id'] == nextClassWidgetDataKey,
            )['data']
            as String,
      ) as Map<String, dynamic>;
      final l10n = await AppLocalizations.delegate.load(
        PlatformDispatcher.instance.locale,
      );
      expect(today['message'], l10n.widgetLoginPrompt);
      expect(nextClass['loggedIn'], isFalse);
    },
  );

  test('a rejected clear does not cancel an authorized clear', () async {
    final sessionRecord = _encodeSession(
      'clear_access',
      'clear_refresh',
      1900000000000,
    );
    SharedPreferences.setMockInitialValues({_sessionKey: sessionRecord});
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    appGroupLookupEntered = Completer<void>();
    releaseAppGroupLookup = Completer<void>();

    final authorizedClear = clearTodayWidget();
    await appGroupLookupEntered!.future;
    final rejectedClear = clearTodayWidget(
      expectedSessionRecord: 'not-the-current-session',
      checkExpectedSession: true,
    );
    releaseAppGroupLookup!.complete();

    final authorizedResult = await authorizedClear;
    final rejectedResult = await rejectedClear;
    expect(authorizedResult.sessionRemoved, isTrue);
    expect(authorizedResult.widgetError, isNull);
    expect(rejectedResult.sessionRemoved, isFalse);

    final todaySave = homeWidgetCalls.singleWhere(
      (call) =>
          call.method == 'saveWidgetData' &&
          (call.arguments as Map)['id'] == todayWidgetDataKey,
    );
    final today = jsonDecode(
      (todaySave.arguments as Map)['data'] as String,
    ) as Map<String, dynamic>;
    expect(today['message'], isNotEmpty);
  });

  test('clear reports a rejected Today widget snapshot', () async {
    SharedPreferences.setMockInitialValues({
      _sessionKey: _encodeSession(
        'clear_access',
        'clear_refresh',
        1900000000000,
      ),
    });
    rejectTodayWidgetSave = true;

    final result = await clearTodayWidget();

    expect(result.sessionRemoved, isTrue);
    expect(result.widgetError, isA<StateError>());
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(_sessionKey), isNull);
  });

  test(
    'logout waits for an in-flight widget publication and clears it last',
    () async {
      final initialRaw = _encodeSession(
        'valid_access',
        'valid_refresh',
        1700000000000,
      );
      SharedPreferences.setMockInitialValues({_sessionKey: initialRaw});
      todaySaveEntered = Completer<void>();
      releaseTodaySave = Completer<void>();

      final worker = runTodayWidgetBackgroundRefresh(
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
      await todaySaveEntered!.future;

      var logoutFinished = false;
      final logout = clearTodayWidget().whenComplete(() {
        logoutFinished = true;
      });
      await Future<void>.delayed(Duration.zero);
      expect(logoutFinished, isFalse);

      releaseTodaySave!.complete();
      expect(await worker, isTrue);
      await logout;

      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      expect(prefs.getString(_sessionKey), isNull);
      final payload =
          jsonDecode(storedTodayWidgetPayload!) as Map<String, dynamic>;
      expect(payload['classes'], isEmpty);
      expect(payload['message'], isNotEmpty);
    },
  );

  test(
    'foreground publication that races logout cannot overwrite the clear',
    () async {
      final sessionRecord = _encodeSession(
        'foreground_access',
        'foreground_refresh',
        1900000000000,
      );
      SharedPreferences.setMockInitialValues({_sessionKey: sessionRecord});
      todaySaveEntered = Completer<void>();
      releaseTodaySave = Completer<void>();

      final publication = pushTodayWidget(
        schedule: const [],
        todayWeekday: 2,
        userName: 'Previous account',
        sessionRecord: sessionRecord,
      );
      await todaySaveEntered!.future;
      final logout = clearTodayWidget();
      releaseTodaySave!.complete();
      await publication;
      await logout;

      final payload =
          jsonDecode(storedTodayWidgetPayload!) as Map<String, dynamic>;
      expect(payload['classes'], isEmpty);
      expect(payload['message'], isNotEmpty);
    },
  );

  test('replaced session must not be overwritten by an older worker', () async {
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
    expect(homeWidgetCalls.where((c) => c.method == 'saveWidgetData'), isEmpty);
  });

  test('successful token refresh is persisted before empty-enrollment early return', () async {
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
    final todaySave = homeWidgetCalls.lastWhere(
      (call) =>
          call.method == 'saveWidgetData' &&
          (call.arguments as Map)['id'] == todayWidgetDataKey,
    );
    final todayPayload = jsonDecode(
      (todaySave.arguments as Map)['data'] as String,
    ) as Map<String, dynamic>;
    expect(todayPayload['classes'], isEmpty);
    expect(todayPayload['userName'], 'Student Test');
  });

  test('successful token refresh is persisted even when a subsequent request fails', () async {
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
  });

  test(
    'offline fallback runs when refreshed credentials cannot be persisted',
    () async {
      final initialRaw = _encodeSession(
        'old_access',
        'old_refresh',
        1700000000000,
      );
      SharedPreferences.setMockInitialValues({_sessionKey: initialRaw});
      await pushNextClassWidget(schedule: const [], loggedIn: true);
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(sessionOwnerTransferKey, 'malformed');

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
          return http.Response('not found', 404);
        }),
      );

      expect(ok, isFalse);
      await prefs.reload();
      expect(prefs.getString(_sessionKey), initialRaw);
      final cached = jsonDecode(
        prefs.getString(_nextClassCacheKey)!,
      ) as Map<String, dynamic>;
      expect(cached['offline'], isTrue);
    },
  );

  test('widget publication failure is reported to the background worker while '
      'foreground push remains best-effort', () async {
    final initialRaw = _encodeSession(
      'valid_access',
      'valid_refresh',
      1700000000000,
    );
    SharedPreferences.setMockInitialValues({_sessionKey: initialRaw});
    failTodayWidgetSave = true;

    // Foreground callers must not throw.
    await expectLater(
      pushTodayWidget(schedule: const [], todayWeekday: 2),
      completes,
    );
    await expectLater(
      pushNextClassWidget(schedule: const [], loggedIn: true),
      completes,
    );
    homeWidgetCalls.clear();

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
    final savedWidgetKeys = homeWidgetCalls
        .where((call) => call.method == 'saveWidgetData')
        .map((call) => (call.arguments as Map)['id'])
        .toList();
    expect(savedWidgetKeys, contains(todayWidgetDataKey));
    expect(savedWidgetKeys, contains(nextClassWidgetDataKey));
    final nextClassSave = homeWidgetCalls.lastWhere(
      (call) =>
          call.method == 'saveWidgetData' &&
          (call.arguments as Map)['id'] == nextClassWidgetDataKey,
    );
    final nextClass = jsonDecode(
      (nextClassSave.arguments as Map)['data'] as String,
    ) as Map<String, dynamic>;
    expect(nextClass['offline'], isFalse);
    expect(nextClass['days'][0]['classes'][0]['name'], 'Algorithms');
  });

  test('pushNextClassWidget and markNextClassWidgetOffline use '
      'nextClassWidgetIOSName on iOS', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    SharedPreferences.setMockInitialValues({
      _sessionKey: _encodeSession('ios_access', 'ios_refresh', 1900000000000),
    });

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
    final cached = jsonDecode(
      prefs.getString(_nextClassCacheKey)!,
    ) as Map<String, dynamic>;
    expect(cached['offline'], isTrue);
  });

  test(
    'offline publication does not transfer cached schedule to another account',
    () async {
      final firstSession = _encodeSession(
        'first_access',
        'first_refresh',
        1900000000000,
      );
      SharedPreferences.setMockInitialValues({_sessionKey: firstSession});
      await pushNextClassWidget(schedule: const [], loggedIn: true);

      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _sessionKey,
        _encodeSession('second_access', 'second_refresh', 1900000000000),
      );
      await markNextClassWidgetOffline();

      final updateCalls = homeWidgetCalls
          .where((call) => call.method == 'updateWidget')
          .toList();
      expect(updateCalls, hasLength(1));
      final cached = jsonDecode(
        prefs.getString(_nextClassCacheKey)!,
      ) as Map<String, dynamic>;
      expect(cached['offline'], isFalse);
    },
  );

  test(
    'worker repairs a pending owner transfer before marking cache offline',
    () async {
      final previousRecord = _encodeSession(
        'previous_access',
        'previous_refresh',
        1700000000000,
      );
      final storedRecord = _encodeSession(
        'rotated_access',
        'rotated_refresh',
        1900000000000,
      );
      SharedPreferences.setMockInitialValues({_sessionKey: previousRecord});
      await pushNextClassWidget(schedule: const [], loggedIn: true);

      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_sessionKey, storedRecord);
      await prefs.setString(
        sessionOwnerTransferKey,
        '${sessionOwnerFor(previousRecord)}|${sessionOwnerFor(storedRecord)}',
      );

      final ok = await runTodayWidgetBackgroundRefresh(
        apiClientFactory: (session) => _mockApiClient(session, (request) async {
          if (request.url.path == '/user') {
            return http.Response(jsonEncode(_userJson()), 200);
          }
          if (request.url.path == '/v1/matriculas') {
            return http.Response('server error', 500);
          }
          return http.Response('not found', 404);
        }),
      );

      expect(ok, isFalse);
      await prefs.reload();
      expect(prefs.getString(sessionOwnerKey), sessionOwnerFor(storedRecord));
      expect(prefs.getString(sessionOwnerTransferKey), isNull);
      final cached = jsonDecode(
        prefs.getString(_nextClassCacheKey)!,
      ) as Map<String, dynamic>;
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
    await expectLater(synchronizeTodayWidgetBackgroundRefresh(), completes);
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

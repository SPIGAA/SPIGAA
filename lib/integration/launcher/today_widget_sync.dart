/// Today widget synchronization — platform bridge for launcher widgets.
///
/// Pure implementation: takes data as parameters, no AppState dependency.
/// Platform-specific code (WorkManager, HomeWidget, MethodChannel) is used
/// directly; failures are swallowed with debug logging only.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:home_widget/home_widget.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:workmanager/workmanager.dart';

import 'package:spigaa/app/l10n.dart';
import 'package:spigaa/data/services.dart';
import 'package:spigaa/data/tls_policy.dart';
import 'package:spigaa/domain/next_class_widget_snapshot.dart';
import 'package:spigaa/domain/today_widget_snapshot.dart';
import 'package:spigaa/models.dart';

/// Android manifest `receiver` class (package-relative).
const String todayWidgetAndroidName = 'TodayWidgetProvider';

/// iOS `StaticConfiguration(kind:)`.
const String todayWidgetIOSName = 'TodayWidget';

/// Shared App Group used by the iOS WidgetKit extension. Android ignores it.
const String todayWidgetAppGroupId = 'group.spigaa.spigaa';
const String _todayWidgetAppGroupChannel = 'spigaa/widget_app_group';

/// Single key holding the whole snapshot, so both platforms read one string.
const String todayWidgetDataKey = 'today_widget_json';
const String nextClassWidgetAndroidName = 'NextClassWidgetProvider';
const String nextClassWidgetIOSName = 'NextClassWidget';
const String nextClassWidgetDataKey = 'next_class_widget_json';
const String _nextClassWidgetCacheKey = 'next_class_widget_cache';
const String _sessionKey = 'session_json';
const String _taskName = 'refreshTodayWidget';
const String _uniqueWorkName = 'studentPortalHourlyWidgetRefresh';

/// Loads the localizations for the current platform locale.
Future<AppLocalizations> _l10n() =>
    AppLocalizations.delegate.load(PlatformDispatcher.instance.locale);

Future<String> _resolvedAppGroupId() async {
  if (defaultTargetPlatform == TargetPlatform.iOS) {
    final groupId = await const MethodChannel(_todayWidgetAppGroupChannel)
        .invokeMethod<String>('getAppGroupId');
    if (groupId != null && groupId.isNotEmpty) return groupId;
    throw StateError('No matching iOS widget App Group entitlement found.');
  }
  return todayWidgetAppGroupId;
}

String _serializeSession(Session session) =>
    '${session.accessToken}|${session.refreshToken}|'
    '${session.expiresAt.millisecondsSinceEpoch}';

Future<void> _pushTodayWidgetStrict({
  required List<ScheduleDay> schedule,
  required int todayWeekday,
  String userName = '',
  String message = '',
}) async {
  final l10n = await _l10n();
  await HomeWidget.setAppGroupId(await _resolvedAppGroupId());
  await HomeWidget.saveWidgetData<String>(
    todayWidgetDataKey,
    buildTodayWidgetJson(
      title: l10n.widgetTitle,
      schedule: schedule,
      todayWeekday: todayWeekday,
      userName: userName,
      message: message,
      emptyText: l10n.widgetEmptyToday,
      updatedPrefix: l10n.widgetUpdatedPrefix,
    ),
  );
  await HomeWidget.updateWidget(
    androidName: todayWidgetAndroidName,
    iOSName: todayWidgetIOSName,
  );
  await _pushNextClassWidgetStrict(
    schedule: schedule,
    loggedIn: message.isEmpty,
  );
}

/// Saves [buildTodayWidgetJson] output and asks the OS to redraw the widget.
///
/// Never throws: a missing plugin (tests, unsupported platform) or a missing
/// widget must not break the app.
Future<void> pushTodayWidget({
  required List<ScheduleDay> schedule,
  required int todayWeekday,
  String userName = '',
  String message = '',
}) async {
  try {
    await _pushTodayWidgetStrict(
      schedule: schedule,
      todayWeekday: todayWeekday,
      userName: userName,
      message: message,
    );
  } catch (e) {
    if (kDebugMode) {
      debugPrint('[spigaas/widget] update failed: ${e.runtimeType}');
    }
  }
}

Future<void> _pushNextClassWidgetStrict({
  required List<ScheduleDay> schedule,
  required bool loggedIn,
  bool offline = false,
  DateTime? updatedAt,
}) async {
  if (defaultTargetPlatform != TargetPlatform.android &&
      defaultTargetPlatform != TargetPlatform.iOS) {
    return;
  }
  final encoded = buildNextClassWidgetJson(
    schedule: schedule,
    loggedIn: loggedIn,
    offline: offline,
    updatedAt: updatedAt,
  );
  final prefs = await SharedPreferences.getInstance();
  await prefs.setString(_nextClassWidgetCacheKey, encoded);
  await HomeWidget.setAppGroupId(await _resolvedAppGroupId());
  await HomeWidget.saveWidgetData<String>(nextClassWidgetDataKey, encoded);
  if (defaultTargetPlatform == TargetPlatform.android) {
    await HomeWidget.updateWidget(androidName: nextClassWidgetAndroidName);
  } else {
    await HomeWidget.updateWidget(iOSName: nextClassWidgetIOSName);
  }
}

/// Caches the weekly schedule and updates the separate "Next class" widget.
/// Native providers use the schedule to update at class boundaries without
/// starting Flutter.
Future<void> pushNextClassWidget({
  required List<ScheduleDay> schedule,
  required bool loggedIn,
  bool offline = false,
  DateTime? updatedAt,
}) async {
  if (defaultTargetPlatform != TargetPlatform.android &&
      defaultTargetPlatform != TargetPlatform.iOS) {
    return;
  }
  try {
    await _pushNextClassWidgetStrict(
      schedule: schedule,
      loggedIn: loggedIn,
      offline: offline,
      updatedAt: updatedAt,
    );
  } catch (error) {
    if (kDebugMode) {
      debugPrint(
        '[spigaa/widget] next-class update failed: ${error.runtimeType}',
      );
    }
  }
}

/// Marks the cached schedule stale without discarding it after a failed
/// network refresh. The native widget keeps showing those real saved classes.
Future<void> markNextClassWidgetOffline() async {
  if (defaultTargetPlatform != TargetPlatform.android &&
      defaultTargetPlatform != TargetPlatform.iOS) {
    return;
  }
  try {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    final cached = prefs.getString(_nextClassWidgetCacheKey);
    if (cached == null) return;
    final snapshot = jsonDecode(cached) as Map<String, dynamic>;
    if (snapshot['loggedIn'] != true) return;
    snapshot['offline'] = true;
    final encoded = jsonEncode(snapshot);
    await prefs.setString(_nextClassWidgetCacheKey, encoded);
    await HomeWidget.setAppGroupId(await _resolvedAppGroupId());
    await HomeWidget.saveWidgetData<String>(nextClassWidgetDataKey, encoded);
    if (defaultTargetPlatform == TargetPlatform.android) {
      await HomeWidget.updateWidget(androidName: nextClassWidgetAndroidName);
    } else {
      await HomeWidget.updateWidget(iOSName: nextClassWidgetIOSName);
    }
  } catch (error) {
    if (kDebugMode) {
      debugPrint(
        '[spigaa/widget] offline next-class update failed: '
        '${error.runtimeType}',
      );
    }
  }
}

/// Called on logout so the widget stops showing another user's schedule.
Future<void> clearTodayWidget() async {
  try {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_sessionKey);
  } catch (error) {
    if (kDebugMode) {
      debugPrint(
        '[spigaa/widget] session clear failed: ${error.runtimeType}',
      );
    }
  }
  final l10n = await _l10n();
  await pushTodayWidget(
    schedule: const [],
    todayWeekday: 0,
    message: l10n.widgetLoginPrompt,
  );
}

/// Initialize the background dispatcher and ensure a 30-minute refresh is
/// scheduled whenever a valid app session is present. The worker also runs
/// while offline so the Next Class widget can indicate that its cached data is
/// stale instead of losing the schedule.
Future<void> initializeTodayWidgetBackgroundRefresh() async {
  if (defaultTargetPlatform != TargetPlatform.android) return;
  try {
    await Workmanager().initialize(todayWidgetCallbackDispatcher);
    await synchronizeTodayWidgetBackgroundRefresh();
  } catch (error) {
    if (kDebugMode) {
      debugPrint(
        '[spigaa/widget] background initialization failed: '
        '${error.runtimeType}',
      );
    }
  }
}

/// Aligns the periodic background refresh with the current app session.
///
/// Best-effort: sign-in, recovery and logout fire this without awaiting it, so
/// a missing plugin or a platform failure must never become an unhandled
/// asynchronous error.
Future<void> synchronizeTodayWidgetBackgroundRefresh() async {
  if (defaultTargetPlatform != TargetPlatform.android) return;
  try {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    if (prefs.getString(_sessionKey) == null) {
      await Workmanager().cancelByUniqueName(_uniqueWorkName);
      return;
    }
    await Workmanager().registerPeriodicTask(
      _uniqueWorkName,
      _taskName,
      frequency: const Duration(minutes: 30),
      existingWorkPolicy: ExistingPeriodicWorkPolicy.update,
      backoffPolicy: BackoffPolicy.exponential,
      backoffPolicyDelay: const Duration(minutes: 10),
    );
  } catch (error) {
    if (kDebugMode) {
      debugPrint(
        '[spigaa/widget] background synchronization failed: '
        '${error.runtimeType}',
      );
    }
  }
}

@pragma('vm:entry-point')
void todayWidgetCallbackDispatcher() {
  Workmanager().executeTask((task, inputData) async {
    if (task != _taskName) return true;
    return runTodayWidgetBackgroundRefresh();
  });
}

@visibleForTesting
Future<bool> runTodayWidgetBackgroundRefresh({
  ApiClient Function(Session session)? apiClientFactory,
  DateTime Function()? now,
}) async {
  SharedPreferences? prefs;
  String? expectedSessionRaw;
  ApiClient? api;

  Future<bool> isSessionStillCurrent() async {
    final p = prefs;
    final expected = expectedSessionRaw;
    if (p == null || expected == null) return false;
    await p.reload();
    return p.getString(_sessionKey) == expected;
  }

  Future<bool> persistRefreshedSessionIfAuthorized() async {
    final p = prefs;
    final client = api;
    final expected = expectedSessionRaw;
    if (p == null || client == null || expected == null) return false;
    final currentRaw = _serializeSession(client.session);
    if (currentRaw == expected) return true;
    await p.reload();
    if (p.getString(_sessionKey) != expected) {
      return false;
    }
    await p.setString(_sessionKey, currentRaw);
    expectedSessionRaw = currentRaw;
    return true;
  }

  try {
    installPinnedRootTlsPolicy();
    prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    final raw = prefs.getString(_sessionKey);
    if (raw == null) {
      await _pushNextClassWidgetStrict(schedule: const [], loggedIn: false);
      return true;
    }
    final parts = raw.split('|');
    if (parts.length != 3) {
      await _pushNextClassWidgetStrict(schedule: const [], loggedIn: false);
      return true;
    }

    final session = Session(
      accessToken: parts[0],
      refreshToken: parts[1],
      expiresAt: DateTime.fromMillisecondsSinceEpoch(int.parse(parts[2])),
    );
    expectedSessionRaw = raw;
    api = apiClientFactory != null
        ? apiClientFactory(session)
        : ApiClient(auth: AuthService(), session: session);

    final user = await api.getUserProfile();
    if (!await persistRefreshedSessionIfAuthorized()) return true;

    final enrollments = await api.getEnrollments();
    if (!await persistRefreshedSessionIfAuthorized()) return true;

    if (enrollments.isEmpty) {
      if (!await isSessionStillCurrent()) return true;
      await _pushNextClassWidgetStrict(schedule: const [], loggedIn: true);
      return true;
    }

    final schedule = await api.getSchedule(enrollments.first.studentId);
    if (!await persistRefreshedSessionIfAuthorized()) return true;
    if (!await isSessionStillCurrent()) return true;

    // Publish only after all required API requests succeeded, so transient
    // errors retain the last good widget contents.
    final currentNow = (now ?? DateTime.now)();
    await _pushTodayWidgetStrict(
      schedule: schedule,
      todayWeekday: currentNow.weekday % 7 + 1,
      userName: user.fullName,
    );
    return true;
  } catch (error) {
    if (kDebugMode) {
      debugPrint(
        '[spigaa/widget] background refresh failed: ${error.runtimeType}',
      );
    }
    try {
      await persistRefreshedSessionIfAuthorized();
      if (await isSessionStillCurrent()) {
        await markNextClassWidgetOffline();
      }
    } catch (cleanupError) {
      if (kDebugMode) {
        debugPrint(
          '[spigaa/widget] post-failure cleanup failed: '
          '${cleanupError.runtimeType}',
        );
      }
    }
    return false;
  }
}

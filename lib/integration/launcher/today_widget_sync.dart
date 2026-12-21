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
import 'package:spigaa/app/l10n.dart';
import 'package:spigaa/data/services.dart';
import 'package:spigaa/data/session_record_store.dart';
import 'package:spigaa/data/tls_policy.dart';
import 'package:spigaa/domain/next_class_widget_snapshot.dart';
import 'package:spigaa/domain/today_widget_snapshot.dart';
import 'package:spigaa/integration/classic/background_execution_permission.dart';
import 'package:spigaa/integration/classic/classic_cache_background_sync.dart';
import 'package:spigaa/integration/classic/classic_cache_notification.dart';
import 'package:spigaa/models.dart';
import 'package:spigaa/state/classic_credentials.dart';
import 'package:spigaa/state/session_reauth.dart';
import 'package:workmanager/workmanager.dart';

/// Android manifest `receiver` class (package-relative).
const String todayWidgetAndroidName = 'com.SPIGAA.SPIGAA.TodayWidgetProvider';

/// iOS `StaticConfiguration(kind:)`.
const String todayWidgetIOSName = 'TodayWidget';

/// Shared App Group used by the iOS WidgetKit extension. Android ignores it.
const String todayWidgetAppGroupId = 'group.spigaa.spigaa';
const String _todayWidgetAppGroupChannel = 'spigaa/widget_app_group';

/// Single key holding the whole snapshot, so both platforms read one string.
const String todayWidgetDataKey = 'today_widget_json';
const String nextClassWidgetAndroidName = 'com.SPIGAA.SPIGAA.NextClassWidgetProvider';
const String nextClassWidgetIOSName = 'NextClassWidget';
const String nextClassWidgetDataKey = 'next_class_widget_json';
const String _nextClassWidgetCacheKey = 'next_class_widget_cache';
const String _sessionKey = sessionRecordKey;
const String _nextClassWidgetOwnerKey = 'next_class_widget_owner';
const String _taskName = 'refreshTodayWidget';
const String _uniqueWorkName = 'spigaaHourlyWidgetRefresh';

/// WorkManager periodic task for the persistent classic academic cache.
/// Registered with the same dispatcher as the launcher-widget refresh.
const String classicCacheBackgroundTaskName = 'syncClassicAcademicCache';
const String classicCacheBackgroundUniqueWorkName = 'spigaaPeriodicClassicSync';

/// Persistent foreground-service notification shown while the classic cache
/// background worker is running on Android.
const String classicCacheBackgroundNotificationChannelId = 'spigaa_classic_cache_sync';
const int classicCacheBackgroundNotificationId = 0x5350;

const String _notificationPermissionChannel = 'spigaa/notifications';

/// Loads localizations for the device locale, falling back to the app default.
Future<AppLocalizations> _l10n() => loadAppLocalizations();

Future<String> _resolvedAppGroupId() async {
  if (defaultTargetPlatform == TargetPlatform.iOS) {
    final groupId = await const MethodChannel(_todayWidgetAppGroupChannel)
        .invokeMethod<String>('getAppGroupId');
    if (groupId != null && groupId.isNotEmpty) return groupId;
    throw StateError('No matching iOS widget App Group entitlement found.');
  }
  return todayWidgetAppGroupId;
}

String _serializeSession(Session session) => sessionRecordFor(session);

int _foregroundPublicationEpoch = 0;

Future<void> _pushTodayWidgetStrict({
  required List<ScheduleDay> schedule,
  required int todayWeekday,
  String userName = '',
  String message = '',
  String? sessionRecord,
  int? publicationEpoch,
}) async {
  Object? firstError;
  StackTrace? firstStackTrace;
  try {
    await _pushTodaySnapshotStrict(
      schedule: schedule,
      todayWeekday: todayWeekday,
      userName: userName,
      message: message,
      publicationEpoch: publicationEpoch,
    );
  } catch (error, stackTrace) {
    firstError = error;
    firstStackTrace = stackTrace;
  }
  try {
    await _pushNextClassWidgetStrict(
      schedule: schedule,
      loggedIn: message.isEmpty,
      ownerSessionRecord: sessionRecord,
      publicationEpoch: publicationEpoch,
    );
  } catch (error, stackTrace) {
    firstError ??= error;
    firstStackTrace ??= stackTrace;
  }
  if (firstError != null) {
    Error.throwWithStackTrace(firstError, firstStackTrace!);
  }
}

Future<void> _pushTodaySnapshotStrict({
  required List<ScheduleDay> schedule,
  required int todayWeekday,
  String userName = '',
  String message = '',
  int? publicationEpoch,
}) async {
  if (defaultTargetPlatform != TargetPlatform.android &&
      defaultTargetPlatform != TargetPlatform.iOS) {
    return;
  }

  bool isCurrent() => publicationEpoch == null || publicationEpoch == _foregroundPublicationEpoch;

  final l10n = await _l10n();
  if (!isCurrent()) return;
  await HomeWidget.setAppGroupId(await _resolvedAppGroupId());
  if (!isCurrent()) return;
  final saved = await HomeWidget.saveWidgetData<String>(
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
  if (saved == false) {
    throw StateError('The Today widget snapshot was not saved.');
  }
  if (!isCurrent()) return;
  await HomeWidget.updateWidget(
    qualifiedAndroidName: todayWidgetAndroidName,
    iOSName: todayWidgetIOSName,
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
  String? sessionRecord,
}) async {
  final publicationEpoch = _foregroundPublicationEpoch;
  try {
    await SessionRecordStore.exclusive((prefs) async {
      if (publicationEpoch != _foregroundPublicationEpoch) return;
      if (sessionRecord != null && prefs.getString(sessionRecordKey) != sessionRecord) {
        return;
      }
      await _pushTodayWidgetStrict(
        schedule: schedule,
        todayWeekday: todayWeekday,
        userName: userName,
        message: message,
        sessionRecord: sessionRecord,
        publicationEpoch: publicationEpoch,
      );
    });
  } catch (e) {
    if (kDebugMode) {
      debugPrint('[spigaa/widget] update failed: ${e.runtimeType}');
    }
  }
}

Future<void> _pushNextClassWidgetStrict({
  required List<ScheduleDay> schedule,
  required bool loggedIn,
  bool offline = false,
  DateTime? updatedAt,
  String? ownerSessionRecord,
  int? publicationEpoch,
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
  if (publicationEpoch != null && publicationEpoch != _foregroundPublicationEpoch) {
    return;
  }
  await prefs.setString(_nextClassWidgetCacheKey, encoded);
  if (loggedIn && ownerSessionRecord != null) {
    await prefs.setString(
      _nextClassWidgetOwnerKey,
      sessionOwnerFor(ownerSessionRecord)!,
    );
  } else {
    await prefs.remove(_nextClassWidgetOwnerKey);
  }
  if (publicationEpoch != null && publicationEpoch != _foregroundPublicationEpoch) {
    return;
  }
  await HomeWidget.setAppGroupId(await _resolvedAppGroupId());
  if (publicationEpoch != null && publicationEpoch != _foregroundPublicationEpoch) {
    return;
  }
  final saved = await HomeWidget.saveWidgetData<String>(
    nextClassWidgetDataKey,
    encoded,
  );
  if (saved == false) {
    throw StateError('The Next Class widget snapshot was not saved.');
  }
  if (publicationEpoch != null && publicationEpoch != _foregroundPublicationEpoch) {
    return;
  }
  if (defaultTargetPlatform == TargetPlatform.android) {
    await HomeWidget.updateWidget(
      qualifiedAndroidName: nextClassWidgetAndroidName,
    );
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
  final publicationEpoch = _foregroundPublicationEpoch;
  try {
    await SessionRecordStore.exclusive((prefs) async {
      if (publicationEpoch != _foregroundPublicationEpoch) return;
      final sessionRecord = prefs.getString(sessionRecordKey);
      await _pushNextClassWidgetStrict(
        schedule: schedule,
        loggedIn: loggedIn,
        offline: offline,
        updatedAt: updatedAt,
        ownerSessionRecord: sessionRecord,
        publicationEpoch: publicationEpoch,
      );
    });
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
  final publicationEpoch = _foregroundPublicationEpoch;
  try {
    await SessionRecordStore.exclusive((prefs) async {
      if (publicationEpoch != _foregroundPublicationEpoch) return;
      final sessionRecord = prefs.getString(sessionRecordKey);
      if (sessionRecord == null ||
          prefs.getString(_nextClassWidgetOwnerKey) != sessionOwnerFor(sessionRecord)) {
        return;
      }
      await _markNextClassWidgetOfflineStrict(
        prefs,
        publicationEpoch: publicationEpoch,
      );
    });
  } catch (error) {
    if (kDebugMode) {
      debugPrint(
        '[spigaa/widget] offline next-class update failed: '
        '${error.runtimeType}',
      );
    }
  }
}

Future<void> _markNextClassWidgetOfflineStrict(
  SharedPreferences prefs, {
  int? publicationEpoch,
}) async {
  final cached = prefs.getString(_nextClassWidgetCacheKey);
  if (cached == null) return;
  final snapshot = jsonDecode(cached) as Map<String, dynamic>;
  if (snapshot['loggedIn'] != true) return;
  snapshot['offline'] = true;
  final encoded = jsonEncode(snapshot);
  if (publicationEpoch != null && publicationEpoch != _foregroundPublicationEpoch) {
    return;
  }
  await prefs.setString(_nextClassWidgetCacheKey, encoded);
  if (publicationEpoch != null && publicationEpoch != _foregroundPublicationEpoch) {
    return;
  }
  await HomeWidget.setAppGroupId(await _resolvedAppGroupId());
  if (publicationEpoch != null && publicationEpoch != _foregroundPublicationEpoch) {
    return;
  }
  final saved = await HomeWidget.saveWidgetData<String>(
    nextClassWidgetDataKey,
    encoded,
  );
  if (saved == false) {
    throw StateError('The offline Next Class widget snapshot was not saved.');
  }
  if (publicationEpoch != null && publicationEpoch != _foregroundPublicationEpoch) {
    return;
  }
  if (defaultTargetPlatform == TargetPlatform.android) {
    await HomeWidget.updateWidget(
      qualifiedAndroidName: nextClassWidgetAndroidName,
    );
  } else {
    await HomeWidget.updateWidget(iOSName: nextClassWidgetIOSName);
  }
}

class TodayWidgetClearResult {
  const TodayWidgetClearResult({
    required this.sessionRemoved,
    this.widgetError,
  });

  final bool sessionRemoved;
  final Object? widgetError;
}

/// Called on logout so the widget stops showing another user's schedule.
Future<TodayWidgetClearResult> clearTodayWidget({
  String? expectedSessionRecord,
  bool checkExpectedSession = false,
  bool removeSession = true,
}) {
  return SessionRecordStore.exclusive((prefs) async {
    if (checkExpectedSession && prefs.getString(sessionRecordKey) != expectedSessionRecord) {
      return const TodayWidgetClearResult(sessionRemoved: false);
    }
    if (!removeSession && prefs.getString(_sessionKey) != null) {
      return const TodayWidgetClearResult(sessionRemoved: false);
    }
    final publicationEpoch = ++_foregroundPublicationEpoch;
    if (removeSession) await prefs.remove(_sessionKey);
    await prefs.reload();
    if (prefs.getString(_sessionKey) != null) {
      throw StateError('The session record could not be cleared.');
    }

    Object? widgetError;
    try {
      await prefs.remove(_nextClassWidgetOwnerKey);
      await prefs.remove(sessionOwnerTransferKey);
    } catch (error) {
      widgetError = error;
    }
    try {
      final l10n = await _l10n();
      await _pushTodayWidgetStrict(
        schedule: const [],
        todayWeekday: 0,
        message: l10n.widgetLoginPrompt,
        publicationEpoch: publicationEpoch,
      );
    } catch (error) {
      widgetError ??= error;
    }
    if (widgetError != null && kDebugMode) {
      debugPrint(
        '[spigaa/widget] snapshot clear failed: ${widgetError.runtimeType}',
      );
    }
    return TodayWidgetClearResult(
      sessionRemoved: true,
      widgetError: widgetError,
    );
  });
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
    await synchronizeClassicCacheBackgroundRefresh();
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

/// Schedules the hourly classic-cache background refresh only while a
/// session exists and the SIGAA link is active; cancels it otherwise. The
/// task carries no credentials in `inputData` (inputs are read from secure
/// storage inside the worker).
///
/// Best-effort: failures never escape to callers.
Future<void> synchronizeClassicCacheBackgroundRefresh({
  ClassicCredentialsStore? credentialsStore,
  ClassicCacheNotificationClient? notificationClient,
  BackgroundExecutionPermissionClient? backgroundPermissionClient,
}) async {
  if (defaultTargetPlatform != TargetPlatform.android) return;
  try {
    final expected = await SessionRecordStore.exclusive((prefs) async {
      final sessionRaw = prefs.getString(_sessionKey);
      final owner = classicLinkOwnerFor(prefs);
      if (prefs.getBool(classicLinkedPreferenceKey) != true ||
          owner == null ||
          sessionRaw == null ||
          parseSessionRecord(sessionRaw) == null ||
          sessionAccountForRecord(prefs, sessionRaw) != owner) {
        return null;
      }
      return (session: sessionRaw, owner: owner);
    });
    // Scheduling requires owner-bound authorization for the active account:
    // the stored link owner must match the credentials of the active session.
    // Successfully stored credentials alone are not proof of linking.
    ClassicCredentials? credentials;
    if (expected != null) {
      try {
        credentials = await (credentialsStore ?? ClassicCredentialsStore()).read();
      } catch (error) {
        if (kDebugMode) {
          debugPrint(
            '[spigaa/cache] credential read failed: ${error.runtimeType}',
          );
        }
        credentials = null;
      }
    }
    final username = credentials?.username;
    final authorized =
        expected != null &&
        username != null &&
        username == expected.owner &&
        await SessionRecordStore.exclusive((prefs) async {
          return prefs.getBool(classicLinkedPreferenceKey) == true &&
              classicLinkOwnerFor(prefs) == username &&
              prefs.getString(_sessionKey) == expected.session &&
              parseSessionRecord(expected.session) != null &&
              sessionAccountForRecord(prefs, expected.session) == username;
        });
    if (!authorized) {
      await Workmanager().cancelByUniqueName(
        classicCacheBackgroundUniqueWorkName,
      );
      await clearClassicCacheBackgroundNotificationIfIdle(
        client: notificationClient,
      );
      return;
    }
    await _requestCacheNotificationPermission();
    final l10n = await _l10n();
    await Workmanager().registerPeriodicTask(
      classicCacheBackgroundUniqueWorkName,
      classicCacheBackgroundTaskName,
      frequency: const Duration(hours: 1),
      existingWorkPolicy: ExistingPeriodicWorkPolicy.update,
      constraints: Constraints(networkType: NetworkType.connected),
      backoffPolicy: BackoffPolicy.exponential,
      backoffPolicyDelay: const Duration(minutes: 15),
      foregroundServiceConfig: ForegroundServiceConfig(
        notificationTitle: l10n.classicCacheBackgroundNotificationTitle,
        notificationText: l10n.classicCacheBackgroundNotificationText,
        notificationChannelId: classicCacheBackgroundNotificationChannelId,
        notificationChannelName: l10n.classicCacheBackgroundNotificationChannelName,
        notificationId: classicCacheBackgroundNotificationId,
        foregroundServiceType: ForegroundServiceType.dataSync,
      ),
    );
    // Smartwatch-style: ask Android once to exempt this app from battery
    // optimization so periodic syncs and widget refreshes keep running.
    // Best-effort; denial never changes the already-registered schedule.
    await promptBackgroundExecutionOnce(client: backgroundPermissionClient);
  } catch (error) {
    if (kDebugMode) {
      debugPrint(
        '[spigaa/cache] background scheduling failed: '
        '${error.runtimeType}',
      );
    }
  }
}

/// Requests the Android 13+ notification permission so the cache worker's
/// ongoing foreground-service notification is visible. Best-effort: denial or
/// a missing platform channel must not block scheduling the worker.
Future<void> _requestCacheNotificationPermission() async {
  try {
    await const MethodChannel(
      _notificationPermissionChannel,
    ).invokeMethod<void>('ensureCacheNotificationPermission');
  } catch (error) {
    if (kDebugMode) {
      debugPrint(
        '[spigaa/cache] notification permission request failed: '
        '${error.runtimeType}',
      );
    }
  }
}

/// Routes one WorkManager task name to its worker. [inputData] is ignored on
/// purpose: no credentials or session data are ever passed through it.
@visibleForTesting
Future<bool> routeTodayWidgetBackgroundTask(
  String task, {
  Future<bool> Function()? todayWidgetRefresh,
  Future<bool> Function()? classicCacheRefresh,
}) {
  if (task == _taskName) {
    return (todayWidgetRefresh ?? runTodayWidgetBackgroundRefresh)();
  }
  if (task == classicCacheBackgroundTaskName) {
    return (classicCacheRefresh ?? runClassicCacheBackgroundSync)();
  }
  return Future<bool>.value(true);
}

@pragma('vm:entry-point')
void todayWidgetCallbackDispatcher() {
  Workmanager().executeTask(
    (task, inputData) => routeTodayWidgetBackgroundTask(task),
  );
}

@visibleForTesting
Future<bool> runTodayWidgetBackgroundRefresh({
  ApiClient Function(Session session)? apiClientFactory,
  DateTime Function()? now,
  ClassicCredentialsStore? credentialsStore,
}) async {
  String? expectedSessionRaw;
  ApiClient? api;

  Future<bool> persistRefreshedSessionIfAuthorized() async {
    final client = api;
    final expected = expectedSessionRaw;
    if (client == null || expected == null) return false;
    final currentRaw = _serializeSession(client.session);
    return SessionRecordStore.exclusive((prefs) async {
      if (prefs.getString(sessionRecordKey) != expected) return false;
      if (currentRaw == expected) {
        await repairSessionOwnerTransfer(prefs, storedRecord: expected);
        return true;
      }
      await repairSessionOwnerTransfer(prefs, storedRecord: expected);
      await prepareSessionOwnerTransfer(
        prefs,
        previousRecord: expected,
        nextRecord: currentRaw,
      );
      final bound = await carrySessionAccountBinding(
        prefs,
        previousRecord: expected,
        nextRecord: currentRaw,
      );
      if (!bound) {
        throw StateError('The refreshed session account binding was not saved.');
      }
      final wrote = await prefs.setString(sessionRecordKey, currentRaw);
      if (!wrote) {
        await prefs.reload();
        final stored = prefs.getString(sessionRecordKey);
        if (stored != currentRaw) {
          if (stored != expected) return false;
          throw StateError('The refreshed session record could not be saved.');
        }
      }
      expectedSessionRaw = currentRaw;
      await repairSessionOwnerTransfer(prefs, storedRecord: currentRaw);
      return true;
    });
  }

  Future<bool> publishIfCurrent({
    required String? expected,
    required List<ScheduleDay> schedule,
    required int todayWeekday,
    String userName = '',
    String message = '',
  }) async {
    return SessionRecordStore.exclusive((prefs) async {
      if (prefs.getString(sessionRecordKey) != expected) return false;
      await _pushTodayWidgetStrict(
        schedule: schedule,
        todayWeekday: todayWeekday,
        userName: userName,
        message: message,
        sessionRecord: expected,
      );
      return true;
    });
  }

  void logWidgetPublicationFailure(Object error) {
    if (kDebugMode) {
      debugPrint(
        '[spigaa/widget] widget publication failed: ${error.runtimeType}',
      );
    }
  }

  Future<bool> publishSignedOutSnapshot(String? expected) async {
    try {
      final l10n = await _l10n();
      await publishIfCurrent(
        expected: expected,
        schedule: const [],
        todayWeekday: 0,
        message: l10n.widgetLoginPrompt,
      );
      return true;
    } catch (error) {
      logWidgetPublicationFailure(error);
      return false;
    }
  }

  Future<bool> handleRefreshFailure(Object error) async {
    if (kDebugMode) {
      debugPrint(
        '[spigaa/widget] background refresh failed: ${error.runtimeType}',
      );
    }
    try {
      await persistRefreshedSessionIfAuthorized();
    } catch (persistenceError) {
      if (kDebugMode) {
        debugPrint(
          '[spigaa/widget] session persistence failed: '
          '${persistenceError.runtimeType}',
        );
      }
    }

    final expected = expectedSessionRaw;
    if (expected == null) return false;
    try {
      await SessionRecordStore.exclusive((prefs) async {
        if (prefs.getString(sessionRecordKey) != expected ||
            prefs.getString(_nextClassWidgetOwnerKey) != sessionOwnerFor(expected)) {
          return;
        }
        await _markNextClassWidgetOfflineStrict(prefs);
      });
    } catch (offlineError) {
      if (kDebugMode) {
        debugPrint(
          '[spigaa/widget] offline fallback failed: '
          '${offlineError.runtimeType}',
        );
      }
    }
    return false;
  }

  String? raw;
  try {
    installPinnedRootTlsPolicy();
    raw = await SessionRecordStore.exclusive(
      (prefs) async => prefs.getString(sessionRecordKey),
    );
  } catch (error) {
    return handleRefreshFailure(error);
  }
  if (raw == null) return publishSignedOutSnapshot(null);

  final session = parseSessionRecord(raw);
  if (session == null) return publishSignedOutSnapshot(raw);

  expectedSessionRaw = raw;
  Future<Session> renewSession(Session expired) async {
    final expected = expectedSessionRaw;
    if (expected == null) {
      throw AuthException(
        friendlyMessage(AuthFailure.sessionExpired),
        kind: AuthFailure.sessionExpired,
        hop: 'widget reauth',
        cause: 'no expected session record',
      );
    }
    final renewed = await reauthenticateSavedSession(
      expectedRecord: expected,
      credentialsStore: credentialsStore,
    );
    expectedSessionRaw = sessionRecordFor(renewed);
    return renewed;
  }

  final client = apiClientFactory != null
      ? apiClientFactory(session)
      : ApiClient(
          auth: AuthService(),
          session: session,
          reauthenticate: renewSession,
        );
  api = client;

  var userName = '';
  var schedule = const <ScheduleDay>[];
  try {
    final user = await client.getUserProfile();
    userName = user.fullName;
    if (!await persistRefreshedSessionIfAuthorized()) return true;

    final enrollments = await client.getEnrollments();
    if (!await persistRefreshedSessionIfAuthorized()) return true;

    if (enrollments.isNotEmpty) {
      schedule = await client.getSchedule(enrollments.first.studentId);
      if (!await persistRefreshedSessionIfAuthorized()) return true;
    }
  } catch (error) {
    return handleRefreshFailure(error);
  }

  try {
    final currentNow = (now ?? DateTime.now)();
    await publishIfCurrent(
      expected: expectedSessionRaw,
      schedule: schedule,
      todayWeekday: currentNow.weekday % 7 + 1,
      userName: userName,
    );
    return true;
  } catch (error) {
    logWidgetPublicationFailure(error);
    return false;
  }
}

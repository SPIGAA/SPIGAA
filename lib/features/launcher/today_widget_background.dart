import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:workmanager/workmanager.dart';

import '../../data/services.dart';
import '../../data/tls_policy.dart';
import 'today_widget.dart';

const _taskName = 'refreshTodayWidget';
const _uniqueWorkName = 'studentPortalHourlyWidgetRefresh';
const _sessionKey = 'session_json';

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
        '[student_portal/widget] background initialization failed: '
        '${error.runtimeType}',
      );
    }
  }
}

Future<void> synchronizeTodayWidgetBackgroundRefresh() async {
  if (defaultTargetPlatform != TargetPlatform.android) return;
  final prefs = await SharedPreferences.getInstance();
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
}

@pragma('vm:entry-point')
void todayWidgetCallbackDispatcher() {
  Workmanager().executeTask((task, inputData) async {
    if (task != _taskName) return true;
    try {
      installPinnedRootTlsPolicy();
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_sessionKey);
      if (raw == null) {
        await pushNextClassWidget(schedule: const [], loggedIn: false);
        return true;
      }
      final parts = raw.split('|');
      if (parts.length != 3) {
        await pushNextClassWidget(schedule: const [], loggedIn: false);
        return true;
      }

      final session = Session(
        accessToken: parts[0],
        refreshToken: parts[1],
        expiresAt: DateTime.fromMillisecondsSinceEpoch(int.parse(parts[2])),
      );
      final auth = AuthService();
      final api = ApiClient(auth: auth, session: session);
      final user = await api.getUserProfile();
      final enrollments = await api.getEnrollments();
      if (enrollments.isEmpty) {
        await pushNextClassWidget(schedule: const [], loggedIn: true);
        return true;
      }
      final schedule = await api.getSchedule(enrollments.first.studentId);

      // Publish only after all required API requests succeeded, so transient
      // errors retain the last good widget contents.
      await prefs.setString(
        _sessionKey,
        '${api.session.accessToken}|${api.session.refreshToken}|'
        '${api.session.expiresAt.millisecondsSinceEpoch}',
      );
      await pushTodayWidget(
        schedule: schedule,
        todayWeekday: DateTime.now().weekday % 7 + 1,
        userName: user.fullName,
      );
      return true;
    } catch (error) {
      if (kDebugMode) {
        debugPrint(
          '[student_portal/widget] background refresh failed: '
          '${error.runtimeType}',
        );
      }
      await markNextClassWidgetOffline();
      return false;
    }
  });
}

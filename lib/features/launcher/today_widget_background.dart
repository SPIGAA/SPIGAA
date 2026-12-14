import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:workmanager/workmanager.dart';

import '../../integration/launcher/today_widget_sync.dart' as launcher_sync;

/// Initialize the background dispatcher and ensure a 30-minute refresh is
/// scheduled whenever a valid app session is present. The worker also runs
/// while offline so the Next Class widget can indicate that its cached data is
/// stale instead of losing the schedule.
Future<void> initializeTodayWidgetBackgroundRefresh() async {
  if (defaultTargetPlatform != TargetPlatform.android) return;
  try {
    await Workmanager().initialize(launcher_sync.todayWidgetCallbackDispatcher);
    await launcher_sync.synchronizeTodayWidgetBackgroundRefresh();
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
  if (prefs.getString('session_json') == null) {
    await Workmanager().cancelByUniqueName('studentPortalHourlyWidgetRefresh');
    return;
  }
  await Workmanager().registerPeriodicTask(
    'studentPortalHourlyWidgetRefresh',
    'refreshTodayWidget',
    frequency: const Duration(minutes: 30),
    existingWorkPolicy: ExistingPeriodicWorkPolicy.update,
    backoffPolicy: BackoffPolicy.exponential,
    backoffPolicyDelay: const Duration(minutes: 10),
  );
}

/// The callback dispatcher is now defined in [lib/integration/launcher/today_widget_sync.dart]
/// and re-exported here for backward compatibility with the Workmanager registration.
@pragma('vm:entry-point')
void todayWidgetCallbackDispatcher() =>
    launcher_sync.todayWidgetCallbackDispatcher;

/// Launcher home-screen widget — the Dart side of the bridge.
///
/// Flutter never draws the widget: it only saves a JSON snapshot in the
/// platform's shared store (SharedPreferences / UserDefaults) and asks the OS
/// to redraw. The UI lives in native code:
///   * Android: `android/.../TodayWidgetProvider.kt`
///   * iOS:     `ios/TodayWidget/TodayWidget.swift` (WidgetKit extension)
///
/// There is no [BuildContext] here, so localized strings are resolved from the
/// platform locale via [AppLocalizations.delegate] instead.
library;

import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:home_widget/home_widget.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../app/l10n.dart';
import '../../domain/next_class_widget_snapshot.dart';
import '../../domain/today_widget_snapshot.dart';
import '../../models.dart';

/// Android manifest `receiver` class (package-relative).
const String todayWidgetAndroidName = 'TodayWidgetProvider';

/// iOS `StaticConfiguration(kind:)`.
const String todayWidgetIOSName = 'TodayWidget';

/// Shared App Group used by the iOS WidgetKit extension. Android ignores it.
const String todayWidgetAppGroupId = 'group.app.studentportal';
const String _todayWidgetAppGroupChannel = 'student_portal/widget_app_group';

/// Single key holding the whole snapshot, so both platforms read one string.
const String todayWidgetDataKey = 'today_widget_json';
const String nextClassWidgetAndroidName = 'NextClassWidgetProvider';
const String nextClassWidgetIOSName = 'NextClassWidget';
const String nextClassWidgetDataKey = 'next_class_widget_json';
const String _nextClassWidgetCacheKey = 'next_class_widget_cache';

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
    await pushNextClassWidget(schedule: schedule, loggedIn: message.isEmpty);
  } catch (e) {
    if (kDebugMode) {
      debugPrint('[student_portal/widget] update failed: ${e.runtimeType}');
    }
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
  } catch (error) {
    if (kDebugMode) {
      debugPrint(
        '[student_portal/widget] next-class update failed: ${error.runtimeType}',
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
        '[student_portal/widget] offline next-class update failed: '
        '${error.runtimeType}',
      );
    }
  }
}

/// Called on logout so the widget stops showing another user's schedule.
Future<void> clearTodayWidget() async {
  final l10n = await _l10n();
  await pushTodayWidget(
    schedule: const [],
    todayWeekday: 0,
    message: l10n.widgetLoginPrompt,
  );
}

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

/// Re-exports from [lib/integration/launcher/today_widget_sync.dart] to maintain
/// backward compatibility with callers that import this file.
export '../../integration/launcher/today_widget_sync.dart'
    show
        pushTodayWidget,
        pushNextClassWidget,
        markNextClassWidgetOffline,
        clearTodayWidget,
        initializeTodayWidgetBackgroundRefresh,
        synchronizeTodayWidgetBackgroundRefresh,
        todayWidgetCallbackDispatcher,
        todayWidgetAndroidName,
        todayWidgetIOSName,
        todayWidgetAppGroupId,
        todayWidgetDataKey,
        nextClassWidgetAndroidName,
        nextClassWidgetIOSName,
        nextClassWidgetDataKey;

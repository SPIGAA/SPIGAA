/// UI preferences and navigation state.
///
/// Owns persisted appearance settings and the home shell's selected tab.
/// Pure-Dart (no Flutter UI imports except `material_ui` for `ThemeMode` and `AppThemeColor`).
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:spigaa/core/navigation.dart';
import 'package:spigaa/app/theme.dart';

enum UIPreferenceOperation {
  loadThemeMode,
  saveThemeMode,
  loadThemeColor,
  saveThemeColor,
  loadLocalePreference,
  saveLocalePreference,
}

/// Light/dark preference; [ThemeMode.system] (the default) follows the OS.
class UIState extends ChangeNotifier {
  UIState();

  static const _kThemeMode = 'theme_mode';
  static const _kThemeColor = 'theme_color';
  static const _kLocale = 'locale';

  final Map<UIPreferenceOperation, Object> _preferenceErrors = {};

  Map<UIPreferenceOperation, Object> get preferenceErrors =>
      Map.unmodifiable(_preferenceErrors);

  void _recordPreferenceError(UIPreferenceOperation operation, Object error) {
    _preferenceErrors[operation] = error;
    if (kDebugMode) {
      debugPrint(
        '${operation.name}: preference operation failed (${error.runtimeType})',
      );
    }
    notifyListeners();
  }

  bool _clearPreferenceError(UIPreferenceOperation operation) =>
      _preferenceErrors.remove(operation) != null;

  Future<void> _saveStringPreference(
    UIPreferenceOperation operation,
    String key,
    String value,
  ) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = await prefs.setString(key, value);
      if (!saved) {
        throw StateError('${operation.name} was not saved.');
      }
    } catch (error) {
      _recordPreferenceError(operation, error);
      return;
    }
    if (_clearPreferenceError(operation)) notifyListeners();
  }

  ThemeMode _themeMode = ThemeMode.system;
  ThemeMode get themeMode => _themeMode;

  AppThemeColor _themeColor = AppThemeColor.green;
  AppThemeColor get themeColor => _themeColor;

  /// Explicit language choice; null follows the device's preferred locale.
  Locale? _localePreference;
  Locale? get localePreference => _localePreference;

  set localePreference(Locale? locale) {
    _localePreference = locale;
    notifyListeners();
    unawaited(
      _saveStringPreference(
        UIPreferenceOperation.saveLocalePreference,
        _kLocale,
        locale?.languageCode ?? 'system',
      ),
    );
  }

  /// Home destination selected by the app and Android widget launch intents.
  int _homeTabIndex = 0;
  int get homeTabIndex => _homeTabIndex;

  /// Reads the persisted appearance preference (safe to call at startup).
  Future<void> loadThemeMode() async {
    ThemeMode mode;
    try {
      final prefs = await SharedPreferences.getInstance();
      mode = ThemeMode.values.firstWhere(
        (m) => m.name == prefs.getString(_kThemeMode),
        orElse: () => ThemeMode.system,
      );
    } catch (error) {
      _recordPreferenceError(UIPreferenceOperation.loadThemeMode, error);
      return;
    }
    _themeMode = mode;
    _preferenceErrors.remove(UIPreferenceOperation.loadThemeMode);
    notifyListeners();
  }

  /// Switches between system/light/dark and persists the choice.
  Future<void> setThemeMode(ThemeMode mode) async {
    _themeMode = mode;
    notifyListeners();
    await _saveStringPreference(
      UIPreferenceOperation.saveThemeMode,
      _kThemeMode,
      mode.name,
    );
  }

  /// Reads the persisted accent color preference (safe to call at startup).
  Future<void> loadThemeColor() async {
    AppThemeColor color;
    try {
      final prefs = await SharedPreferences.getInstance();
      color = AppThemeColor.values.firstWhere(
        (color) => color.name == prefs.getString(_kThemeColor),
        orElse: () => AppThemeColor.green,
      );
    } catch (error) {
      _recordPreferenceError(UIPreferenceOperation.loadThemeColor, error);
      return;
    }
    _themeColor = color;
    _preferenceErrors.remove(UIPreferenceOperation.loadThemeColor);
    notifyListeners();
  }

  /// Selects and persists the accent color.
  Future<void> setThemeColor(AppThemeColor color) async {
    _themeColor = color;
    notifyListeners();
    await _saveStringPreference(
      UIPreferenceOperation.saveThemeColor,
      _kThemeColor,
      color.name,
    );
  }

  /// Reads the persisted language preference. Missing/unknown values keep the
  /// app on system locale selection.
  Future<void> loadLocalePreference() async {
    Locale? locale;
    try {
      final prefs = await SharedPreferences.getInstance();
      final languageCode = prefs.getString(_kLocale);
      locale = switch (languageCode) {
        'pt' => const Locale('pt'),
        'en' => const Locale('en'),
        _ => null,
      };
    } catch (error) {
      _recordPreferenceError(UIPreferenceOperation.loadLocalePreference, error);
      return;
    }
    _localePreference = locale;
    _preferenceErrors.remove(UIPreferenceOperation.loadLocalePreference);
    notifyListeners();
  }

  /// Selects Portuguese, English, or null to follow the device locale.
  Future<void> setLocalePreference(Locale? locale) async {
    final supported = switch (locale?.languageCode) {
      'pt' => const Locale('pt'),
      'en' => const Locale('en'),
      _ => null,
    };
    _localePreference = supported;
    notifyListeners();
    await _saveStringPreference(
      UIPreferenceOperation.saveLocalePreference,
      _kLocale,
      supported?.languageCode ?? 'system',
    );
  }

  /// Selects the home shell tab, validating against the tab count.
  void selectHomeTab(int index) {
    if (index < 0 || index >= HomeTabs.count || _homeTabIndex == index) return;
    _homeTabIndex = index;
    notifyListeners();
  }

  /// Resets navigation state (called on logout).
  void resetNavigation() {
    if (_homeTabIndex != 0) {
      _homeTabIndex = 0;
      notifyListeners();
    }
  }
}

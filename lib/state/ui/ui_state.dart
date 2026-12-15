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

/// Light/dark preference; [ThemeMode.system] (the default) follows the OS.
class UIState extends ChangeNotifier {
  UIState();

  static const _kThemeMode = 'theme_mode';
  static const _kThemeColor = 'theme_color';
  static const _kLocale = 'locale';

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
    unawaited((() async {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(_kLocale, locale?.languageCode ?? 'system');
      } catch (e) {
        if (kDebugMode) debugPrint('setLocalePreference: could not save preference (${e.runtimeType})');
      }
    })());
  }

  /// Home destination selected by the app and Android widget launch intents.
  int _homeTabIndex = 0;
  int get homeTabIndex => _homeTabIndex;

  /// Reads the persisted appearance preference (safe to call at startup).
  Future<void> loadThemeMode() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      _themeMode = ThemeMode.values.firstWhere(
        (m) => m.name == prefs.getString(_kThemeMode),
        orElse: () => ThemeMode.system,
      );
      notifyListeners();
    } catch (e) {
      if (kDebugMode) debugPrint('loadThemeMode: could not read preference (${e.runtimeType})');
    }
  }

  /// Switches between system/light/dark and persists the choice.
  Future<void> setThemeMode(ThemeMode mode) async {
    _themeMode = mode;
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_kThemeMode, mode.name);
    } catch (e) {
      if (kDebugMode) debugPrint('setThemeMode: could not save preference (${e.runtimeType})');
    }
  }

  /// Reads the persisted accent color preference (safe to call at startup).
  Future<void> loadThemeColor() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      _themeColor = AppThemeColor.values.firstWhere(
        (color) => color.name == prefs.getString(_kThemeColor),
        orElse: () => AppThemeColor.green,
      );
      notifyListeners();
    } catch (e) {
      if (kDebugMode) debugPrint('loadThemeColor: could not read preference (${e.runtimeType})');
    }
  }

  /// Selects and persists the accent color.
  Future<void> setThemeColor(AppThemeColor color) async {
    _themeColor = color;
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_kThemeColor, color.name);
    } catch (e) {
      if (kDebugMode) debugPrint('setThemeColor: could not save preference (${e.runtimeType})');
    }
  }

  /// Reads the persisted language preference. Missing/unknown values keep the
  /// app on system locale selection.
  Future<void> loadLocalePreference() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final languageCode = prefs.getString(_kLocale);
      _localePreference = switch (languageCode) {
        'pt' => const Locale('pt'),
        'en' => const Locale('en'),
        _ => null,
      };
      notifyListeners();
    } catch (e) {
      if (kDebugMode) debugPrint('loadLocalePreference: could not read preference (${e.runtimeType})');
    }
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
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_kLocale, supported?.languageCode ?? 'system');
    } catch (e) {
      if (kDebugMode) debugPrint('setLocalePreference: could not save preference (${e.runtimeType})');
    }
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
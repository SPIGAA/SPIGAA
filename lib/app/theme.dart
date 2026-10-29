/// Neutral Material 3 themes for the app.
///
/// A single neutral seed generates both schemes, so dark mode is the tonal
/// counterpart of light mode instead of a hand-tuned palette.
library;

import 'package:flutter/material.dart';

const Color kSeedColor = Color(0xFF526A91);

abstract final class AppTheme {
  static final ThemeData light = _build(Brightness.light);
  static final ThemeData dark = _build(Brightness.dark);

  static ThemeData _build(Brightness brightness) {
    final scheme = ColorScheme.fromSeed(
      seedColor: kSeedColor,
      brightness: brightness,
    );
    return ThemeData(
      useMaterial3: true,
      brightness: brightness,
      colorScheme: scheme,
      inputDecorationTheme: const InputDecorationTheme(
        border: OutlineInputBorder(),
      ),
      // Readable in both modes: M3's inverseSurface is light in dark mode,
      // which would put dark text on a fixed error background.
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        contentTextStyle: TextStyle(color: scheme.onInverseSurface),
      ),
    );
  }
}

/// Material 3 themes generated from the selected accent color.
///
/// A single seed generates both schemes, so dark mode is the tonal
/// counterpart of light mode instead of a hand-tuned palette.
library;

import 'package:material_ui/material_ui.dart';

const Color kSeedColor = Color(0xFF2E7D32);

enum AppThemeColor { green, blue, purple, orange, red, teal, pink, indigo }

extension AppThemeColorSeed on AppThemeColor {
  Color get seedColor => switch (this) {
    AppThemeColor.green => kSeedColor,
    AppThemeColor.blue => const Color(0xFF526A91),
    AppThemeColor.purple => const Color(0xFF6750A4),
    AppThemeColor.orange => const Color(0xFFB85C00),
    AppThemeColor.red => const Color(0xFFB3261E),
    AppThemeColor.teal => const Color(0xFF006A60),
    AppThemeColor.pink => const Color(0xFFE91E63),
    AppThemeColor.indigo => const Color(0xFF3F51B5),
  };
}

abstract final class AppTheme {
  static final Map<AppThemeColor, ThemeData> _lightThemes = {
    for (final color in AppThemeColor.values)
      color: _build(Brightness.light, color),
  };
  static final Map<AppThemeColor, ThemeData> _darkThemes = {
    for (final color in AppThemeColor.values)
      color: _build(Brightness.dark, color),
  };

  static final ThemeData light = lightFor(AppThemeColor.green);
  static final ThemeData dark = darkFor(AppThemeColor.green);

  static ThemeData lightFor(AppThemeColor color) => _lightThemes[color]!;

  static ThemeData darkFor(AppThemeColor color) => _darkThemes[color]!;

  static ThemeData _build(Brightness brightness, AppThemeColor color) {
    final scheme = ColorScheme.fromSeed(
      seedColor: color.seedColor,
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

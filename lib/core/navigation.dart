/// Indexes of the home shell's top-level destinations.
///
/// `HomeShell`'s destination list, `IndexedStack` children, and the screens
/// that need to know whether they are selected all use these constants so the
/// order cannot drift.
library;

/// Indexes of the home shell's top-level destinations.
///
/// `HomeShell`'s destination list, `IndexedStack` children, and the screens
/// that need to know whether they are selected all use these constants so the
/// order cannot drift.
abstract final class HomeTabs {
  static const int overview = 0;
  static const int schedule = 1;
  static const int grades = 2;
  static const int attendance = 3;
  static const int courses = 4;

  /// Number of destinations; [AppState.selectHomeTab] validates against it.
  static const int count = 5;
}

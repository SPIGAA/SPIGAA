/// Scope that provides the dynamic bottom navigation bar clearance.
///
/// In compact (phone) mode this equals the floating pill height + bottom inset.
/// In desktop/tablet mode (NavigationRail) this is 0.
library;

import 'package:flutter/widgets.dart';

/// Scope that provides the dynamic bottom navigation bar clearance.
///
/// In compact (phone) mode this equals the floating pill height + bottom inset.
/// In desktop/tablet mode (NavigationRail) this is 0.
class BottomBarClearanceScope extends InheritedNotifier<ValueNotifier<double>> {
  const BottomBarClearanceScope({
    super.key,
    required super.notifier,
    required super.child,
  });

  static double of(BuildContext context) {
    final scope = context
        .dependOnInheritedWidgetOfExactType<BottomBarClearanceScope>();
    return scope?.notifier?.value ?? 0.0;
  }
}

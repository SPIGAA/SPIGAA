import 'package:material_ui/material_ui.dart';

/// Thin rounded progress bar shown while classic data loads.
///
/// Shared by the Grades loading snackbar and the Attendance summary so both
/// screens use the same indicator.
class LoadProgressBar extends StatelessWidget {
  const LoadProgressBar({super.key, required this.value});

  /// Completed fraction in `0..1`, or null for an indeterminate bar.
  final double? value;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return LinearProgressIndicator(
      value: value,
      minHeight: 4,
      borderRadius: BorderRadius.circular(4),
      color: scheme.inversePrimary,
      backgroundColor: scheme.onInverseSurface.withValues(alpha: 0.2),
    );
  }
}

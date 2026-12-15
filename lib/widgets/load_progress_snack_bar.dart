import 'package:material_ui/material_ui.dart';

import 'package:spigaa/widgets/load_progress_bar.dart';

/// Content for a long-lived snackbar that reports loading progress.
///
/// Shared by the Grades and Attendance screens so their loading feedback looks
/// the same: a bold title, a status line, and the thin progress bar.
class LoadProgressSnackBar extends StatelessWidget {
  const LoadProgressSnackBar({
    super.key,
    required this.title,
    required this.label,
    required this.value,
  });

  final String title;
  final String label;

  /// Completed fraction in `0..1`, or null for an indeterminate bar.
  final double? value;

  @override
  Widget build(BuildContext context) {
    final baseStyle = DefaultTextStyle.of(context).style;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title, style: baseStyle.copyWith(fontWeight: FontWeight.w600)),
        const SizedBox(height: 2),
        Text(label, style: baseStyle),
        const SizedBox(height: 8),
        LoadProgressBar(value: value),
      ],
    );
  }
}

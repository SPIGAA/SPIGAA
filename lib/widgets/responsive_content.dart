import 'dart:math' as math;

import 'package:flutter/widgets.dart';

/// Centers page content and prevents it from stretching excessively on wide
/// windows. On narrow layouts, the child keeps the full available width.
class ResponsiveContent extends StatelessWidget {
  const ResponsiveContent({
    super.key,
    required this.child,
    this.maxWidth = 960,
  });

  final Widget child;
  final double maxWidth;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final width = constraints.maxWidth.isFinite
          ? math.min(constraints.maxWidth, maxWidth)
          : maxWidth;
      return Align(
        alignment: Alignment.topCenter,
        child: SizedBox(width: width, child: child),
      );
    },
  );
}

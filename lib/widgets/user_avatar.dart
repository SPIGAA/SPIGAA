import 'package:material_ui/material_ui.dart';

/// Circular avatar showing the classic-site photo (cookie-less `verFoto`
/// id+key URL) when the site is linked, over a caller-provided fallback
/// (letter or icon) that stays visible while the image loads or when the
/// capability token no longer resolves.
///
/// Shared by Profile (letter fallback) and Home's AppBar (person icon),
/// so both places behave identically on load/error.
class UserAvatar extends StatelessWidget {
  const UserAvatar({
    super.key,
    required this.photoUrl,
    this.radius = 20,
    this.child,
  });

  /// verFoto URL extracted by the classic link; null when not linked.
  final String? photoUrl;

  final double radius;

  /// Fallback drawn underneath the photo.
  final Widget? child;

  @override
  Widget build(BuildContext context) {
    final hasPhoto = photoUrl != null;
    return CircleAvatar(
      radius: radius,
      backgroundColor: Theme.of(context).colorScheme.primaryContainer,
      foregroundImage: hasPhoto ? NetworkImage(photoUrl!) : null,
      // Swallow load/stale-token errors: the [child] fallback stays visible
      // and a re-link refreshes the URL.
      onForegroundImageError: hasPhoto ? (exception, stack) {} : null,
      child: child,
    );
  }
}

import 'package:material_ui/material_ui.dart';

import 'package:spigaa/app/l10n.dart';

/// Coloured card showing a success/failure message, with an optional
/// technical-details expander for the raw cause (also in logcat).
///
/// Shared (used by login; reusable anywhere a status banner is needed).
class StatusBanner extends StatelessWidget {
  const StatusBanner({
    super.key,
    required this.icon,
    required this.color,
    required this.title,
    required this.body,
    this.detail = '',
    this.showDetail = false,
    this.onToggleDetail,
  });

  final IconData icon;
  final Color color;
  final String title;
  final String body;
  final String detail;
  final bool showDetail;
  final VoidCallback? onToggleDetail;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: .08),
        border: Border.all(color: color.withValues(alpha: .5)),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, color: color, size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  title,
                  style: theme.textTheme.titleSmall?.copyWith(
                    color: color,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(body, style: theme.textTheme.bodySmall),
          if (detail.isNotEmpty && onToggleDetail != null) ...[
            const SizedBox(height: 6),
            InkWell(
              onTap: onToggleDetail,
              child: Text(
                showDetail ? l10n.detailsHide : l10n.detailsShow,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: color,
                  decoration: TextDecoration.underline,
                ),
              ),
            ),
            if (showDetail) ...[
              const SizedBox(height: 6),
              SelectableText(
                detail,
                style: theme.textTheme.labelSmall?.copyWith(
                  fontFamily: 'monospace',
                ),
              ),
              const SizedBox(height: 4),
              Text(
                l10n.detailsLogcat,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ],
        ],
      ),
    );
  }
}

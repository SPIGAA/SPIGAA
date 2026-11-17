import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../app/l10n.dart';
import '../../models.dart';

/// One portal-news entry: title + description preview, opening either an
/// external link (when the snippet has one) or a sheet with the embedded
/// full text — the portal's `fcontent` boxes carry the whole story inline.
class NewsTile extends StatelessWidget {
  const NewsTile({super.key, required this.item});

  final PortalNews item;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    return InkWell(
      onTap: () => showNewsDetailSheet(context, item),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (item.coordination)
              Text(
                l10n.newsCoordination,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: theme.colorScheme.primary,
                ),
              ),
            Text(item.title, style: theme.textTheme.titleSmall),
            if (item.description.isNotEmpty) ...[
              const SizedBox(height: 2),
              Text(
                item.description,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Bottom sheet with the full news text and, when present, an external
/// "open link" button.
void showNewsDetailSheet(BuildContext context, PortalNews item) {
  final l10n = context.l10n;
  final theme = Theme.of(context);

  showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    builder: (sheetContext) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(24, 0, 24, 16),
        child: ListView(
          shrinkWrap: true,
          children: [
            if (item.coordination)
              Text(
                l10n.newsCoordination,
                style: theme.textTheme.labelMedium?.copyWith(
                  color: theme.colorScheme.primary,
                ),
              ),
            const SizedBox(height: 4),
            Text(item.title, style: theme.textTheme.titleMedium),
            if (item.description.isNotEmpty) ...[
              const SizedBox(height: 12),
              Text(item.description, style: theme.textTheme.bodyMedium),
            ],
            if (item.link != null) ...[
              const SizedBox(height: 16),
              FilledButton.icon(
                onPressed: () => _openLink(sheetContext, item.link!),
                icon: const Icon(Icons.open_in_new),
                label: Text(l10n.newsOpenLink),
              ),
            ],
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                onPressed: () => Navigator.pop(sheetContext),
                child: Text(l10n.dialogCancel),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

Future<void> _openLink(BuildContext context, Uri uri) async {
  final l10n = context.l10n;
  try {
    final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!ok && context.mounted) _snack(context, l10n.newsLinkError);
  } catch (_) {
    if (context.mounted) _snack(context, l10n.newsLinkError);
  }
}

void _snack(BuildContext context, String message) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(message)));
}

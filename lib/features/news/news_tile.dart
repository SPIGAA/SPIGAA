import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../app/l10n.dart';
import '../../data/classic/classic.dart';
import '../../data/sync/classic_operation_runner.dart';
import '../../models.dart';
import '../../widgets/empty_state_card.dart';
import '../classic/classic_error_text.dart';

/// One portal-news entry: title + truncated description preview, opening a
/// sheet with the full text from the site's `viewNoticia.jsf` endpoint.
class NewsTile extends StatelessWidget {
  const NewsTile({
    super.key,
    required this.item,
    required this.api,
    required this.runner,
  });

  final PortalNews item;
  final ClassicApi api;

  /// Runner of the shared queue; the detail read is one logical operation.
  final ClassicOperationRunner runner;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    return InkWell(
      onTap: () => showNewsDetailSheet(context, item, api, runner),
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

/// Bottom sheet with the full news story, fetched on first build.
void showNewsDetailSheet(
  BuildContext context,
  PortalNews item,
  ClassicApi api,
  ClassicOperationRunner runner,
) {
  showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (_) => _NewsDetailSheet(item: item, api: api, runner: runner),
  );
}

class _NewsDetailSheet extends StatefulWidget {
  const _NewsDetailSheet({
    required this.item,
    required this.api,
    required this.runner,
  });

  final PortalNews item;
  final ClassicApi api;

  /// Runner of the shared queue; the detail read is one logical operation.
  final ClassicOperationRunner runner;

  @override
  State<_NewsDetailSheet> createState() => _NewsDetailSheetState();
}

class _NewsDetailSheetState extends State<_NewsDetailSheet> {
  late Future<PortalNewsDetail?> _detail;

  @override
  void initState() {
    super.initState();
    _detail = _load();
  }

  void _retry() {
    setState(() {
      _detail = _load();
    });
  }

  /// Loads the story through the shared queue.
  ///
  /// A skipped operation (session transition, poisoned transport) resolves
  /// with null: the sheet shows nothing instead of an error it cannot fix.
  Future<PortalNewsDetail?> _load() async {
    final outcome = await widget.runner.run<PortalNewsDetail>(
      label: 'news-detail',
      isStale: () => !mounted,
      body: (token) => widget.api.portalNewsDetail(widget.item),
    );
    return outcome.value;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(24, 0, 24, 16),
        child: FutureBuilder<PortalNewsDetail?>(
          future: _detail,
          builder: (context, snapshot) {
            if (snapshot.connectionState != ConnectionState.done) {
              return const Padding(
                padding: EdgeInsets.symmetric(vertical: 32),
                child: Center(child: CircularProgressIndicator()),
              );
            }

            final List<Widget> body;
            if (snapshot.hasError) {
              body = [
                const SizedBox(height: 12),
                EmptyStateCard(classicErrorText(snapshot.error!, l10n)),
                const SizedBox(height: 16),
                FilledButton.tonal(
                  onPressed: _retry,
                  child: Text(l10n.retryButton),
                ),
              ];
            } else {
              final detail = snapshot.data;
              if (detail == null) {
                // The load was skipped: there is nothing to show.
                body = const [];
              } else {
                body = [
                  if (detail.dateText != null && detail.dateText!.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 12),
                      child: Text(
                        detail.dateText!,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  const SizedBox(height: 12),
                  Text(detail.content, style: theme.textTheme.bodyMedium),
                  if (detail.link != null) ...[
                    const SizedBox(height: 16),
                    FilledButton.icon(
                      onPressed: () => _openLink(context, detail.link!),
                      icon: const Icon(Icons.open_in_new),
                      label: Text(l10n.newsOpenLink),
                    ),
                  ],
                ];
              }
            }

            return ListView(
              shrinkWrap: true,
              children: [
                if (widget.item.coordination)
                  Text(
                    l10n.newsCoordination,
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: theme.colorScheme.primary,
                    ),
                  ),
                const SizedBox(height: 4),
                Text(widget.item.title, style: theme.textTheme.titleMedium),
                ...body,
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: Text(l10n.dialogCancel),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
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

import 'package:material_ui/material_ui.dart';

import '../../app/l10n.dart';
import '../../data/classic/classic.dart';
import '../../state/app_state.dart';
import '../classic/classic_data_controller.dart';
import '../classic/classic_error_text.dart';
import '../classic/classic_link_screen.dart';
import 'news_screen.dart';
import 'news_tile.dart';

/// Home news card: the portal's embedded news boxes (institutional +
/// coordination), up to five entries with "see all".
///
/// Hidden while the SIGAA isn't linked — the card only appears once
/// there is something to show (or to fix: error/relink states render inside
/// the card so the feature is self-explanatory).
class PortalNewsCard extends StatefulWidget {
  const PortalNewsCard({super.key, required this.state});

  final AppState state;

  @override
  State<PortalNewsCard> createState() => _PortalNewsCardState();
}

class _PortalNewsCardState extends State<PortalNewsCard> {
  static const int _previewCount = 5;

  /// Detail reads for tapped news items still go through the API; the list
  /// itself is owned by the app-wide controller.
  late final ClassicApi _api = ClassicApi(widget.state.classicSource);

  late bool _lastLinked = widget.state.classicLinked;

  @override
  void initState() {
    super.initState();
    widget.state.addListener(_onStateChanged);
    widget.state.classicContent.addListener(_onContentChanged);
    // Deferred: starting a fresh fetch notifies the shared controller, which
    // may otherwise rebuild an already-mounted sibling card mid-build.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (widget.state.classicLinked) {
        widget.state.classicContent.ensureNews();
      }
    });
  }

  @override
  void dispose() {
    widget.state.removeListener(_onStateChanged);
    widget.state.classicContent.removeListener(_onContentChanged);
    super.dispose();
  }

  /// Reloads through the controller after link/session transitions. `ensure`
  /// is idempotent, so an already loaded or in-flight slot is untouched.
  void _onStateChanged() {
    if (!mounted) return;
    final linked = widget.state.classicLinked;
    final linkedChanged = linked != _lastLinked;
    _lastLinked = linked;
    if (linkedChanged || linked) setState(() {});
    if (linked) widget.state.classicContent.ensureNews();
  }

  void _onContentChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _refresh() {
    if (!widget.state.classicLinked) return Future<void>.value();
    return widget.state.classicContent.refreshNews();
  }

  /// A session that the transport already reports as needing a re-link wins
  /// over stale controller data, matching the previous card behaviour.
  Object? _error() {
    final controller = widget.state.classicContent;
    if (controller.news == null &&
        widget.state.classicData.status == ClassicDataStatus.needsRelink) {
      return const ClassicNeedsRelinkException();
    }
    return controller.newsError;
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.state.classicLinked) return const SizedBox.shrink();

    final theme = Theme.of(context);
    final l10n = context.l10n;
    final items = widget.state.classicContent.news;

    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    l10n.newsCardTitle,
                    style: theme.textTheme.titleSmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
                if (items != null && items.isNotEmpty)
                  TextButton(
                    onPressed: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => NewsScreen(state: widget.state),
                      ),
                    ),
                    child: Text(l10n.newsSeeAll),
                  ),
              ],
            ),
            ..._content(l10n),
          ],
        ),
      ),
    );
  }

  List<Widget> _content(AppLocalizations l10n) {
    final error = _error();
    final items = widget.state.classicContent.news;
    if (error != null && items == null) {
      final relink = classicNeedsRelink(error);
      return [
        Text(
          classicErrorText(error, l10n),
          style: Theme.of(context).textTheme.bodySmall,
        ),
        Align(
          alignment: Alignment.centerRight,
          child: TextButton(
            onPressed: relink
                ? () => Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => ClassicLinkScreen(state: widget.state),
                    ),
                  )
                : _refresh,
            child: Text(relink ? l10n.classicLinkButton : l10n.retryButton),
          ),
        ),
      ];
    }

    if (items == null) {
      return const [
        Padding(
          padding: EdgeInsets.symmetric(vertical: 12),
          child: Center(
            heightFactor: 1,
            child: SizedBox(
              width: 24,
              height: 24,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          ),
        ),
      ];
    }
    if (items.isEmpty) {
      return [
        if (error != null || widget.state.classicContent.newsCacheIsStale)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(
              (Localizations.localeOf(context).languageCode == 'en'
                  ? (error != null
                        ? 'Showing saved data; SIGAA could not be refreshed.'
                        : 'Showing saved data; it may be out of date.')
                  : (error != null
                        ? 'Exibindo dados salvos; não foi possível atualizar o SIGAA.'
                        : 'Exibindo dados salvos; eles podem estar desatualizados.')),
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Text(
            l10n.newsEmpty,
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ),
      ];
    }

    final shown = items.take(_previewCount).toList(growable: false);
    return [
      if (error != null || widget.state.classicContent.newsCacheIsStale)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Text(
            (Localizations.localeOf(context).languageCode == 'en'
                ? (error != null
                      ? 'Showing saved data; SIGAA could not be refreshed.'
                      : 'Showing saved data; it may be out of date.')
                : (error != null
                      ? 'Exibindo dados salvos; não foi possível atualizar o SIGAA.'
                      : 'Exibindo dados salvos; eles podem estar desatualizados.')),
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ),
      for (var i = 0; i < shown.length; i++) ...[
        if (i > 0) const Divider(height: 8),
        NewsTile(item: shown[i], api: _api),
      ],
      const SizedBox(height: 4),
    ];
  }
}

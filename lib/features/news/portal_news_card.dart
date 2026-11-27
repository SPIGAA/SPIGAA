import 'package:material_ui/material_ui.dart';

import '../../app/l10n.dart';
import '../../data/logging.dart';
import '../../data/classic/classic.dart';
import '../../models.dart';
import '../../state/app_state.dart';
import '../classic/classic_data_controller.dart';
import '../classic/classic_error_text.dart';
import '../classic/classic_link_screen.dart';
import 'news_screen.dart';
import 'news_tile.dart';

/// Home news card: the portal's embedded news boxes (institutional +
/// coordination), up to five entries with "see all".
///
/// Hidden while the classic site isn't linked — the card only appears once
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

  late final ClassicApi _api = ClassicApi(widget.state.classicSource);

  List<PortalNews>? _items;
  Object? _error;
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    widget.state.addListener(_onStateChanged);
    _load();
  }

  @override
  void dispose() {
    widget.state.removeListener(_onStateChanged);
    super.dispose();
  }

  /// Loads once the site is linked (and retries after link/warm-up changes).
  void _onStateChanged() {
    if (widget.state.classicLinked &&
        widget.state.classicData.status == ClassicDataStatus.needsRelink) {
      if (_error is! ClassicNeedsRelinkException || _loading) {
        setState(() {
          _error = const ClassicNeedsRelinkException();
          _loading = false;
        });
      }
      return;
    }

    if (widget.state.classicLinked &&
        _items == null &&
        !_loading &&
        (_error == null || _error is ClassicNeedsRelinkException)) {
      _load();
    }
  }

  Future<void> _load() async {
    if (!widget.state.classicLinked) return;
    appLog(
      'portal news card load started '
      '(classicData=${widget.state.classicData.status.name})',
    );
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final items = await _api.portalNews();
      if (!mounted) return;
      setState(() {
        _items = items;
        _loading = false;
      });
      appLog('portal news card load completed (${items.length} items)');
    } catch (e) {
      appLog('portal news card load failed (${e.runtimeType})');
      if (!mounted) return;
      setState(() {
        _error = e;
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.state.classicLinked) return const SizedBox.shrink();

    final theme = Theme.of(context);
    final l10n = context.l10n;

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
                if (_items != null && _items!.isNotEmpty)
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
    final error = _error;
    if (error != null) {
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
                : _load,
            child: Text(relink ? l10n.classicLinkButton : l10n.retryButton),
          ),
        ),
      ];
    }

    final items = _items;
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
      for (var i = 0; i < shown.length; i++) ...[
        if (i > 0) const Divider(height: 8),
        NewsTile(item: shown[i], api: _api),
      ],
      const SizedBox(height: 4),
    ];
  }
}

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:spigaa/app/l10n.dart';
import 'package:spigaa/core/contracts/classic_status.dart';
import 'package:spigaa/data/classic/classic.dart';
import 'package:spigaa/features/classic/classic_error_text.dart';
import 'package:spigaa/features/classic/classic_link_screen.dart';
import 'package:spigaa/features/news/news_tile.dart';
import 'package:spigaa/models.dart';
import 'package:spigaa/state/app_state.dart';
import 'package:spigaa/widgets/classic_link_prompt.dart';
import 'package:spigaa/widgets/empty_state_card.dart';
import 'package:spigaa/widgets/responsive_content.dart';

/// All portal news (the Home card previews five).
class NewsScreen extends StatefulWidget {
  const NewsScreen({super.key, required this.state});

  final AppState state;

  @override
  State<NewsScreen> createState() => _NewsScreenState();
}

class _NewsScreenState extends State<NewsScreen> {
  late final ClassicApi _api = ClassicApi(widget.state.classicSource);

  List<PortalNews>? _items;
  Object? _error;
  late bool _wasClassicLinked;
  late bool _wasClassicReady;
  bool _pendingLinkLoad = false;

  @override
  void initState() {
    super.initState();
    _wasClassicLinked = widget.state.classicLinked;
    _wasClassicReady =
        widget.state.classicData.status == ClassicDataStatus.ready;
    widget.state.addListener(_onStateChanged);
    unawaited(_load());
  }

  @override
  void dispose() {
    widget.state.removeListener(_onStateChanged);
    super.dispose();
  }

  Future<void> _onStateChanged() async {
    final linked = widget.state.classicLinked;
    final justLinked = linked && !_wasClassicLinked;
    final sourceReady =
        widget.state.classicData.status == ClassicDataStatus.ready;
    final becameReady = sourceReady && !_wasClassicReady;
    _wasClassicLinked = linked;
    _wasClassicReady = sourceReady;
    if (!linked) {
      _pendingLinkLoad = false;
      return;
    }
    if (justLinked && !sourceReady) _pendingLinkLoad = true;
    if (sourceReady &&
        (justLinked || _pendingLinkLoad || (becameReady && _error != null))) {
      _pendingLinkLoad = false;
      await _load();
    }
  }

  Future<void> _load() async {
    if (!widget.state.classicLinked) {
      setState(() {
        _items = null;
        _error = null;
      });
      return;
    }
    final startedBeforeReady =
        widget.state.classicData.status != ClassicDataStatus.ready;
    setState(() => _error = null);
    try {
      final items = await _api.portalNews();
      if (!mounted) return;
      setState(() => _items = items);
    } catch (e) {
      if (!mounted) return;
      if (startedBeforeReady &&
          widget.state.classicData.status == ClassicDataStatus.ready) {
        await _load();
        return;
      }
      setState(() => _error = e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Scaffold(
      appBar: AppBar(title: Text(l10n.newsCardTitle)),
      body: RefreshIndicator(
        onRefresh: _load,
        child: ResponsiveContent(maxWidth: 1000, child: _body(l10n)),
      ),
    );
  }

  Widget _body(AppLocalizations l10n) {
    if (!widget.state.classicLinked) {
      return ListView(
        padding: const EdgeInsets.all(16),
        children: [
          ClassicLinkPrompt(
            state: widget.state,
            message: l10n.newsUnlinked,
            onLinkPressed: () => Navigator.push(
              context,
              MaterialPageRoute<void>(
                builder: (_) => ClassicLinkScreen(state: widget.state),
              ),
            ),
          ),
        ],
      );
    }

    final error = _error;
    if (error != null && _items == null) {
      return ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (classicNeedsRelink(error))
            ClassicLinkPrompt(
              state: widget.state,
              message: classicErrorText(error, l10n),
              onLinkPressed: () => Navigator.push(
                context,
                MaterialPageRoute<void>(
                  builder: (_) => ClassicLinkScreen(state: widget.state),
                ),
              ),
            )
          else ...[
            EmptyStateCard(classicErrorText(error, l10n)),
            const SizedBox(height: 16),
            FilledButton.tonal(onPressed: _load, child: Text(l10n.retryButton)),
          ],
        ],
      );
    }

    final items = _items;
    if (items == null) {
      return ListView(
        children: const [
          SizedBox(
            height: 240,
            child: Center(child: CircularProgressIndicator()),
          ),
        ],
      );
    }
    if (items.isEmpty) {
      return ListView(
        padding: const EdgeInsets.all(16),
        children: [EmptyStateCard(l10n.newsEmpty)],
      );
    }

    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
      itemCount: items.length,
      separatorBuilder: (_, _) => const Divider(height: 8),
      itemBuilder: (context, index) => NewsTile(item: items[index], api: _api),
    );
  }
}

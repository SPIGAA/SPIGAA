import 'package:material_ui/material_ui.dart';

import '../../app/l10n.dart';
import '../../data/classic/classic.dart';
import '../../state/app_state.dart';
import '../../widgets/classic_link_prompt.dart';
import '../../widgets/empty_state_card.dart';
import '../../widgets/responsive_content.dart';
import '../classic/classic_data_controller.dart';
import '../classic/classic_error_text.dart';
import 'news_tile.dart';

/// All portal news (the Home card previews five). The list is served by the
/// same persistent cache/controller as the Home card; only opening a news
/// detail still performs its existing live SIGAA request.
class NewsScreen extends StatefulWidget {
  const NewsScreen({super.key, required this.state});

  final AppState state;

  @override
  State<NewsScreen> createState() => _NewsScreenState();
}

class _NewsScreenState extends State<NewsScreen> {
  late final ClassicApi _api = ClassicApi(widget.state.classicSource);

  @override
  void initState() {
    super.initState();
    widget.state.addListener(_onStateChanged);
    widget.state.classicContent.addListener(_onContentChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && widget.state.classicLinked) {
        widget.state.classicContent.ensureNews();
      }
    });
  }

  @override
  void didUpdateWidget(covariant NewsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.state == widget.state) return;
    oldWidget.state.removeListener(_onStateChanged);
    oldWidget.state.classicContent.removeListener(_onContentChanged);
    widget.state.addListener(_onStateChanged);
    widget.state.classicContent.addListener(_onContentChanged);
    if (widget.state.classicLinked) {
      widget.state.classicContent.ensureNews();
    }
  }

  @override
  void dispose() {
    widget.state.removeListener(_onStateChanged);
    widget.state.classicContent.removeListener(_onContentChanged);
    super.dispose();
  }

  void _onStateChanged() {
    if (!mounted) return;
    setState(() {});
    if (widget.state.classicLinked) {
      widget.state.classicContent.ensureNews();
    }
  }

  void _onContentChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _refresh() {
    if (!widget.state.classicLinked) return Future<void>.value();
    return widget.state.classicContent.refreshNews();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Scaffold(
      appBar: AppBar(title: Text(l10n.newsCardTitle)),
      body: RefreshIndicator(
        onRefresh: _refresh,
        child: ResponsiveContent(maxWidth: 1000, child: _body(l10n)),
      ),
    );
  }

  Widget _body(AppLocalizations l10n) {
    if (!widget.state.classicLinked) {
      return ListView(
        padding: const EdgeInsets.all(16),
        children: [
          ClassicLinkPrompt(state: widget.state, message: l10n.newsUnlinked),
        ],
      );
    }

    final content = widget.state.classicContent;
    final items = content.news;
    final error = content.newsError ??
        (items == null &&
                widget.state.classicData.status == ClassicDataStatus.needsRelink
            ? const ClassicNeedsRelinkException()
            : null);
    if (error != null && items == null) {
      return ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (classicNeedsRelink(error))
            ClassicLinkPrompt(
              state: widget.state,
              message: classicErrorText(error, l10n),
            )
          else ...[
            EmptyStateCard(classicErrorText(error, l10n)),
            const SizedBox(height: 16),
            FilledButton.tonal(
              onPressed: _refresh,
              child: Text(l10n.retryButton),
            ),
          ],
        ],
      );
    }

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

    final stale = error != null || content.newsCacheIsStale;
    final staleText = _staleMessage(
      context,
      refreshFailed: error != null,
    );
    if (items.isEmpty) {
      return ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (stale)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(staleText),
            ),
          EmptyStateCard(l10n.newsEmpty),
        ],
      );
    }

    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
      itemCount: items.length + (stale ? 1 : 0),
      separatorBuilder: (_, _) => const Divider(height: 8),
      itemBuilder: (context, index) {
        if (stale && index == 0) {
          return Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(staleText),
          );
        }
        final item = items[index - (stale ? 1 : 0)];
        return NewsTile(item: item, api: _api);
      },
    );
  }

  String _staleMessage(
    BuildContext context, {
    required bool refreshFailed,
  }) {
    final english = Localizations.localeOf(context).languageCode == 'en';
    if (english) {
      return refreshFailed
          ? 'Showing saved data; SIGAA could not be refreshed.'
          : 'Showing saved data; it may be out of date.';
    }
    return refreshFailed
        ? 'Exibindo dados salvos; não foi possível atualizar o SIGAA.'
        : 'Exibindo dados salvos; eles podem estar desatualizados.';
  }
}

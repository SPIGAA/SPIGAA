import 'package:material_ui/material_ui.dart';

import '../../app/l10n.dart';
import '../../data/classic/classic.dart';
import '../../data/sync/resource_spec.dart';
import '../../data/sync/classic_operation_queue.dart';
import '../../models.dart';
import '../../state/app_state.dart';
import '../../widgets/classic_link_prompt.dart';
import '../../widgets/empty_state_card.dart';
import '../../widgets/responsive_content.dart';
import '../../widgets/sync.dart';
import '../classic/classic_data_controller.dart';
import '../classic/classic_error_text.dart';
import 'news_tile.dart';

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

  void _onStateChanged() {
    if (widget.state.classicLinked &&
        widget.state.classicData.status == ClassicDataStatus.ready &&
        _error != null &&
        classicNeedsRelink(_error!)) {
      _load();
    }
  }

  Future<void> _load({
    ClassicOperationPriority priority = ClassicOperationPriority.foreground,
  }) async {
    if (!widget.state.classicLinked) {
      setState(() {
        _items = null;
        _error = null;
      });
      return;
    }
    setState(() => _error = null);
    try {
      final outcome = await widget.state.classicRunner.run<List<PortalNews>>(
        label: 'news-list',
        priority: priority,
        isStale: () => !mounted,
        body: (token) => _api.portalNews(),
      );
      if (!mounted || outcome.skipped) return;
      setState(() => _items = outcome.value!);
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.newsCardTitle),
        actions: [
          SyncStatusIndicator(
            state: widget.state.syncStateFor(ResourceCatalog.portalNews.id),
            onRetry: () => _load(priority: ClassicOperationPriority.user),
            retryTooltip: l10n.syncTapToRetry,
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: () => _load(priority: ClassicOperationPriority.user),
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

    final error = _error;
    if (error != null && _items == null) {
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
      itemBuilder: (context, index) => NewsTile(
        item: items[index],
        api: _api,
        runner: widget.state.classicRunner,
      ),
    );
  }
}

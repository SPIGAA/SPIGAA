import 'package:material_ui/material_ui.dart';
import 'package:html/dom.dart' hide Text;

import '../../app/l10n.dart';
import '../../data/classic/classic.dart';
import '../../data/sync/classic_operation_runner.dart';
import '../../models.dart';
import '../../state/app_state.dart';
import '../../widgets/empty_state_card.dart';
import '../classic/classic_error_text.dart';
import 'class_news_detail_screen.dart';

/// Class-news tab (source label: "Notícias"); each row opens a fetched detail page
/// through its own JSF command link.
class ClassNewsTab extends StatefulWidget {
  const ClassNewsTab({
    super.key,
    required this.api,
    required this.base,
    required this.state,
  });

  final ClassicApi api;
  final Document base;
  final AppState state;

  /// Runner of the shared queue; the tab's read is one logical operation.
  ClassicOperationRunner get runner => state.classicRunner;

  @override
  State<ClassNewsTab> createState() => _ClassNewsTabState();
}

class _ClassNewsTabState extends State<ClassNewsTab>
    with AutomaticKeepAliveClientMixin {
  List<CourseNews>? _newsItems;
  Object? _error;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _error = null);
    try {
      final outcome = await widget.runner.run<List<CourseNews>>(
        label: 'class-news',
        isStale: () => !mounted,
        body: (token) => widget.api.courseNews(widget.base),
      );
      if (!mounted || outcome.skipped) return;
      setState(() => _newsItems = outcome.value!);
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = e);
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final l10n = context.l10n;

    final error = _error;
    if (error != null) {
      return ListView(
        padding: const EdgeInsets.all(16),
        children: [
          EmptyStateCard(classicErrorText(error, l10n)),
          const SizedBox(height: 16),
          FilledButton.tonal(onPressed: _load, child: Text(l10n.retryButton)),
        ],
      );
    }
    final newsItems = _newsItems;
    if (newsItems == null) {
      return const Center(child: CircularProgressIndicator());
    }
    if (newsItems.isEmpty) {
      return ListView(
        padding: const EdgeInsets.all(16),
        children: [EmptyStateCard(l10n.classNewsEmpty)],
      );
    }
    return ListView.builder(
      padding: const EdgeInsets.symmetric(vertical: 8),
      itemCount: newsItems.length,
      itemBuilder: (context, index) {
        final newsItem = newsItems[index];
        return ListTile(
          title: Text(newsItem.title),
          subtitle: newsItem.dateText == null ? null : Text(newsItem.dateText!),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => Navigator.push(
            context,
            MaterialPageRoute(
              builder: (_) => ClassNewsDetailScreen(
                api: widget.api,
                newsItem: newsItem,
                runner: widget.runner,
              ),
            ),
          ),
        );
      },
    );
  }
}

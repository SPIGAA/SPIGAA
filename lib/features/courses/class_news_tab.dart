import 'dart:async';

import 'package:html/dom.dart' hide Text;
import 'package:material_ui/material_ui.dart';
import 'package:spigaa/app/l10n.dart';
import 'package:spigaa/data/classic/classic.dart';
import 'package:spigaa/features/classic/classic_error_text.dart';
import 'package:spigaa/features/courses/class_news_detail_screen.dart';
import 'package:spigaa/models.dart';
import 'package:spigaa/state/app_state.dart';
import 'package:spigaa/widgets/empty_state_card.dart';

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
    unawaited(_load());
  }

  Future<void> _load() async {
    setState(() => _error = null);
    try {
      final newsItems = await widget.api.courseNews(widget.base);
      if (!mounted) return;
      setState(() => _newsItems = newsItems);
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
            MaterialPageRoute<void>(
              builder: (_) =>
                  ClassNewsDetailScreen(api: widget.api, newsItem: newsItem),
            ),
          ),
        );
      },
    );
  }
}

import 'package:material_ui/material_ui.dart';

import '../../app/l10n.dart';
import '../../data/classic/classic.dart';
import '../../models.dart';
import '../../widgets/empty_state_card.dart';
import '../classic/classic_error_text.dart';
import 'class_news_detail_screen.dart';

/// Class-news tab (source label: "Notícias"); each row opens a fetched detail page
/// through its own JSF command link.
///
/// Data is loaded by the class-detail screen inside a single session lease.
class ClassNewsTab extends StatelessWidget {
  const ClassNewsTab({
    super.key,
    required this.api,
    required this.data,
    required this.error,
    required this.onRetry,
  });

  final ClassicApi api;
  final List<CourseNews>? data;
  final Object? error;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;

    final error = this.error;
    if (error != null) {
      return ListView(
        padding: const EdgeInsets.all(16),
        children: [
          EmptyStateCard(classicErrorText(error, l10n)),
          const SizedBox(height: 16),
          FilledButton.tonal(onPressed: onRetry, child: Text(l10n.retryButton)),
        ],
      );
    }
    final newsItems = data;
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
              builder: (_) =>
                  ClassNewsDetailScreen(api: api, newsItem: newsItem),
            ),
          ),
        );
      },
    );
  }
}

import 'package:material_ui/material_ui.dart';
import 'package:intl/intl.dart';

import '../../app/l10n.dart';
import '../../data/classic/classic.dart';
import '../../data/sync/classic_operation_runner.dart';
import '../../models.dart';
import '../../widgets/empty_state_card.dart';
import '../classic/classic_error_text.dart';

/// Full text of one class news item, fetched on first build through the
/// row's stored command-link form.
class ClassNewsDetailScreen extends StatefulWidget {
  const ClassNewsDetailScreen({
    super.key,
    required this.api,
    required this.newsItem,
    required this.runner,
  });

  final ClassicApi api;
  final CourseNews newsItem;

  /// Runner of the shared queue; the detail read is one logical operation.
  final ClassicOperationRunner runner;

  @override
  State<ClassNewsDetailScreen> createState() => _ClassNewsDetailScreenState();
}

class _ClassNewsDetailScreenState extends State<ClassNewsDetailScreen> {
  late Future<CourseNewsDetail?> _detail;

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

  /// Loads the detail through the shared queue.
  ///
  /// A skipped operation (session transition, poisoned transport) resolves
  /// with null: the screen shows nothing instead of an error it cannot fix.
  Future<CourseNewsDetail?> _load() async {
    final outcome = await widget.runner.run<CourseNewsDetail>(
      label: 'class-news-detail',
      isStale: () => !mounted,
      body: (token) => widget.api.newsDetail(widget.newsItem),
    );
    return outcome.value;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final locale = Localizations.localeOf(context).toString();

    return Scaffold(
      appBar: AppBar(title: Text(widget.newsItem.title)),
      body: FutureBuilder<CourseNewsDetail?>(
        future: _detail,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const Center(child: CircularProgressIndicator());
          }
          if (snapshot.hasError) {
            return ListView(
              padding: const EdgeInsets.all(16),
              children: [
                EmptyStateCard(classicErrorText(snapshot.error!, l10n)),
                const SizedBox(height: 16),
                FilledButton.tonal(
                  onPressed: _retry,
                  child: Text(l10n.retryButton),
                ),
              ],
            );
          }
          final detail = snapshot.data;
          if (detail == null) {
            // The operation was skipped: there is nothing to show.
            return const SizedBox.shrink();
          }
          final date = detail.date;
          return ListView(
            padding: const EdgeInsets.all(16),
            children: [
              if (date != null)
                Text(
                  DateFormat.yMMMd(locale).add_Hm().format(date),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              const SizedBox(height: 12),
              Text(detail.content, style: theme.textTheme.bodyLarge),
            ],
          );
        },
      ),
    );
  }
}

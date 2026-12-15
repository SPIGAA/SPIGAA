import 'package:material_ui/material_ui.dart';
import 'package:intl/intl.dart';

import 'package:spigaa/app/l10n.dart';
import 'package:spigaa/data/classic/classic.dart';
import 'package:spigaa/models.dart';
import 'package:spigaa/widgets/empty_state_card.dart';
import 'package:spigaa/features/classic/classic_error_text.dart';

/// Full text of one class news item, fetched on first build through the
/// row's stored command-link form.
class ClassNewsDetailScreen extends StatefulWidget {
  const ClassNewsDetailScreen({
    super.key,
    required this.api,
    required this.newsItem,
  });

  final ClassicApi api;
  final CourseNews newsItem;

  @override
  State<ClassNewsDetailScreen> createState() => _ClassNewsDetailScreenState();
}

class _ClassNewsDetailScreenState extends State<ClassNewsDetailScreen> {
  late Future<CourseNewsDetail> _detail;

  @override
  void initState() {
    super.initState();
    _detail = widget.api.newsDetail(widget.newsItem);
  }

  void _retry() {
    setState(() {
      _detail = widget.api.newsDetail(widget.newsItem);
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final locale = Localizations.localeOf(context).toString();

    return Scaffold(
      appBar: AppBar(title: Text(widget.newsItem.title)),
      body: FutureBuilder<CourseNewsDetail>(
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
          final detail = snapshot.data!;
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

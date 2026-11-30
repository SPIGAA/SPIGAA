import 'package:material_ui/material_ui.dart';

import '../../app/l10n.dart';
import '../../data/classic/classic.dart';
import '../../models.dart';
import '../../widgets/empty_state_card.dart';
import '../classic/classic_error_text.dart';
import 'attachment_chip.dart';

/// "Principal" tab: the class's lesson plan (`.topico-aula` entries) with
/// date ranges, body text and attachments (files download and open; links
/// jump out to the browser).
///
/// Data is loaded by the class-detail screen inside a single session lease,
/// so this widget only renders it.
class PrincipalTab extends StatelessWidget {
  const PrincipalTab({
    super.key,
    required this.api,
    required this.data,
    required this.error,
    required this.onRetry,
  });

  final ClassicApi api;
  final List<LessonPlanEntry>? data;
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
    final lessons = data;
    if (lessons == null) {
      return const Center(child: CircularProgressIndicator());
    }
    if (lessons.isEmpty) {
      return ListView(
        padding: const EdgeInsets.all(16),
        children: [EmptyStateCard(l10n.principalEmpty)],
      );
    }
    return ListView.builder(
      padding: const EdgeInsets.all(8),
      itemCount: lessons.length,
      itemBuilder: (context, index) =>
          _LessonCard(api: api, lesson: lessons[index]),
    );
  }
}

class _LessonCard extends StatelessWidget {
  const _LessonCard({required this.api, required this.lesson});

  final ClassicApi api;
  final LessonPlanEntry lesson;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;

    // Nothing to expand (e.g. the body was only RichFaces scripts): a
    // plain card reads better than an expander that opens to an empty area.
    final expandable =
        lesson.content.isNotEmpty || lesson.attachments.isNotEmpty;
    if (!expandable) {
      return Card(
        child: ListTile(
          leading: Icon(
            Icons.menu_book_outlined,
            color: theme.colorScheme.primary,
          ),
          title: Text(lesson.title),
          subtitle: lesson.dateText == null ? null : Text(lesson.dateText!),
        ),
      );
    }

    return Card(
      child: Theme(
        data: theme.copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          leading: Icon(
            Icons.menu_book_outlined,
            color: theme.colorScheme.primary,
          ),
          title: Text(lesson.title),
          subtitle: lesson.dateText == null
              ? null
              : Text(
                  lesson.dateText!,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (lesson.content.isNotEmpty) Text(lesson.content),
                  if (lesson.attachments.isNotEmpty) ...[
                    if (lesson.content.isNotEmpty) const SizedBox(height: 12),
                    Text(
                      l10n.lessonAttachments,
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: theme.colorScheme.primary,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      children: [
                        for (final attachment in lesson.attachments)
                          AttachmentChip(api: api, attachment: attachment),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

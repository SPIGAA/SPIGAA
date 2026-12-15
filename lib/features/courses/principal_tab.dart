import 'package:material_ui/material_ui.dart';
import 'package:html/dom.dart' hide Text;

import '../../app/l10n.dart';
import '../../data/classic/classic.dart';
import '../../data/classic/classic_cache_codec.dart';
import '../../data/classic/classic_errors.dart';
import '../../models.dart';
import '../../state/app_state.dart';
import '../../widgets/empty_state_card.dart';
import '../classic/classic_error_text.dart';
import 'attachment_chip.dart';

/// "Principal" tab: the class's lesson plan (`.topico-aula` entries) with
/// date ranges, body text and attachments (files download and open; links
/// jump out to the browser).
class PrincipalTab extends StatefulWidget {
  const PrincipalTab({
    super.key,
    required this.api,
    required this.base,
    this.state,
    this.courseSectionId,
  });

  final ClassicApi api;
  final Document? base;
  final AppState? state;
  final String? courseSectionId;

  @override
  State<PrincipalTab> createState() => _PrincipalTabState();
}

class _PrincipalTabState extends State<PrincipalTab>
    with AutomaticKeepAliveClientMixin {
  List<LessonPlanEntry>? _lessons;
  Object? _error;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant PrincipalTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.courseSectionId != widget.courseSectionId ||
        (oldWidget.base == null && widget.base != null)) {
      _load();
    }
  }

  Future<void> _load() async {
    setState(() => _error = null);
    final state = widget.state;
    final courseId = widget.courseSectionId;
    Map<String, dynamic>? cached;
    var cachedUsable = false;
    if (state != null && courseId != null) {
      cached = state.readCachedCourseData(courseId, 'lessons');
      if (cached != null) {
        try {
          final decoded = ClassicCacheCodec.decodeLessons(cached);
          cachedUsable = true;
          if (mounted) setState(() => _lessons = decoded);
        } catch (error) {
          if (mounted) setState(() => _error = error);
        }
      }
    }
    if (cachedUsable &&
        courseId != null &&
        state!.isCachedCourseDataFresh(courseId, 'lessons')) {
      return;
    }
    if (widget.base == null || state?.offlineCacheMode == true) {
      if (!cachedUsable && mounted) {
        setState(() => _error = const ClassicOfflineCacheMissException());
      }
      return;
    }
    try {
      final lessons = await widget.api.lessons(widget.base!);
      if (!mounted) return;
      setState(() => _lessons = lessons);
      if (state != null && courseId != null) {
        await state.writeCachedCourseData(
          courseId,
          'lessons',
          ClassicCacheCodec.encodeLessons(lessons),
          itemIdentityKey: 'identity',
        );
      }
    } catch (e) {
      if (!mounted) return;
      if (_lessons == null) setState(() => _error = e);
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
          if (widget.base != null && widget.state?.offlineCacheMode != true) ...[
            const SizedBox(height: 16),
            FilledButton.tonal(onPressed: _load, child: Text(l10n.retryButton)),
          ],
        ],
      );
    }
    final lessons = _lessons;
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
          _LessonCard(api: widget.api, lesson: lessons[index]),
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

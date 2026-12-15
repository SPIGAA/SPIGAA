import 'dart:convert';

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
import 'class_news_detail_screen.dart';

/// Class-news tab (source label: "Notícias"); each row opens a fetched detail page
/// through its own JSF command link.
class ClassNewsTab extends StatefulWidget {
  const ClassNewsTab({
    super.key,
    required this.api,
    required this.base,
    required this.state,
    this.courseSectionId,
  });

  final ClassicApi api;
  final Document? base;
  final AppState state;
  final String? courseSectionId;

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

  @override
  void didUpdateWidget(covariant ClassNewsTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.courseSectionId != widget.courseSectionId ||
        (oldWidget.base == null && widget.base != null)) {
      _load();
    }
  }

  Future<void> _load() async {
    setState(() => _error = null);
    final courseId = widget.courseSectionId;
    Map<String, dynamic>? cached;
    var cachedUsable = false;
    if (courseId != null) {
      cached = widget.state.readCachedCourseData(courseId, 'news');
      if (cached != null) {
        try {
          final decoded = ClassicCacheCodec.decodeCourseNews(cached);
          cachedUsable = true;
          if (mounted) setState(() => _newsItems = decoded);
        } catch (error) {
          if (mounted) setState(() => _error = error);
        }
      }
    }
    if (cachedUsable &&
        courseId != null &&
        widget.state.isCachedCourseDataFresh(courseId, 'news')) {
      return;
    }
    if (widget.base == null || widget.state.offlineCacheMode) {
      if (!cachedUsable && mounted) {
        setState(() => _error = const ClassicOfflineCacheMissException());
      }
      return;
    }
    try {
      final newsItems = await widget.api.courseNews(widget.base!);
      if (!mounted) return;
      setState(() => _newsItems = newsItems);
      if (courseId != null) {
        await widget.state.writeCachedCourseData(
          courseId,
          'news',
          ClassicCacheCodec.encodeCourseNews(newsItems),
          itemIdentityKey: 'id',
        );
      }
    } catch (e) {
      if (!mounted) return;
      if (_newsItems == null) setState(() => _error = e);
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
          if (widget.base != null && !widget.state.offlineCacheMode) ...[
            const SizedBox(height: 16),
            FilledButton.tonal(onPressed: _load, child: Text(l10n.retryButton)),
          ],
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
        final detailKey =
            'newsDetail_${base64Url.encode(utf8.encode(newsItem.id)).replaceAll('=', '')}';
        final hasCachedDetail =
            widget.courseSectionId != null &&
            widget.state.readCachedCourseData(
                  widget.courseSectionId!,
                  detailKey,
                ) !=
                null;
        final canOpen = newsItem.openForm != null || hasCachedDetail;
        return ListTile(
          title: Text(newsItem.title),
          subtitle: newsItem.dateText == null ? null : Text(newsItem.dateText!),
          trailing: canOpen ? const Icon(Icons.chevron_right) : null,
          onTap: canOpen
              ? () => Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => ClassNewsDetailScreen(
                      api: widget.api,
                      newsItem: newsItem,
                      state: widget.state,
                      courseSectionId: widget.courseSectionId,
                    ),
                  ),
                )
              : null,
        );
      },
    );
  }
}

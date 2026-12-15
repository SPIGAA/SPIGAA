import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:intl/intl.dart';

import '../../app/l10n.dart';
import '../../data/classic/classic.dart';
import '../../data/classic/classic_cache_codec.dart';
import '../../data/classic/classic_errors.dart';
import '../../models.dart';
import '../../widgets/empty_state_card.dart';
import '../../state/app_state.dart';
import '../classic/classic_error_text.dart';

/// Full text of one class news item, fetched on first build through the
/// row's stored command-link form.
class ClassNewsDetailScreen extends StatefulWidget {
  const ClassNewsDetailScreen({
    super.key,
    required this.api,
    required this.newsItem,
    this.state,
    this.courseSectionId,
  });

  final ClassicApi api;
  final CourseNews newsItem;
  final AppState? state;
  final String? courseSectionId;

  @override
  State<ClassNewsDetailScreen> createState() => _ClassNewsDetailScreenState();
}

class _ClassNewsDetailScreenState extends State<ClassNewsDetailScreen> {
  late Future<CourseNewsDetail> _detail;

  @override
  void initState() {
    super.initState();
    _detail = _loadDetail();
  }

  Future<CourseNewsDetail> _loadDetail() async {
    final state = widget.state;
    final courseId = widget.courseSectionId;
    final encodedId = base64Url
        .encode(utf8.encode(widget.newsItem.id))
        .replaceAll('=', '');
    final detailKey = 'newsDetail_$encodedId';
    Map<String, dynamic>? cached;
    if (state != null && courseId != null) {
      cached = state.readCachedCourseData(courseId, detailKey);
      if (cached != null) {
        try {
          final detail = ClassicCacheCodec.decodeCourseNewsDetail(cached);
          if (state.offlineCacheMode ||
              widget.newsItem.openForm == null ||
              state.isCachedCourseDataFresh(courseId, detailKey)) {
            return detail;
          }
        } catch (_) {
          cached = null;
        }
      }
    }
    if (state?.offlineCacheMode == true || widget.newsItem.openForm == null) {
      if (cached != null) {
        return ClassicCacheCodec.decodeCourseNewsDetail(cached);
      }
      throw const ClassicOfflineCacheMissException();
    }
    try {
      final detail = await widget.api.newsDetail(widget.newsItem);
      if (state != null && courseId != null) {
        try {
          await state.writeCachedCourseData(
            courseId,
            detailKey,
            ClassicCacheCodec.encodeCourseNewsDetail(detail),
          );
        } catch (_) {
          // A storage failure must not hide content just fetched from SIGAA.
        }
      }
      return detail;
    } catch (_) {
      if (cached != null) {
        return ClassicCacheCodec.decodeCourseNewsDetail(cached);
      }
      rethrow;
    }
  }

  void _retry() {
    setState(() => _detail = _loadDetail());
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
                if (widget.state?.offlineCacheMode != true) ...[
                  const SizedBox(height: 16),
                  FilledButton.tonal(
                    onPressed: _retry,
                    child: Text(l10n.retryButton),
                  ),
                ],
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

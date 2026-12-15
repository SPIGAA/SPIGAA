import 'package:material_ui/material_ui.dart';
import 'package:html/dom.dart' hide Text;

import '../../app/l10n.dart';
import '../../data/classic/classic.dart';
import '../../data/classic/classic_cache_codec.dart';
import '../../data/classic/classic_errors.dart';
import '../../models.dart';
import '../../state/app_state.dart';
import '../../widgets/empty_state_card.dart';
import '../../widgets/user_avatar.dart';
import '../classic/classic_error_text.dart';

/// "Participantes" tab: teachers (with qualifications) and classmates; photos
/// use the cookie-less `verFoto` URL. Emails, usernames, and enrollment numbers stay on
/// the website (privacy) — same scope as the plan's v1 decision.
class ParticipantsTab extends StatefulWidget {
  const ParticipantsTab({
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
  State<ParticipantsTab> createState() => _ParticipantsTabState();
}

class _ParticipantsTabState extends State<ParticipantsTab>
    with AutomaticKeepAliveClientMixin {
  ParticipantsPage? _page;
  Object? _error;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant ParticipantsTab oldWidget) {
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
      cached = state.readCachedCourseData(courseId, 'participants');
      if (cached != null) {
        try {
          final decoded = ClassicCacheCodec.decodeParticipants(cached);
          cachedUsable = true;
          if (mounted) setState(() => _page = decoded);
        } catch (error) {
          if (mounted) setState(() => _error = error);
        }
      }
    }
    if (cachedUsable &&
        courseId != null &&
        state!.isCachedCourseDataFresh(courseId, 'participants')) {
      return;
    }
    if (widget.base == null || state?.offlineCacheMode == true) {
      if (!cachedUsable && mounted) {
        setState(() => _error = const ClassicOfflineCacheMissException());
      }
      return;
    }
    try {
      final page = await widget.api.participants(widget.base!);
      if (!mounted) return;
      setState(() => _page = page);
      if (state != null && courseId != null) {
        await state.writeCachedCourseData(
          courseId,
          'participants',
          ClassicCacheCodec.encodeParticipants(page),
        );
      }
    } catch (e) {
      if (!mounted) return;
      if (_page == null) setState(() => _error = e);
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final theme = Theme.of(context);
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
    final page = _page;
    if (page == null) {
      return const Center(child: CircularProgressIndicator());
    }
    if (page.teachers.isEmpty && page.students.isEmpty) {
      return ListView(
        padding: const EdgeInsets.all(16),
        children: [EmptyStateCard(l10n.participantsEmpty)],
      );
    }

    Widget header(String text) => Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
      child: Text(
        text,
        style: theme.textTheme.titleSmall?.copyWith(
          color: theme.colorScheme.primary,
        ),
      ),
    );

    Widget tile(Participant p) => ListTile(
      leading: UserAvatar(
        photoUrl: p.photo?.toString(),
        radius: 20,
        child: Icon(
          Icons.person,
          size: 24,
          color: theme.colorScheme.onPrimaryContainer,
        ),
      ),
      title: Text(p.name),
      subtitle: p.education == null ? null : Text(p.education!),
    );

    return ListView(
      children: [
        if (page.teachers.isNotEmpty) ...[
          header(l10n.participantsTeachers),
          for (final teacher in page.teachers) tile(teacher),
        ],
        if (page.students.isNotEmpty) ...[
          header(l10n.participantsStudents),
          for (final student in page.students) tile(student),
        ],
        const SizedBox(height: 16),
      ],
    );
  }
}

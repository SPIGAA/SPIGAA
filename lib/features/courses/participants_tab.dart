import 'package:material_ui/material_ui.dart';
import 'package:html/dom.dart' hide Text;

import '../../app/l10n.dart';
import '../../data/classic/classic.dart';
import '../../data/sync/classic_operation_runner.dart';
import '../../models.dart';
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
    required this.runner,
  });

  final ClassicApi api;
  final Document base;

  /// Runner of the shared queue; the tab's read is one logical operation.
  final ClassicOperationRunner runner;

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

  Future<void> _load() async {
    setState(() => _error = null);
    try {
      final outcome = await widget.runner.run<ParticipantsPage>(
        label: 'class-participants',
        isStale: () => !mounted,
        body: (token) => widget.api.participants(widget.base),
      );
      if (!mounted || outcome.skipped) return;
      setState(() => _page = outcome.value!);
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = e);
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
          const SizedBox(height: 16),
          FilledButton.tonal(onPressed: _load, child: Text(l10n.retryButton)),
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

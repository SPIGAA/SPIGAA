import 'package:material_ui/material_ui.dart';

import '../../app/l10n.dart';
import '../../models.dart';
import '../../widgets/empty_state_card.dart';
import '../../widgets/user_avatar.dart';
import '../classic/classic_error_text.dart';

/// "Participantes" tab: teachers (with qualifications) and classmates; photos
/// use the cookie-less `verFoto` URL. Emails, usernames, and enrollment numbers stay on
/// the website (privacy) — same scope as the plan's v1 decision.
///
/// Data is loaded by the class-detail screen inside a single session lease.
class ParticipantsTab extends StatelessWidget {
  const ParticipantsTab({
    super.key,
    required this.data,
    required this.error,
    required this.onRetry,
  });

  final ParticipantsPage? data;
  final Object? error;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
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
    final page = data;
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

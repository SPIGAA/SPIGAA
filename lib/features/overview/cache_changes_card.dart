import 'package:material_ui/material_ui.dart';

import '../../state/app_state.dart';
import '../../data/classic/classic_cache.dart';

/// Small inbox of changes detected by comparing successive local snapshots.
class CacheChangesCard extends StatelessWidget {
  const CacheChangesCard({super.key, required this.state});

  final AppState state;

  @override
  Widget build(BuildContext context) {
    final unseen = state.classicCacheChanges.where((change) => !change.seen);
    // The weekly schedule and enrollment list come from Meu IFSC and remain
    // useful even when the separate SIGAA account has not been linked.
    final relevant = unseen
        .where(
          (change) =>
              state.classicLinked ||
              change.resource == 'schedule' ||
              change.resource == 'enrollments',
        )
        .toList(growable: false);
    final changes = relevant.take(4).toList(growable: false);
    if (changes.isEmpty) {
      return const SizedBox.shrink();
    }

    final english = Localizations.localeOf(context).languageCode == 'en';
    final theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  Icons.notifications_active_outlined,
                  color: theme.colorScheme.primary,
                  size: 20,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    english ? 'New academic updates' : 'Novidades acadêmicas',
                    style: theme.textTheme.titleSmall,
                  ),
                ),
                TextButton(
                  onPressed: state.markClassicCacheChangesSeen,
                  child: Text(english ? 'Mark as seen' : 'Marcar como visto'),
                ),
              ],
            ),
            for (final change in changes)
              Padding(
                padding: const EdgeInsets.only(top: 8, bottom: 6),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      _iconFor(change.resource),
                      size: 18,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        _label(change, english),
                        style: theme.textTheme.bodyMedium,
                      ),
                    ),
                  ],
                ),
              ),
            if (relevant.length > changes.length)
              Padding(
                padding: const EdgeInsets.only(top: 2, bottom: 6),
                child: Text(
                  english
                      ? '+${relevant.length - changes.length} more updates'
                      : '+${relevant.length - changes.length} outras atualizações',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  static IconData _iconFor(String resource) => switch (resource) {
    'grades' => Icons.grade_outlined,
    'news' => Icons.newspaper_outlined,
    'attendance' => Icons.fact_check_outlined,
    'activities' => Icons.event_note_outlined,
    'courses' => Icons.school_outlined,
    'schedule' => Icons.schedule_outlined,
    'enrollments' => Icons.assignment_ind_outlined,
    _ when resource.startsWith('course.') => Icons.class_outlined,
    _ => Icons.update_outlined,
  };

  static String _label(ClassicCacheChange change, bool english) {
    final verb = change.kind == 'added'
        ? (english ? 'New' : 'Novo(a)')
        : (english ? 'Updated' : 'Atualizado(a)');
    final noun = switch (change.resource) {
      'grades' => english ? 'grade' : 'nota',
      'news' => english ? 'news' : 'notícia',
      'attendance' => english ? 'attendance' : 'frequência',
      'activities' => english ? 'activity' : 'atividade',
      'courses' => english ? 'course' : 'disciplina',
      'schedule' => english ? 'class schedule' : 'horário de aula',
      'enrollments' => english ? 'enrollment' : 'matrícula',
      _ when change.resource.startsWith('course.') =>
        english ? 'class data' : 'dados da turma',
      _ => english ? 'academic summary' : 'resumo acadêmico',
    };
    final title = change.title.trim();
    if (title.isEmpty) return '$verb $noun';
    return '$verb $noun: $title';
  }
}

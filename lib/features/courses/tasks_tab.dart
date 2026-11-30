import 'package:material_ui/material_ui.dart';

import '../../app/l10n.dart';
import '../../data/classic/classic.dart';
import '../../models.dart';
import '../../state/app_state.dart';
import '../../widgets/empty_state_card.dart';
import '../classic/classic_error_text.dart';
import 'task_delivery_screen.dart';
import 'task_tile.dart';
import 'task_submission_screen.dart';

/// Tasks tab: assignments and their submitted work. Data is loaded by the
/// class-detail screen inside a single session lease.
class TasksTab extends StatelessWidget {
  const TasksTab({
    super.key,
    required this.state,
    required this.api,
    required this.data,
    required this.error,
    required this.onRetry,
  });

  final AppState state;
  final ClassicApi api;
  final List<Task>? data;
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
    final tasks = data;
    if (tasks == null) {
      return const Center(child: CircularProgressIndicator());
    }
    if (tasks.isEmpty) {
      return ListView(
        padding: const EdgeInsets.all(16),
        children: [EmptyStateCard(l10n.tasksEmpty)],
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.symmetric(vertical: 8),
      itemCount: tasks.length,
      separatorBuilder: (_, _) => const Divider(height: 8),
      itemBuilder: (context, index) {
        final task = tasks[index];
        final canViewSubmission =
            task.submitted && task.viewSubmissionForm != null;
        final canStageSubmission =
            !task.submitted &&
            task.canSubmit &&
            task.openSubmissionForm != null;
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: TaskTile(
            item: task,
            onTap: canViewSubmission
                ? () => Navigator.of(context).push<void>(
                    MaterialPageRoute<void>(
                      builder: (_) => TaskSubmissionScreen(
                        state: state,
                        api: api,
                        task: task,
                      ),
                    ),
                  )
                : canStageSubmission
                ? () => Navigator.of(context).push<void>(
                    MaterialPageRoute<void>(
                      builder: (_) =>
                          TaskDeliveryScreen(task: task, api: api),
                    ),
                  )
                : null,
          ),
        );
      },
    );
  }
}

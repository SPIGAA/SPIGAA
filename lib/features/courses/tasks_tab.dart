import 'package:material_ui/material_ui.dart';
import 'package:html/dom.dart' hide Text;

import '../../app/l10n.dart';
import '../../data/classic/classic.dart';
import '../../data/sync/classic_operation_runner.dart';
import '../../models.dart';
import '../../state/app_state.dart';
import '../../widgets/empty_state_card.dart';
import '../classic/classic_error_text.dart';
import 'task_delivery_screen.dart';
import 'task_tile.dart';
import 'task_submission_screen.dart';

/// Tasks tab: assignments are view-only. Already-submitted rows can open
/// their existing submission/correction; pending tasks have no tap action.
class TasksTab extends StatefulWidget {
  const TasksTab({
    super.key,
    required this.state,
    required this.api,
    required this.base,
  });

  final AppState state;
  final ClassicApi api;
  final Document base;

  /// Runner of the shared queue; the tab's read is one logical operation.
  ClassicOperationRunner get runner => state.classicRunner;

  @override
  State<TasksTab> createState() => _TasksTabState();
}

class _TasksTabState extends State<TasksTab>
    with AutomaticKeepAliveClientMixin {
  List<Task>? _tarefas;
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
      final outcome = await widget.runner.run<List<Task>>(
        label: 'class-tasks',
        isStale: () => !mounted,
        body: (token) => widget.api.tasks(widget.base),
      );
      if (!mounted || outcome.skipped) return;
      setState(() => _tarefas = outcome.value!);
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = e);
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
          const SizedBox(height: 16),
          FilledButton.tonal(onPressed: _load, child: Text(l10n.retryButton)),
        ],
      );
    }
    final tasks = _tarefas;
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
                        state: widget.state,
                        api: widget.api,
                        task: task,
                      ),
                    ),
                  )
                : canStageSubmission
                ? () => Navigator.of(context).push<void>(
                    MaterialPageRoute<void>(
                      builder: (_) => TaskDeliveryScreen(
                        task: task,
                        api: widget.api,
                        runner: widget.runner,
                      ),
                    ),
                  )
                : null,
          ),
        );
      },
    );
  }
}

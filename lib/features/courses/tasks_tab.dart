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
    this.courseSectionId,
  });

  final AppState state;
  final ClassicApi api;
  final Document? base;
  final String? courseSectionId;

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

  @override
  void didUpdateWidget(covariant TasksTab oldWidget) {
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
      cached = widget.state.readCachedCourseData(courseId, 'tasks');
      if (cached != null) {
        try {
          final decoded = ClassicCacheCodec.decodeTasks(cached);
          cachedUsable = true;
          if (mounted) setState(() => _tarefas = decoded);
        } catch (error) {
          if (mounted) setState(() => _error = error);
        }
      }
    }
    if (cachedUsable &&
        courseId != null &&
        widget.state.isCachedCourseDataFresh(courseId, 'tasks')) {
      return;
    }
    if (widget.base == null || widget.state.offlineCacheMode) {
      if (!cachedUsable && mounted) {
        setState(() => _error = const ClassicOfflineCacheMissException());
      }
      return;
    }
    try {
      final tasks = await widget.api.tasks(widget.base!);
      if (!mounted) return;
      setState(() => _tarefas = tasks);
      if (courseId != null) {
        await widget.state.writeCachedCourseData(
          courseId,
          'tasks',
          ClassicCacheCodec.encodeTasks(tasks),
          itemIdentityKey: 'identity',
        );
      }
    } catch (e) {
      if (!mounted) return;
      if (_tarefas == null) setState(() => _error = e);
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
                      builder: (_) =>
                          TaskDeliveryScreen(task: task, api: widget.api),
                    ),
                  )
                : null,
          ),
        );
      },
    );
  }
}

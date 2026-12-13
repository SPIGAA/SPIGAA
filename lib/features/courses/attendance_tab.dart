import 'package:material_ui/material_ui.dart';
import 'package:html/dom.dart' hide Text;

import '../../app/l10n.dart';
import '../../core/models/classic.dart';
import '../../data/classic/classic.dart';
import '../../data/sync/classic_operation_runner.dart';
import '../../widgets/empty_state_card.dart';
import '../classic/classic_error_text.dart';
import '../attendance/attendance_meter.dart';

/// Read-only attendance and absence totals from the SIGAA.
class AttendanceTab extends StatefulWidget {
  const AttendanceTab({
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
  State<AttendanceTab> createState() => _AttendanceTabState();
}

class _AttendanceTabState extends State<AttendanceTab>
    with AutomaticKeepAliveClientMixin {
  AbsenceList? _attendance;
  Object? _error;
  bool _unavailable = false;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _error = null;
      _unavailable = false;
    });
    try {
      final outcome = await widget.runner.run<AbsenceList?>(
        label: 'class-attendance',
        isStale: () => !mounted,
        body: (token) => widget.api.absences(widget.base),
      );
      if (!mounted || outcome.skipped) return;
      // A null value here means "the class has no attendance submenu"; a
      // skipped operation returns above and leaves the tab untouched.
      setState(() {
        _attendance = outcome.value;
        _unavailable = outcome.value == null;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = error);
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final l10n = context.l10n;
    final theme = Theme.of(context);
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

    final attendance = _attendance;
    if (_unavailable) {
      return ListView(
        padding: const EdgeInsets.all(16),
        children: [EmptyStateCard(l10n.attendanceUnavailable)],
      );
    }
    if (attendance == null) {
      return const Center(child: CircularProgressIndicator());
    }

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: _AttendanceStat(
                        label: l10n.attendanceTotalAbsences,
                        value: '${attendance.totalAbsences}',
                      ),
                    ),
                    const SizedBox(width: 20),
                    Expanded(
                      child: _AttendanceStat(
                        label: l10n.attendanceMaxAbsences,
                        value: '${attendance.maxAbsences}',
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                AttendanceMeter(absences: attendance),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        if (attendance.list.isEmpty)
          EmptyStateCard(l10n.attendanceEmpty)
        else ...[
          for (final day in attendance.list)
            Card(
              child: ListTile(
                leading: Icon(
                  day.numOfAbsences == 0
                      ? Icons.event_available
                      : Icons.event_busy,
                  color: day.numOfAbsences == 0
                      ? theme.colorScheme.primary
                      : theme.colorScheme.error,
                ),
                title: Text(day.dateText),
                trailing: Text(
                  day.numOfAbsences == 0
                      ? l10n.attendancePresent
                      : l10n.attendanceAbsenceCount(day.numOfAbsences),
                  style: theme.textTheme.labelLarge?.copyWith(
                    color: day.numOfAbsences == 0
                        ? theme.colorScheme.onSurfaceVariant
                        : theme.colorScheme.error,
                  ),
                ),
              ),
            ),
        ],
      ],
    );
  }
}

class _AttendanceStat extends StatelessWidget {
  const _AttendanceStat({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: theme.textTheme.bodyMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 4),
        Text(value, style: theme.textTheme.headlineMedium),
      ],
    );
  }
}

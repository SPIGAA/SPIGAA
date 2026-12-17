import 'dart:async';

import 'package:html/dom.dart' hide Text;
import 'package:material_ui/material_ui.dart';
import 'package:spigaa/app/l10n.dart';
import 'package:spigaa/core/models/classic.dart';
import 'package:spigaa/data/classic/classic.dart';
import 'package:spigaa/features/attendance/attendance_meter.dart';
import 'package:spigaa/features/classic/classic_error_text.dart';
import 'package:spigaa/widgets/empty_state_card.dart';

/// Read-only attendance and absence totals from the SIGAA.
class AttendanceTab extends StatefulWidget {
  const AttendanceTab({super.key, required this.api, required this.base});

  final ClassicApi api;
  final Document base;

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
    unawaited(_load());
  }

  Future<void> _load() async {
    setState(() {
      _error = null;
      _unavailable = false;
    });
    try {
      final attendance = await widget.api.absences(widget.base);
      if (!mounted) return;
      setState(() {
        _attendance = attendance;
        _unavailable = attendance == null;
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

import 'package:material_ui/material_ui.dart';
import 'package:html/dom.dart' hide Text;

import '../../app/l10n.dart';
import '../../core/models/classic.dart';
import '../../data/classic/classic.dart';
import '../../widgets/empty_state_card.dart';
import '../classic/classic_error_text.dart';

/// Read-only attendance and absence totals from the classic SIGAA.
class FrequencyTab extends StatefulWidget {
  const FrequencyTab({super.key, required this.api, required this.base});

  final ClassicApi api;
  final Document base;

  @override
  State<FrequencyTab> createState() => _FrequencyTabState();
}

class _FrequencyTabState extends State<FrequencyTab>
    with AutomaticKeepAliveClientMixin {
  AbsenceList? _frequency;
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
      final frequency = await widget.api.absences(widget.base);
      if (!mounted) return;
      setState(() {
        _frequency = frequency;
        _unavailable = frequency == null;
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

    final frequency = _frequency;
    if (_unavailable) {
      return ListView(
        padding: const EdgeInsets.all(16),
        children: [EmptyStateCard(l10n.frequencyUnavailable)],
      );
    }
    if (frequency == null) {
      return const Center(child: CircularProgressIndicator());
    }

    final isAtLimit = frequency.totalAbsences >= frequency.maxAbsences;
    final warningColor = isAtLimit
        ? theme.colorScheme.error
        : theme.colorScheme.primary;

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
                      child: _FrequencyStat(
                        label: l10n.frequencyTotalAbsences,
                        value: '${frequency.totalAbsences}',
                      ),
                    ),
                    const SizedBox(width: 20),
                    Expanded(
                      child: _FrequencyStat(
                        label: l10n.frequencyMaxAbsences,
                        value: '${frequency.maxAbsences}',
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                LinearProgressIndicator(
                  value: frequency.absenceRatio,
                  color: warningColor,
                  backgroundColor: theme.colorScheme.surfaceContainerHighest,
                  minHeight: 8,
                  borderRadius: BorderRadius.circular(8),
                ),
                const SizedBox(height: 12),
                Text(
                  isAtLimit
                      ? l10n.frequencyLimitReached
                      : l10n.frequencyRemainingAbsences(
                          frequency.remainingAbsences,
                        ),
                  style: theme.textTheme.titleSmall?.copyWith(
                    color: warningColor,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        if (frequency.list.isEmpty)
          EmptyStateCard(l10n.frequencyEmpty)
        else ...[
          for (final day in frequency.list)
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
                      ? l10n.frequencyPresent
                      : l10n.frequencyAbsenceCount(day.numOfAbsences),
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

class _FrequencyStat extends StatelessWidget {
  const _FrequencyStat({required this.label, required this.value});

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

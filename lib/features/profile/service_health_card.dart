import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:spigaa/app/l10n.dart';
import 'package:spigaa/data/health/service_health.dart';
import 'package:spigaa/state/app_state.dart';

/// Shows observed REST/SIGAA availability and a throttled backend probe.
///
/// Availability stays separate from grade completeness: this card only reports
/// request outcomes and the backend actuator result.
class ServiceHealthCard extends StatelessWidget {
  const ServiceHealthCard({super.key, required this.state});

  final AppState state;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    final controller = state.serviceHealth;

    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        return Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  l10n.serviceHealthTitle,
                  style: theme.textTheme.titleSmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 12),
                _OverallRow(level: controller.overallLevel),
                const SizedBox(height: 12),
                _ServiceRow(
                  label: l10n.serviceHealthRestApi,
                  snapshot: controller.restApi,
                ),
                const Divider(height: 20),
                _ServiceRow(
                  label: l10n.serviceHealthSigaa,
                  snapshot: controller.sigaaWeb,
                ),
                const Divider(height: 20),
                _ServiceRow(
                  label: l10n.serviceHealthBackend,
                  snapshot: controller.backend,
                ),
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  onPressed: controller.probing
                      ? null
                      : () => unawaited(
                          controller.checkActuator(manual: true),
                        ),
                  icon: controller.probing
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.network_check),
                  label: Text(l10n.serviceHealthCheckBackend),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _OverallRow extends StatelessWidget {
  const _OverallRow({required this.level});

  final ServiceHealthLevel level;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    final color = _levelColor(context, level);
    return Row(
      children: [
        Icon(_levelIcon(level), size: 20, color: color),
        const SizedBox(width: 8),
        Expanded(child: Text(l10n.serviceHealthOverall)),
        Text(
          _levelLabel(l10n, level),
          style: theme.textTheme.labelLarge?.copyWith(color: color),
        ),
      ],
    );
  }
}

class _ServiceRow extends StatelessWidget {
  const _ServiceRow({required this.label, required this.snapshot});

  final String label;
  final ServiceHealthSnapshot snapshot;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    final level = snapshot.level;
    final color = _levelColor(context, level);
    final checkedAt = snapshot.lastCheckedAt;
    final outcome = snapshot.lastOutcome;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(_levelIcon(level), size: 20, color: color),
            const SizedBox(width: 8),
            Expanded(child: Text(label)),
            Text(
              _levelLabel(l10n, level),
              style: theme.textTheme.labelMedium?.copyWith(color: color),
            ),
          ],
        ),
        if (checkedAt != null) ...[
          const SizedBox(height: 4),
          Padding(
            padding: const EdgeInsets.only(left: 28),
            child: Text(
              l10n.serviceHealthLastChecked(
                _formatTime(context, checkedAt),
              ),
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
        if (outcome != null) ...[
          const SizedBox(height: 2),
          Padding(
            padding: const EdgeInsets.only(left: 28),
            child: Text(
              _outcomeLabel(l10n, outcome),
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ],
    );
  }
}

String _formatTime(BuildContext context, DateTime value) {
  final local = value.toLocal();
  final time = TimeOfDay.fromDateTime(local);
  return MaterialLocalizations.of(
    context,
  ).formatTimeOfDay(time, alwaysUse24HourFormat: true);
}

String _levelLabel(AppLocalizations l10n, ServiceHealthLevel level) {
  return switch (level) {
    ServiceHealthLevel.unknown => l10n.serviceHealthLevelUnknown,
    ServiceHealthLevel.healthy => l10n.serviceHealthLevelHealthy,
    ServiceHealthLevel.degraded => l10n.serviceHealthLevelDegraded,
    ServiceHealthLevel.unavailable => l10n.serviceHealthLevelUnavailable,
  };
}

IconData _levelIcon(ServiceHealthLevel level) {
  return switch (level) {
    ServiceHealthLevel.unknown => Icons.help_outline,
    ServiceHealthLevel.healthy => Icons.check_circle_outline,
    ServiceHealthLevel.degraded => Icons.warning_amber_rounded,
    ServiceHealthLevel.unavailable => Icons.error_outline,
  };
}

Color _levelColor(BuildContext context, ServiceHealthLevel level) {
  final scheme = Theme.of(context).colorScheme;
  return switch (level) {
    ServiceHealthLevel.unknown => scheme.onSurfaceVariant,
    ServiceHealthLevel.healthy => scheme.primary,
    ServiceHealthLevel.degraded => scheme.tertiary,
    ServiceHealthLevel.unavailable => scheme.error,
  };
}

String _outcomeLabel(AppLocalizations l10n, ServiceHealthOutcome outcome) {
  return switch (outcome) {
    ServiceHealthOutcome.success => l10n.serviceHealthOutcomeSuccess,
    ServiceHealthOutcome.expectedEmpty => l10n.serviceHealthOutcomeExpectedEmpty,
    ServiceHealthOutcome.authentication => l10n.serviceHealthOutcomeAuthentication,
    ServiceHealthOutcome.authorization => l10n.serviceHealthOutcomeAuthorization,
    ServiceHealthOutcome.timeout => l10n.serviceHealthOutcomeTimeout,
    ServiceHealthOutcome.connection => l10n.serviceHealthOutcomeConnection,
    ServiceHealthOutcome.serverError => l10n.serviceHealthOutcomeServerError,
    ServiceHealthOutcome.parseError => l10n.serviceHealthOutcomeParseError,
    ServiceHealthOutcome.validation => l10n.serviceHealthOutcomeValidation,
    ServiceHealthOutcome.clientError => l10n.serviceHealthOutcomeClientError,
    ServiceHealthOutcome.serviceDown => l10n.serviceHealthOutcomeServiceDown,
    ServiceHealthOutcome.unknown => l10n.serviceHealthOutcomeUnknown,
  };
}

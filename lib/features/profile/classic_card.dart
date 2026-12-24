import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:spigaa/app/l10n.dart';
import 'package:spigaa/data/cache/academic_cache.dart';
import 'package:spigaa/features/classic/classic_link_screen.dart';
import 'package:spigaa/integration/classic/background_execution_permission.dart';
import 'package:spigaa/state/app_state.dart';

/// Card that links (or shows as linked) the SIGAA website using the
/// credentials stored at login time, plus the persistent classic cache status.
class ClassicCard extends StatelessWidget {
  const ClassicCard({super.key, required this.state});

  final AppState state;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              l10n.classicCardTitle,
              style: theme.textTheme.titleSmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              l10n.classicCardDescription,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                FilledButton.icon(
                  onPressed: () => Navigator.push(
                    context,
                    MaterialPageRoute<void>(
                      builder: (_) => ClassicLinkScreen(state: state),
                    ),
                  ),
                  icon: const Icon(Icons.link),
                  label: Text(l10n.classicLinkButton),
                ),
                if (state.classicLinked) ...[
                  const SizedBox(width: 12),
                  Icon(
                    Icons.check_circle,
                    size: 18,
                    color: theme.colorScheme.primary,
                  ),
                  const SizedBox(width: 4),
                  Text(
                    l10n.classicLinkedBadge,
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: theme.colorScheme.primary,
                    ),
                  ),
                ],
              ],
            ),
            if (state.classicLinked) ...[
              const Divider(height: 24),
              _ClassicCacheStatusSection(state: state),
              const SizedBox(height: 12),
              const BackgroundExecutionNotice(),
            ],
          ],
        ),
      ),
    );
  }
}

class _ClassicCacheStatusSection extends StatelessWidget {
  const _ClassicCacheStatusSection({required this.state});

  final AppState state;

  String _phaseLabel(BuildContext context, ClassicCacheStatus status) {
    final l10n = context.l10n;
    return switch (status.phase) {
      ClassicSyncPhase.idle => l10n.classicCacheStatusIdle,
      ClassicSyncPhase.refreshing => l10n.classicCacheStatusRefreshing,
      ClassicSyncPhase.success => l10n.classicCacheStatusSuccess,
      ClassicSyncPhase.partial => l10n.classicCacheStatusPartial,
      ClassicSyncPhase.failed => l10n.classicCacheStatusFailed,
      ClassicSyncPhase.authRequired => l10n.classicCacheStatusAuthRequired,
    };
  }

  Color _phaseColor(BuildContext context, ClassicCacheStatus status) {
    final scheme = Theme.of(context).colorScheme;
    return switch (status.phase) {
      ClassicSyncPhase.idle => scheme.onSurfaceVariant,
      ClassicSyncPhase.refreshing => scheme.primary,
      ClassicSyncPhase.success => scheme.primary,
      ClassicSyncPhase.partial => scheme.tertiary,
      ClassicSyncPhase.failed => scheme.error,
      ClassicSyncPhase.authRequired => scheme.error,
    };
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    final status = state.classicCacheStatus;
    final color = _phaseColor(context, status);
    final lastSuccess = status.lastSuccessAt;
    final lastSyncText = lastSuccess == null
        ? l10n.classicCacheNeverSynced
        : l10n.classicCacheLastSync(
            '${MaterialLocalizations.of(context).formatShortDate(lastSuccess.toLocal())} '
            '${MaterialLocalizations.of(context).formatTimeOfDay(
              TimeOfDay.fromDateTime(lastSuccess.toLocal()),
              alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
            )}',
          );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          l10n.classicCacheTitle,
          style: theme.textTheme.titleSmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          l10n.classicCacheDescription,
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.cloud_sync, size: 16, color: color),
                const SizedBox(width: 4),
                Text(
                  _phaseLabel(context, status),
                  style: theme.textTheme.labelLarge?.copyWith(color: color),
                ),
              ],
            ),
            if (status.hasCachedData)
              Chip(
                visualDensity: VisualDensity.compact,
                label: Text(
                  status.stale ? l10n.classicCacheStatusStale : l10n.classicCacheStatusFresh,
                  style: theme.textTheme.labelSmall,
                ),
              ),
          ],
        ),
        const SizedBox(height: 4),
        Text(lastSyncText, style: theme.textTheme.bodySmall),
        if (status.phase == ClassicSyncPhase.refreshing && state.classicSyncProgress != null) ...[
          const SizedBox(height: 8),
          Text(
            l10n.classicSyncProgressMessage(state.classicSyncProgress!),
            style: theme.textTheme.bodySmall?.copyWith(color: color),
          ),
          const SizedBox(height: 4),
          LinearProgressIndicator(value: state.classicSyncProgress!.fraction),
        ],
        if (status.recentChanges.isNotEmpty) ...[
          const SizedBox(height: 4),
          Text(
            l10n.classicCacheChangesDetected(status.recentChanges.length),
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
        if (status.errorKind != null && status.phase != ClassicSyncPhase.idle) ...[
          const SizedBox(height: 4),
          Text(
            status.errorKind!,
            style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error),
          ),
        ],
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            FilledButton.tonalIcon(
              onPressed: status.refreshRunning ? null : () => state.refreshClassicCache(),
              icon: const Icon(Icons.refresh, size: 18),
              label: Text(l10n.classicCacheRefreshButton),
            ),
            OutlinedButton.icon(
              onPressed: status.refreshRunning ? null : () => state.clearClassicCache(),
              icon: const Icon(Icons.delete_outline, size: 18),
              label: Text(l10n.classicCacheClearButton),
            ),
          ],
        ),
      ],
    );
  }
}

/// Opt-in Android battery-optimization setting for background sync.
///
/// Hidden on non-Android targets and when the platform cannot report state.
/// The exemption is only requested after the user taps the action; declining
/// leaves WorkManager scheduling and the sync result unchanged.
class BackgroundExecutionNotice extends StatefulWidget {
  const BackgroundExecutionNotice({super.key, this.client, this.platform});

  final BackgroundExecutionPermissionClient? client;
  final TargetPlatform? platform;

  @override
  State<BackgroundExecutionNotice> createState() => _BackgroundExecutionNoticeState();
}

class _BackgroundExecutionNoticeState extends State<BackgroundExecutionNotice>
    with WidgetsBindingObserver {
  bool _checking = true;
  bool? _allowed;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_refresh());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Re-read after returning from the Android battery settings screen.
    if (state == AppLifecycleState.resumed) unawaited(_refresh());
  }

  Future<void> _refresh() async {
    final allowed = await isBackgroundExecutionAllowed(
      client: widget.client,
      platform: widget.platform,
    );
    if (!mounted) return;
    setState(() {
      _checking = false;
      _allowed = allowed;
    });
  }

  Future<void> _request() async {
    await requestBackgroundExecutionPermission(
      client: widget.client,
      platform: widget.platform,
    );
    await _refresh();
  }

  @override
  Widget build(BuildContext context) {
    final allowed = _allowed;
    if (_checking || allowed == null) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final l10n = context.l10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(
              allowed ? Icons.check_circle_outline : Icons.battery_alert,
              size: 18,
              color: allowed ? theme.colorScheme.primary : theme.colorScheme.error,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                allowed ? l10n.backgroundExecutionAllowedTitle : l10n.backgroundExecutionTitle,
                style: theme.textTheme.labelLarge,
              ),
            ),
          ],
        ),
        if (!allowed) ...[
          const SizedBox(height: 4),
          Text(
            l10n.backgroundExecutionDescription,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: () => unawaited(_request()),
            icon: const Icon(Icons.battery_saver_outlined, size: 18),
            label: Text(l10n.backgroundExecutionAllow),
          ),
        ],
      ],
    );
  }
}

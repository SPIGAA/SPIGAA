/// Reusable synchronization status indicator.
///
/// Renders a small inline badge/icon that communicates the current
/// synchronization state of a resource without being intrusive.
/// Does not implement any sync logic — only observes [SyncState].
library;

import 'package:material_ui/material_ui.dart';

import '../../app/l10n.dart';
import '../../data/sync/sync_state.dart';

/// A compact inline synchronization status indicator.
///
/// Shows one of:
/// - Spinning indicator when [SyncActivity.syncing]
/// - Queued badge when [SyncActivity.queued]
/// - Stale badge when [Freshness.stale]
/// - Unverified badge when [Freshness.unverified]
/// - Error badge when [SyncOutcome] indicates failure with usable cache
/// - Nothing when fresh and idle (clean UI)
///
/// Consumers should place this near the content it describes.
class SyncStatusIndicator extends StatelessWidget {
  /// Creates an indicator for [state].
  const SyncStatusIndicator({
    super.key,
    required this.state,
    this.showFresh = false,
    this.showTooltip = true,
    this.onRetry,
    this.retryTooltip,
  });

  /// The synchronization state to render.
  final SyncState state;

  /// Whether to show a subtle "fresh" indicator (default: false — clean UI).
  final bool showFresh;

  /// Whether to show tooltips on hover/long-press (default: true).
  final bool showTooltip;

  /// Optional retry callback (shown when failed/staleOffline with usable cache).
  final VoidCallback? onRetry;

  /// Tooltip for the retry action.
  final String? retryTooltip;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;

    // Activity takes precedence: show spinner while actively syncing/queued
    if (state.activity == SyncActivity.syncing) {
      return _ActivityIndicator(
        showTooltip: showTooltip,
        tooltip: l10n.syncRefreshing,
      );
    }
    if (state.activity == SyncActivity.queued) {
      return _QueuedIndicator(
        showTooltip: showTooltip,
        tooltip: l10n.syncRefreshing,
      );
    }

    // No usable value — nothing to indicate (the content itself shows empty/error)
    if (!state.hasUsableValue) {
      return const SizedBox.shrink();
    }

    // Fresh and idle — optionally show subtle "up to date" indicator
    if (state.freshness == Freshness.fresh &&
        state.lastOutcome == SyncOutcome.none) {
      if (showFresh) {
        return _FreshIndicator(
          showTooltip: showTooltip,
          lastSuccessAt: state.lastSuccessAt,
          l10n: l10n,
        );
      }
      return const SizedBox.shrink();
    }

    // Stale — show subtle warning
    if (state.freshness == Freshness.stale) {
      return _StaleIndicator(
        showTooltip: showTooltip,
        lastSuccessAt: state.lastSuccessAt,
        l10n: l10n,
        onRetry: onRetry,
        retryTooltip: retryTooltip,
      );
    }

    // Unverified — stronger warning
    if (state.freshness == Freshness.unverified) {
      return _UnverifiedIndicator(
        showTooltip: showTooltip,
        lastSuccessAt: state.lastSuccessAt,
        l10n: l10n,
        onRetry: onRetry,
        retryTooltip: retryTooltip,
      );
    }

    // Failure outcomes with usable cache
    final isFailureWithCache =
        state.hasUsableValue &&
        (state.lastOutcome == SyncOutcome.offline ||
            state.lastOutcome == SyncOutcome.formatError ||
            state.lastOutcome == SyncOutcome.persistenceError ||
            state.lastOutcome == SyncOutcome.sessionExpired);
    if (isFailureWithCache) {
      return _FailureIndicator(
        outcome: state.lastOutcome,
        showTooltip: showTooltip,
        l10n: l10n,
        onRetry: onRetry,
        retryTooltip: retryTooltip,
      );
    }

    // Failure without cache — content shows error, we show nothing
    return const SizedBox.shrink();
  }
}

/// Small spinning indicator for active sync.
class _ActivityIndicator extends StatelessWidget {
  const _ActivityIndicator({required this.showTooltip, required this.tooltip});

  final bool showTooltip;
  final String tooltip;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final indicator = SizedBox(
      width: 14,
      height: 14,
      child: CircularProgressIndicator(
        strokeWidth: 1.5,
        valueColor: AlwaysStoppedAnimation(theme.colorScheme.primary),
      ),
    );
    if (!showTooltip) return indicator;
    return Tooltip(message: tooltip, child: indicator);
  }
}

/// Queued indicator (waiting for JSF queue permit).
class _QueuedIndicator extends StatelessWidget {
  const _QueuedIndicator({required this.showTooltip, required this.tooltip});

  final bool showTooltip;
  final String tooltip;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final indicator = Icon(
      Icons.schedule,
      size: 14,
      color: theme.colorScheme.onSurfaceVariant,
    );
    if (!showTooltip) return indicator;
    return Tooltip(message: tooltip, child: indicator);
  }
}

/// Subtle "fresh" indicator with last updated time.
class _FreshIndicator extends StatelessWidget {
  const _FreshIndicator({
    required this.showTooltip,
    required this.lastSuccessAt,
    required this.l10n,
  });

  final bool showTooltip;
  final DateTime? lastSuccessAt;
  final AppLocalizations l10n;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final timeAgo = lastSuccessAt != null
        ? _formatTimeAgo(context, lastSuccessAt!)
        : '';
    final label = timeAgo.isEmpty
        ? l10n.syncChanged
        : l10n.syncLastUpdated(timeAgo);
    final indicator = Icon(
      Icons.check_circle_outline,
      size: 14,
      color: theme.colorScheme.primary,
    );
    if (!showTooltip) return indicator;
    return Tooltip(message: label, child: indicator);
  }

  String _formatTimeAgo(BuildContext context, DateTime dt) {
    final diff = DateTime.now().difference(dt.toLocal());
    if (diff.inMinutes < 1) return 'just now';
    if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
    if (diff.inHours < 24) return '${diff.inHours}h ago';
    return '${diff.inDays}d ago';
  }
}

/// Stale indicator — data is past soft TTL but still usable.
class _StaleIndicator extends StatelessWidget {
  const _StaleIndicator({
    required this.showTooltip,
    required this.lastSuccessAt,
    required this.l10n,
    this.onRetry,
    this.retryTooltip,
  });

  final bool showTooltip;
  final DateTime? lastSuccessAt;
  final AppLocalizations l10n;
  final VoidCallback? onRetry;
  final String? retryTooltip;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final timeAgo = lastSuccessAt != null
        ? _formatTimeAgo(context, lastSuccessAt!)
        : '';
    final label = timeAgo.isEmpty
        ? l10n.syncStale
        : '$l10n.syncStale ($timeAgo ago)';

    final indicator = Icon(
      Icons.access_time,
      size: 14,
      color: theme.colorScheme.onSurfaceVariant,
    );

    if (onRetry != null) {
      return Tooltip(
        message: retryTooltip ?? l10n.syncTapToRetry,
        child: InkWell(
          onTap: onRetry,
          borderRadius: BorderRadius.circular(12),
          child: Padding(
            padding: const EdgeInsets.all(4),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                indicator,
                const SizedBox(width: 4),
                Text(
                  l10n.syncStale,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    if (!showTooltip) return indicator;
    return Tooltip(message: label, child: indicator);
  }

  String _formatTimeAgo(BuildContext context, DateTime dt) {
    final diff = DateTime.now().difference(dt.toLocal());
    if (diff.inMinutes < 1) return 'just now';
    if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
    if (diff.inHours < 24) return '${diff.inHours}h ago';
    return '${diff.inDays}d ago';
  }
}

/// Unverified indicator — data is past max trusted age.
class _UnverifiedIndicator extends StatelessWidget {
  const _UnverifiedIndicator({
    required this.showTooltip,
    required this.lastSuccessAt,
    required this.l10n,
    this.onRetry,
    this.retryTooltip,
  });

  final bool showTooltip;
  final DateTime? lastSuccessAt;
  final AppLocalizations l10n;
  final VoidCallback? onRetry;
  final String? retryTooltip;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final timeAgo = lastSuccessAt != null
        ? _formatTimeAgo(context, lastSuccessAt!)
        : '';
    final label = timeAgo.isEmpty
        ? l10n.syncStaleOffline
        : '$l10n.syncStaleOffline ($timeAgo ago)';

    final indicator = Icon(
      Icons.warning_amber_rounded,
      size: 14,
      color: theme.colorScheme.tertiary,
    );

    if (onRetry != null) {
      return Tooltip(
        message: retryTooltip ?? l10n.syncTapToRetry,
        child: InkWell(
          onTap: onRetry,
          borderRadius: BorderRadius.circular(12),
          child: Padding(
            padding: const EdgeInsets.all(4),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                indicator,
                const SizedBox(width: 4),
                Text(
                  l10n.syncStaleOffline,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: theme.colorScheme.tertiary,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    if (!showTooltip) return indicator;
    return Tooltip(message: label, child: indicator);
  }

  String _formatTimeAgo(BuildContext context, DateTime dt) {
    final diff = DateTime.now().difference(dt.toLocal());
    if (diff.inMinutes < 1) return 'just now';
    if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
    if (diff.inHours < 24) return '${diff.inHours}h ago';
    return '${diff.inDays}d ago';
  }
}

/// Failure indicator — refresh failed but cached data is still shown.
class _FailureIndicator extends StatelessWidget {
  const _FailureIndicator({
    required this.outcome,
    required this.showTooltip,
    required this.l10n,
    this.onRetry,
    this.retryTooltip,
  });

  final SyncOutcome outcome;
  final bool showTooltip;
  final AppLocalizations l10n;
  final VoidCallback? onRetry;
  final String? retryTooltip;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final indicator = Icon(
      Icons.cloud_off,
      size: 14,
      color: theme.colorScheme.error,
    );

    if (onRetry != null) {
      return Tooltip(
        message: retryTooltip ?? l10n.syncTapToRetry,
        child: InkWell(
          onTap: onRetry,
          borderRadius: BorderRadius.circular(12),
          child: Padding(
            padding: const EdgeInsets.all(4),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                indicator,
                const SizedBox(width: 4),
                Text(
                  l10n.syncFailed,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: theme.colorScheme.error,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    if (!showTooltip) return indicator;
    return Tooltip(message: l10n.syncFailed, child: indicator);
  }
}

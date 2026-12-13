/// Global synchronization indicator for the app shell.
///
/// Aggregates synchronization state across all Tier 1 resources
/// and displays a subtle indicator when any resource is actively
/// syncing or has a meaningful status to report.
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../app/l10n.dart';
import '../../data/sync/resource_spec.dart';
import '../../data/sync/sync_state.dart';
import '../../state/app_state.dart';

/// A subtle global sync indicator for the app shell.
///
/// Shows:
/// - A spinning indicator if ANY resource is actively syncing
/// - A badge with count if resources have stale/failed status
/// - Nothing if everything is fresh and idle
///
/// Taps open a bottom sheet with per-resource details.
class GlobalSyncIndicator extends StatefulWidget {
  /// Creates an indicator observing [state].
  const GlobalSyncIndicator({super.key, required this.state});

  /// The app state to observe.
  final AppState state;

  @override
  State<GlobalSyncIndicator> createState() => _GlobalSyncIndicatorState();
}

class _GlobalSyncIndicatorState extends State<GlobalSyncIndicator> {
  late final List<ResourceSpec<Object?>> _tier1Resources;

  @override
  void initState() {
    super.initState();
    _tier1Resources = ResourceCatalog.tier1;
    widget.state.syncCoordinator.addListener(_onStateChanged);
  }

  @override
  void dispose() {
    widget.state.syncCoordinator.removeListener(_onStateChanged);
    super.dispose();
  }

  void _onStateChanged() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;

    var anySyncing = false;
    var anyQueued = false;
    var staleCount = 0;
    var failedCount = 0;
    var unverifiedCount = 0;

    for (final spec in _tier1Resources) {
      final syncState = widget.state.syncStateFor(spec.id);
      if (syncState.activity == SyncActivity.syncing) {
        anySyncing = true;
      } else if (syncState.activity == SyncActivity.queued) {
        anyQueued = true;
      }
      if (syncState.freshness == Freshness.stale) staleCount++;
      if (syncState.freshness == Freshness.unverified) unverifiedCount++;
      if (syncState.hasUsableValue &&
          (syncState.lastOutcome == SyncOutcome.offline ||
              syncState.lastOutcome == SyncOutcome.formatError ||
              syncState.lastOutcome == SyncOutcome.persistenceError)) {
        failedCount++;
      }
    }

    // Nothing to show if everything is fresh and idle
    if (!anySyncing &&
        !anyQueued &&
        staleCount == 0 &&
        failedCount == 0 &&
        unverifiedCount == 0) {
      return const SizedBox.shrink();
    }

    return Tooltip(
      message: _tooltip(
        anySyncing,
        anyQueued,
        staleCount,
        failedCount,
        unverifiedCount,
        l10n,
      ),
      child: InkWell(
        onTap: _showDetails,
        borderRadius: BorderRadius.circular(16),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (anySyncing)
                SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(
                    strokeWidth: 1.5,
                    valueColor: AlwaysStoppedAnimation(
                      theme.colorScheme.primary,
                    ),
                  ),
                )
              else if (anyQueued)
                Icon(
                  Icons.schedule,
                  size: 14,
                  color: theme.colorScheme.onSurfaceVariant,
                )
              else if (unverifiedCount > 0)
                Icon(
                  Icons.warning_amber_rounded,
                  size: 14,
                  color: theme.colorScheme.tertiary,
                )
              else if (failedCount > 0)
                Icon(Icons.cloud_off, size: 14, color: theme.colorScheme.error)
              else if (staleCount > 0)
                Icon(
                  Icons.access_time,
                  size: 14,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              if (staleCount > 0 || failedCount > 0 || unverifiedCount > 0) ...[
                const SizedBox(width: 4),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 1,
                  ),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.primaryContainer,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    '${staleCount + failedCount + unverifiedCount}',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.onPrimaryContainer,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  String _tooltip(
    bool anySyncing,
    bool anyQueued,
    int staleCount,
    int failedCount,
    int unverifiedCount,
    AppLocalizations l10n,
  ) {
    final parts = <String>[];
    if (anySyncing) parts.add(l10n.syncRefreshing);
    if (anyQueued) parts.add('Queued');
    if (staleCount > 0) parts.add('$staleCount stale');
    if (unverifiedCount > 0) parts.add('$unverifiedCount unverified');
    if (failedCount > 0) parts.add('$failedCount failed');
    return parts.join(', ');
  }

  void _showDetails() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (context) => _GlobalSyncDetailsSheet(state: widget.state),
    );
  }
}

/// Bottom sheet showing per-resource sync details.
class _GlobalSyncDetailsSheet extends StatefulWidget {
  const _GlobalSyncDetailsSheet({required this.state});

  final AppState state;

  @override
  State<_GlobalSyncDetailsSheet> createState() =>
      _GlobalSyncDetailsSheetState();
}

class _GlobalSyncDetailsSheetState extends State<_GlobalSyncDetailsSheet> {
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    final resources = ResourceCatalog.tier1;

    return SafeArea(
      child: DraggableScrollableSheet(
        initialChildSize: 0.5,
        minChildSize: 0.3,
        maxChildSize: 0.9,
        expand: false,
        builder: (context, scrollController) => Column(
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                children: [
                  Text(
                    l10n.syncDetailsTitle,
                    style: theme.textTheme.titleMedium,
                  ),
                  const Spacer(),
                  IconButton(
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.pop(context),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: ListView.builder(
                controller: scrollController,
                padding: const EdgeInsets.all(16),
                itemCount: resources.length,
                itemBuilder: (context, index) {
                  final spec = resources[index];
                  final syncState = widget.state.syncStateFor(spec.id);
                  return _ResourceSyncTile(
                    resourceId: spec.id,
                    syncState: syncState,
                    l10n: l10n,
                    theme: theme,
                    onRetry: () => _retryResource(spec, context),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _retryResource(ResourceSpec<Object?> spec, BuildContext context) {
    // Trigger retry via the appropriate AppState method
    // This is a best-effort; specific resources have specific refresh methods
    switch (spec.id) {
      case 'profile':
        unawaited(widget.state.refresh());
        break;
      case 'enrollments':
        unawaited(widget.state.refresh());
        break;
      case 'schedule':
        unawaited(widget.state.refresh());
        break;
      case 'courses':
        widget.state.classicContent.refreshCourses();
        break;
      case 'grades':
        widget.state.refreshGrades();
        break;
      case 'attendance':
        widget.state.classicContent.refreshAttendance();
        break;
      case 'portal_news':
        widget.state.classicContent.refreshNews();
        break;
      case 'activities':
        widget.state.classicContent.refreshActivities();
        break;
      case 'academic_summary':
        widget.state.classicContent.refreshAcademicSummary();
        break;
    }
    Navigator.pop(context);
  }
}

class _ResourceSyncTile extends StatelessWidget {
  const _ResourceSyncTile({
    required this.resourceId,
    required this.syncState,
    required this.l10n,
    required this.theme,
    required this.onRetry,
  });

  final String resourceId;
  final SyncState syncState;
  final AppLocalizations l10n;
  final ThemeData theme;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final label = _resourceLabel(resourceId);
    final (icon, color, statusText) = _statusInfo(syncState);
    final showRetry =
        syncState.hasUsableValue &&
        (syncState.lastOutcome == SyncOutcome.offline ||
            syncState.lastOutcome == SyncOutcome.formatError ||
            syncState.lastOutcome == SyncOutcome.persistenceError);

    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: ListTile(
        leading: Icon(icon, color: color),
        title: Text(label),
        subtitle: Text(statusText),
        trailing: showRetry
            ? TextButton(onPressed: onRetry, child: Text(l10n.retryButton))
            : syncState.activity == SyncActivity.syncing
            ? SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(strokeWidth: 1.5),
              )
            : null,
      ),
    );
  }

  String _resourceLabel(String id) {
    switch (id) {
      case 'profile':
        return 'Profile';
      case 'enrollments':
        return 'Enrollments';
      case 'schedule':
        return 'Schedule';
      case 'courses':
        return 'Classes';
      case 'grades':
        return 'Grades';
      case 'attendance':
        return 'Attendance';
      case 'portal_news':
        return 'Portal news';
      case 'activities':
        return 'Activities';
      case 'academic_summary':
        return 'Academic summary';
      default:
        return id;
    }
  }

  (IconData, Color, String) _statusInfo(SyncState s) {
    if (s.activity == SyncActivity.syncing) {
      return (Icons.sync, theme.colorScheme.primary, l10n.syncRefreshing);
    }
    if (s.activity == SyncActivity.queued) {
      return (Icons.schedule, theme.colorScheme.onSurfaceVariant, 'Queued');
    }
    if (!s.hasUsableValue) {
      return (Icons.cloud_off, theme.colorScheme.onSurfaceVariant, 'No data');
    }
    switch (s.freshness) {
      case Freshness.fresh:
        if (s.lastOutcome == SyncOutcome.success ||
            s.lastOutcome == SyncOutcome.unchanged) {
          return (
            Icons.check_circle_outline,
            theme.colorScheme.primary,
            'Up to date',
          );
        }
        return (Icons.check_circle_outline, theme.colorScheme.primary, 'Fresh');
      case Freshness.stale:
        return (
          Icons.access_time,
          theme.colorScheme.onSurfaceVariant,
          l10n.syncStale,
        );
      case Freshness.unverified:
        return (
          Icons.warning_amber_rounded,
          theme.colorScheme.tertiary,
          l10n.syncStaleOffline,
        );
      case Freshness.unknown:
        return (
          Icons.help_outline,
          theme.colorScheme.onSurfaceVariant,
          'Unknown',
        );
    }
  }
}

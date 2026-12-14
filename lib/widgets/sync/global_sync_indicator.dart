/// Global synchronization *details* affordance for the app shell.
///
/// This widget is **not** a global status surface. The only global status
/// surface is the app-level `CacheStatusBanner`, which reports the offline /
/// unverified / repeated-incomplete conditions; the per-screen
/// `SyncStatusIndicator` owns refresh-in-progress and per-resource staleness
/// (outline §7.8).
///
/// What is left here is a navigation affordance: tapping it opens a bottom
/// sheet with one tile per Tier 1 resource, its current status and the retry
/// actions that already exist. The affordance itself is deliberately
/// *neutral*: the very same icon is rendered for every condition, so it never
/// duplicates the banner's message, and it shows no count, no spinner and no
/// warning icon (outline §7.8, G4).
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../app/l10n.dart';
import '../../data/sync/resource_spec.dart';
import '../../data/sync/sync_state.dart';
import '../../state/app_state.dart';

/// A neutral affordance that opens the per-resource synchronization details.
///
/// The indicator hides itself when every Tier 1 resource is fresh, idle and
/// successful, so the app shell stays clean (outline R-3). What it renders
/// when it is visible carries no status of its own: it is always the same
/// neutral icon with the same tooltip, and tapping it opens the details sheet
/// that lists the per-resource state and the retry actions.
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
    if (!_hasSomethingToReport()) return const SizedBox.shrink();

    final theme = Theme.of(context);
    final l10n = context.l10n;

    return Tooltip(
      message: l10n.syncDetailsTitle,
      child: InkWell(
        onTap: _showDetails,
        borderRadius: BorderRadius.circular(16),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          child: Icon(
            Icons.info_outline,
            size: 18,
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ),
    );
  }

  /// Whether the details sheet has anything worth opening.
  ///
  /// The predicate is the one the indicator had before the global status
  /// moved to the banner: a resource that is busy, that is no longer fresh or
  /// whose last attempt failed. It only decides whether the affordance is
  /// shown at all — never *what* is shown, because the affordance is neutral.
  bool _hasSomethingToReport() {
    for (final spec in _tier1Resources) {
      final syncState = widget.state.syncStateFor(spec.id);
      if (syncState.activity != SyncActivity.idle) return true;
      if (syncState.freshness == Freshness.stale ||
          syncState.freshness == Freshness.unverified) {
        return true;
      }
      if (syncState.hasUsableValue &&
          (syncState.lastOutcome == SyncOutcome.offline ||
              syncState.lastOutcome == SyncOutcome.formatError ||
              syncState.lastOutcome == SyncOutcome.persistenceError)) {
        return true;
      }
    }
    return false;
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

  /// The localized name of a resource.
  ///
  /// The name comes from the same keys the rest of the app uses, so the sheet
  /// speaks the app's language instead of a hardcoded English label.
  String _resourceLabel(String id) {
    switch (id) {
      case 'profile':
        return l10n.profileTitle;
      case 'enrollments':
        return l10n.syncResourceEnrollments;
      case 'schedule':
        return l10n.scheduleTitle;
      case 'courses':
        return l10n.coursesTitle;
      case 'grades':
        return l10n.gradesTitle;
      case 'attendance':
        return l10n.attendanceTitle;
      case 'portal_news':
        return l10n.newsCardTitle;
      case 'activities':
        return l10n.activitiesCardTitle;
      case 'academic_summary':
        return l10n.academicSummaryTitle;
      default:
        return id;
    }
  }

  (IconData, Color, String) _statusInfo(SyncState s) {
    if (s.activity == SyncActivity.syncing) {
      return (Icons.sync, theme.colorScheme.primary, l10n.syncRefreshing);
    }
    if (s.activity == SyncActivity.queued) {
      return (
        Icons.schedule,
        theme.colorScheme.onSurfaceVariant,
        l10n.syncQueued,
      );
    }
    if (!s.hasUsableValue) {
      return (
        Icons.help_outline,
        theme.colorScheme.onSurfaceVariant,
        l10n.syncNoData,
      );
    }
    switch (s.freshness) {
      case Freshness.fresh:
        if (s.lastOutcome == SyncOutcome.success ||
            s.lastOutcome == SyncOutcome.unchanged) {
          return (
            Icons.check_circle_outline,
            theme.colorScheme.primary,
            l10n.syncUpToDate,
          );
        }
        return (
          Icons.check_circle_outline,
          theme.colorScheme.primary,
          l10n.syncFresh,
        );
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
          l10n.syncUnverified,
        );
      case Freshness.unknown:
        return (
          Icons.help_outline,
          theme.colorScheme.onSurfaceVariant,
          l10n.syncUnknown,
        );
    }
  }
}
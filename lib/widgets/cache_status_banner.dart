/// The one global cache-status banner (plan §9, outline §7).
///
/// The banner is *state-driven*: it reflects a condition that is still true,
/// so it has no dismissal and no timer. It renders at most one condition line
/// and owns no state of its own — every decision is derived from the
/// [SyncCoordinator]'s aggregate ([SyncResourceState]) on each build.
///
/// The banner never asks the device whether it is online: it reports what
/// happened to the cached data of the affected resources, which is a
/// per-resource fact and not a device-wide connectivity claim.
library;

import 'package:material_ui/material_ui.dart';

import '../app/l10n.dart';
import '../data/sync/resource_spec.dart';
import '../data/sync/sync_coordinator.dart';
import '../data/sync/sync_state.dart';

/// The condition a [CacheStatusBanner] reports.
///
/// The declaration order is the presentation precedence (outline §7.1):
/// offline first, then unverified, then repeated incomplete.
enum CacheStatusCondition {
  /// A scope could not be refreshed because the network was unreachable, and
  /// the cached value is still being shown.
  offline,

  /// A scope's cached value is past its maximum trusted age.
  unverified,

  /// A scope could not be verified three times in a row.
  incomplete,
}

/// A compact banner that reports the global cache status.
///
/// It shows exactly one of three conditions and nothing else:
///
/// * [CacheStatusCondition.offline] — a scope could not be refreshed and its
///   cached value is being shown;
/// * [CacheStatusCondition.unverified] — a scope's cached value is past its
///   maximum trusted age;
/// * [CacheStatusCondition.incomplete] — a scope could not be verified three
///   times in a row.
///
/// A scope that holds no usable value never activates a condition: there is
/// nothing to show, and the screen-level error state owns that case.
///
/// The banner has no dismissal (the condition is still true while it is
/// visible), no retry action (the existing surfaces own retrying) and no
/// timer. It appears and disappears with the state it reports.
class CacheStatusBanner extends StatefulWidget {
  /// Creates a banner driven by [coordinator].
  const CacheStatusBanner({super.key, required this.coordinator});

  /// The coordinator whose aggregate drives the banner.
  final SyncCoordinator coordinator;

  /// The condition [coordinator] currently reports, or null when there is
  /// nothing to report.
  ///
  /// The precedence is fixed: the conditions are tested in the order of
  /// [CacheStatusCondition], and within one condition the first resource in
  /// the catalog order wins. The text is the same for every resource, so the
  /// choice only makes the result deterministic.
  ///
  /// A resource that is being refreshed right now is skipped: the
  /// per-screen indicator owns a refresh in progress (outline §7.2).
  ///
  /// The per-scope states are left untouched — the banner is a projection of
  /// them, never a second owner of them.
  static CacheStatusCondition? conditionFor(SyncCoordinator coordinator) {
    // No bound account: there is no cache to report on.
    if (coordinator.accountKey == null) return null;

    final aggregates = <SyncResourceState>[
      for (final spec in ResourceCatalog.tier1)
        coordinator.resourceState(spec.id),
    ];

    for (final condition in CacheStatusCondition.values) {
      for (final aggregate in aggregates) {
        // A refresh in progress belongs to the per-screen indicator.
        if (aggregate.activity == SyncActivity.syncing) continue;
        final active = switch (condition) {
          CacheStatusCondition.offline => aggregate.hasOfflineScopeWithCache,
          CacheStatusCondition.unverified =>
            aggregate.hasUnverifiedScopeWithCache,
          CacheStatusCondition.incomplete =>
            aggregate.hasRepeatedIncompleteWithCache,
        };
        if (active) return condition;
      }
    }
    return null;
  }

  @override
  State<CacheStatusBanner> createState() => _CacheStatusBannerState();
}

class _CacheStatusBannerState extends State<CacheStatusBanner> {
  @override
  void initState() {
    super.initState();
    widget.coordinator.addListener(_onStateChanged);
  }

  @override
  void didUpdateWidget(CacheStatusBanner oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.coordinator == widget.coordinator) return;
    oldWidget.coordinator.removeListener(_onStateChanged);
    widget.coordinator.addListener(_onStateChanged);
  }

  @override
  void dispose() {
    widget.coordinator.removeListener(_onStateChanged);
    super.dispose();
  }

  void _onStateChanged() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final condition = CacheStatusBanner.conditionFor(widget.coordinator);
    if (condition == null) return const SizedBox.shrink();

    final theme = Theme.of(context);
    final l10n = context.l10n;
    final (message, icon, color) = switch (condition) {
      CacheStatusCondition.offline => (
        l10n.syncBannerOffline,
        Icons.cloud_off,
        theme.colorScheme.error,
      ),
      CacheStatusCondition.unverified => (
        l10n.syncBannerUnverified,
        Icons.schedule,
        theme.colorScheme.tertiary,
      ),
      CacheStatusCondition.incomplete => (
        l10n.syncBannerIncomplete,
        Icons.warning_amber_rounded,
        theme.colorScheme.error,
      ),
    };

    return Semantics(
      liveRegion: true,
      container: true,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: color.withValues(alpha: .08),
          border: Border.all(color: color.withValues(alpha: .5)),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Row(
          children: [
            Icon(icon, size: 18, color: color),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                message,
                style: theme.textTheme.bodySmall?.copyWith(color: color),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

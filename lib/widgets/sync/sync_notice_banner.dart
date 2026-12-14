/// Dismissible banner for synchronization notices.
///
/// Renders a Material 3 banner for [SyncNoticeKind.changed],
/// [SyncNoticeKind.failed], [SyncNoticeKind.staleOffline].
/// Does not show banners for [SyncNoticeKind.started] or [SyncNoticeKind.succeeded]
/// (those are handled by [SyncStatusIndicator]).
///
/// The banner is self-dismissing after a timeout and can be manually dismissed.
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../app/l10n.dart';
import '../../data/sync/sync_notice.dart';
import '../../state/app_state.dart';

/// A banner that displays a single [SyncNotice].
///
/// If [onDismiss] is provided, the notice is removed from the coordinator
/// when the user dismisses it. If [onRetry] is provided, a retry action
/// is shown for actionable notices (failed, staleOffline).
class SyncNoticeBanner extends StatefulWidget {
  /// Creates a banner for [notice].
  const SyncNoticeBanner({
    super.key,
    required this.notice,
    this.onDismiss,
    this.onRetry,
    this.autoDismiss = const Duration(seconds: 10),
  });

  /// The notice to display.
  final SyncNotice notice;

  /// Called when the user dismisses the banner.
  final VoidCallback? onDismiss;

  /// Called when the user taps retry (for failed/staleOffline).
  final VoidCallback? onRetry;

  /// Duration after which the banner auto-dismisses.
  /// Set to null to disable auto-dismiss.
  final Duration? autoDismiss;

  @override
  State<SyncNoticeBanner> createState() => _SyncNoticeBannerState();
}

class _SyncNoticeBannerState extends State<SyncNoticeBanner> {
  Timer? _timer;
  bool _dismissed = false;

  @override
  void initState() {
    super.initState();
    if (widget.autoDismiss != null) {
      _timer = Timer(widget.autoDismiss!, _dismiss);
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _dismiss() {
    if (!_dismissed) {
      _dismissed = true;
      widget.onDismiss?.call();
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);

    // Only show banners for actionable/meaningful notices
    if (!_shouldShowBanner(widget.notice.kind)) {
      return const SizedBox.shrink();
    }

    final (icon, label, actionLabel) = _bannerContent(widget.notice, l10n);
    final showRetry =
        widget.onRetry != null &&
        (widget.notice.kind == SyncNoticeKind.failed ||
            widget.notice.kind == SyncNoticeKind.staleOffline);

    return MaterialBanner(
      leading: Icon(icon, color: theme.colorScheme.onSurfaceVariant),
      content: Text(label),
      actions: [
        if (showRetry)
          TextButton(
            onPressed: () {
              _dismiss();
              widget.onRetry?.call();
            },
            child: Text(actionLabel),
          ),
        TextButton(onPressed: _dismiss, child: Text(l10n.dialogCancel)),
      ],
    );
  }

  bool _shouldShowBanner(SyncNoticeKind kind) {
    switch (kind) {
      case SyncNoticeKind.changed:
      case SyncNoticeKind.failed:
      case SyncNoticeKind.staleOffline:
        return true;
      case SyncNoticeKind.started:
      case SyncNoticeKind.succeeded:
        return false;
    }
  }

  (IconData, String, String) _bannerContent(
    SyncNotice notice,
    AppLocalizations l10n,
  ) {
    switch (notice.kind) {
      case SyncNoticeKind.changed:
        return (Icons.sync, l10n.syncChanged, l10n.retryButton);
      case SyncNoticeKind.failed:
        return (Icons.cloud_off, l10n.syncFailed, l10n.retryButton);
      case SyncNoticeKind.staleOffline:
        return (
          Icons.warning_amber_rounded,
          l10n.syncStaleOffline,
          l10n.retryButton,
        );
      case SyncNoticeKind.started:
      case SyncNoticeKind.succeeded:
        return (Icons.info_outline, '', l10n.retryButton);
    }
  }
}

/// A widget that listens to [AppState] and shows banners for relevant notices.
///
/// Intended to be placed at the application level (inside MaterialApp.builder)
/// so it can show banners via the root ScaffoldMessenger and persist across
/// navigation. It renders its [child] and only adds banner-showing logic.
class SyncNoticeListener extends StatefulWidget {
  /// Creates a listener that shows banners for notices matching [resourceFilter].
  ///
  /// If [resourceFilter] is null, shows banners for all resources.
  /// If [resourceFilter] is provided, only shows banners for that resource.
  const SyncNoticeListener({
    super.key,
    required this.state,
    required this.child,
    this.resourceFilter,
    this.onRetry,
    this.autoDismiss = const Duration(seconds: 10),
  });

  /// The app state to observe.
  final AppState state;

  /// The child widget to render.
  final Widget child;

  /// Optional resource filter (e.g., 'grades', 'attendance').
  final String? resourceFilter;

  /// Called when user taps retry on an actionable notice.
  /// Receives the notice that triggered the retry.
  final void Function(SyncNotice notice)? onRetry;

  /// Auto-dismiss duration for banners.
  final Duration? autoDismiss;

  @override
  State<SyncNoticeListener> createState() => _SyncNoticeListenerState();
}

class _SyncNoticeListenerState extends State<SyncNoticeListener> {
  final Set<String> _seenNoticeIds = {};

  @override
  void initState() {
    super.initState();
    widget.state.addListener(_onStateChanged);
  }

  @override
  void dispose() {
    widget.state.removeListener(_onStateChanged);
    super.dispose();
  }

  void _onStateChanged() {
    if (!mounted) return;
    setState(() {});
  }

  String _noticeKey(SyncNotice notice) {
    return '${notice.resource}#${notice.scopeTag ?? ''}#${notice.kind.name}#${notice.at.millisecondsSinceEpoch}';
  }

  @override
  Widget build(BuildContext context) {
    final notices = widget.resourceFilter != null
        ? widget.state.syncNotices
              .where((n) => n.resource == widget.resourceFilter)
              .toList()
        : widget.state.syncNotices;

    // Show only the most recent relevant notice that we haven't shown yet
    for (final notice in notices.reversed) {
      final key = _noticeKey(notice);
      if (!_seenNoticeIds.contains(key) && _shouldShow(notice)) {
        _seenNoticeIds.add(key);
        // Show banner in a post-frame callback to avoid build conflicts
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          _showBanner(context, notice);
        });
        break;
      }
    }

    return widget.child;
  }

  /// Whether [notice] is rendered as a global banner.
  ///
  /// Only `changed` notices are rendered globally: they are the "updated"
  /// affordance of the notice feed. `failed` and `staleOffline` describe
  /// conditions that are owned by the app-level `CacheStatusBanner` (and, when
  /// there is no usable cached value, by the screen's own error state), so
  /// rendering them here would put two global banners on screen for the same
  /// condition (outline §7.8, G5).
  ///
  /// The notice feed itself is unchanged: the notices are still emitted and
  /// still listed, they are simply not turned into a second global banner.
  bool _shouldShow(SyncNotice notice) {
    return notice.kind == SyncNoticeKind.changed;
  }

  void _showBanner(BuildContext context, SyncNotice notice) {
    ScaffoldMessenger.of(context).showMaterialBanner(
      MaterialBanner(
        leading: Icon(
          _iconForKind(notice.kind),
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
        content: Text(_labelForKind(notice.kind, context)),
        actions: [
          if (_showRetry(notice))
            TextButton(
              onPressed: () {
                ScaffoldMessenger.of(context).hideCurrentMaterialBanner();
                widget.onRetry?.call(notice);
              },
              child: Text(context.l10n.retryButton),
            ),
          TextButton(
            onPressed: () =>
                ScaffoldMessenger.of(context).hideCurrentMaterialBanner(),
            child: Text(context.l10n.dialogCancel),
          ),
        ],
      ),
    );
  }

  IconData _iconForKind(SyncNoticeKind kind) {
    switch (kind) {
      case SyncNoticeKind.changed:
        return Icons.sync;
      case SyncNoticeKind.failed:
        return Icons.cloud_off;
      case SyncNoticeKind.staleOffline:
        return Icons.warning_amber_rounded;
      case SyncNoticeKind.started:
      case SyncNoticeKind.succeeded:
        return Icons.info_outline;
    }
  }

  String _labelForKind(SyncNoticeKind kind, BuildContext context) {
    final l10n = context.l10n;
    switch (kind) {
      case SyncNoticeKind.changed:
        return l10n.syncChanged;
      case SyncNoticeKind.failed:
        return l10n.syncFailed;
      case SyncNoticeKind.staleOffline:
        return l10n.syncStaleOffline;
      case SyncNoticeKind.started:
      case SyncNoticeKind.succeeded:
        return '';
    }
  }

  bool _showRetry(SyncNotice notice) {
    return notice.kind == SyncNoticeKind.failed ||
        notice.kind == SyncNoticeKind.staleOffline;
  }
}

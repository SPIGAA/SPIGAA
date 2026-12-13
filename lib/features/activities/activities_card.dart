import 'package:material_ui/material_ui.dart';

import '../../app/l10n.dart';
import '../../data/classic/classic.dart';
import '../../data/sync/resource_spec.dart';
import '../../domain/activity_ordering.dart';
import '../../state/app_state.dart';
import '../../widgets/sync.dart';
import '../classic/classic_data_controller.dart';
import '../classic/classic_error_text.dart';
import '../classic/classic_link_screen.dart';
import 'activity_tile.dart';
import 'activities_screen.dart';

/// Home card with the portal's activities — upcoming tests and
/// assignments first (three shown; "see all" opens the full list).
///
/// Hidden while the SIGAA isn't linked — same contract as the news
/// card: errors and the re-link offer render inside the card so the feature
/// is self-explanatory.
class ActivitiesCard extends StatefulWidget {
  const ActivitiesCard({super.key, required this.state});

  final AppState state;

  @override
  State<ActivitiesCard> createState() => _ActivitiesCardState();
}

class _ActivitiesCardState extends State<ActivitiesCard> {
  static const int _previewCount = 3;

  late bool _lastLinked = widget.state.classicLinked;

  @override
  void initState() {
    super.initState();
    widget.state.addListener(_onStateChanged);
    widget.state.classicContent.addListener(_onContentChanged);
    // Deferred: starting a fresh fetch notifies the shared controller, which
    // may otherwise rebuild an already-mounted sibling card mid-build.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (widget.state.classicLinked) {
        widget.state.classicContent.ensureActivities();
      }
    });
  }

  @override
  void dispose() {
    widget.state.removeListener(_onStateChanged);
    widget.state.classicContent.removeListener(_onContentChanged);
    super.dispose();
  }

  /// Reloads through the controller after link/session transitions. `ensure`
  /// is idempotent, so an already loaded or in-flight slot is untouched.
  void _onStateChanged() {
    if (!mounted) return;
    final linked = widget.state.classicLinked;
    final linkedChanged = linked != _lastLinked;
    _lastLinked = linked;
    if (linkedChanged || linked) setState(() {});
    if (linked) widget.state.classicContent.ensureActivities();
  }

  void _onContentChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _refresh() {
    if (!widget.state.classicLinked) return Future<void>.value();
    return widget.state.classicContent.refreshActivities();
  }

  /// A session that the transport already reports as needing a re-link wins
  /// over stale controller data, matching the previous card behaviour.
  Object? _error() {
    final controller = widget.state.classicContent;
    if (widget.state.classicData.status == ClassicDataStatus.needsRelink) {
      return const ClassicNeedsRelinkException();
    }
    return controller.activitiesError;
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.state.classicLinked) return const SizedBox.shrink();

    final theme = Theme.of(context);
    final l10n = context.l10n;
    final items = widget.state.classicContent.activities;

    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    l10n.activitiesCardTitle,
                    style: theme.textTheme.titleSmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
                SyncStatusIndicator(
                  state: widget.state.syncStateFor(ResourceCatalog.activities.id),
                  onRetry: _refresh,
                  retryTooltip: l10n.syncTapToRetry,
                ),
                if (items != null && items.isNotEmpty)
                  TextButton(
                    onPressed: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => ActivitiesScreen(state: widget.state),
                      ),
                    ),
                    child: Text(l10n.newsSeeAll),
                  ),
              ],
            ),
            ..._content(l10n),
          ],
        ),
      ),
    );
  }

  List<Widget> _content(AppLocalizations l10n) {
    final error = _error();
    if (error != null) {
      final relink = classicNeedsRelink(error);
      return [
        Text(
          classicErrorText(error, l10n),
          style: Theme.of(context).textTheme.bodySmall,
        ),
        Align(
          alignment: Alignment.centerRight,
          child: TextButton(
            onPressed: relink
                ? () => Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => ClassicLinkScreen(state: widget.state),
                    ),
                  )
                : _refresh,
            child: Text(relink ? l10n.classicLinkButton : l10n.retryButton),
          ),
        ),
      ];
    }

    final items = widget.state.classicContent.activities;
    if (items == null) {
      return const [
        Padding(
          padding: EdgeInsets.symmetric(vertical: 12),
          child: Center(
            heightFactor: 1,
            child: SizedBox(
              width: 24,
              height: 24,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          ),
        ),
      ];
    }
    if (items.isEmpty) {
      return [
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Text(
            l10n.activitiesEmpty,
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ),
      ];
    }

    final shown = orderActivities(items)
        .take(_previewCount)
        .toList(growable: false);
    return [
      for (var i = 0; i < shown.length; i++) ...[
        if (i > 0) const Divider(height: 8),
        ActivityTile(item: shown[i]),
      ],
      const SizedBox(height: 4),
    ];
  }
}

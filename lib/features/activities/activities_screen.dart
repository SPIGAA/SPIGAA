import 'package:material_ui/material_ui.dart';

import '../../app/l10n.dart';
import '../../domain/activity_ordering.dart';
import '../../state/app_state.dart';
import '../../widgets/classic_link_prompt.dart';
import '../../widgets/empty_state_card.dart';
import '../../widgets/responsive_content.dart';
import '../classic/classic_error_text.dart';
import 'activity_tile.dart';

/// All activity rows (the Home card previews three), pending
/// ones first so the deadlines the student still owns lead the list.
/// The shared controller owns the parsed snapshot so this screen does not
/// launch a second scrape when the Home card already loaded the same resource.
class ActivitiesScreen extends StatefulWidget {
  const ActivitiesScreen({super.key, required this.state});

  final AppState state;

  @override
  State<ActivitiesScreen> createState() => _ActivitiesScreenState();
}

class _ActivitiesScreenState extends State<ActivitiesScreen> {
  @override
  void initState() {
    super.initState();
    widget.state.addListener(_onStateChanged);
    widget.state.classicContent.addListener(_onContentChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && widget.state.classicLinked) {
        widget.state.classicContent.ensureActivities();
      }
    });
  }

  @override
  void didUpdateWidget(covariant ActivitiesScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.state == widget.state) return;
    oldWidget.state.removeListener(_onStateChanged);
    oldWidget.state.classicContent.removeListener(_onContentChanged);
    widget.state.addListener(_onStateChanged);
    widget.state.classicContent.addListener(_onContentChanged);
    if (widget.state.classicLinked) {
      widget.state.classicContent.ensureActivities();
    }
  }

  @override
  void dispose() {
    widget.state.removeListener(_onStateChanged);
    widget.state.classicContent.removeListener(_onContentChanged);
    super.dispose();
  }

  void _onStateChanged() {
    if (!mounted) return;
    setState(() {});
    if (widget.state.classicLinked) {
      widget.state.classicContent.ensureActivities();
    }
  }

  void _onContentChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _refresh() {
    if (!widget.state.classicLinked) return Future<void>.value();
    return widget.state.classicContent.refreshActivities();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Scaffold(
      appBar: AppBar(title: Text(l10n.activitiesCardTitle)),
      body: RefreshIndicator(
        onRefresh: _refresh,
        child: ResponsiveContent(maxWidth: 900, child: _body(l10n)),
      ),
    );
  }

  Widget _body(AppLocalizations l10n) {
    if (!widget.state.classicLinked) {
      return ListView(
        padding: const EdgeInsets.all(16),
        children: [
          ClassicLinkPrompt(
            state: widget.state,
            message: l10n.activitiesUnlinked,
          ),
        ],
      );
    }

    final content = widget.state.classicContent;
    final items = content.activities;
    final error = content.activitiesError;
    if (error != null && items == null) {
      return ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (classicNeedsRelink(error))
            ClassicLinkPrompt(
              state: widget.state,
              message: classicErrorText(error, l10n),
            )
          else ...[
            EmptyStateCard(classicErrorText(error, l10n)),
            const SizedBox(height: 16),
            FilledButton.tonal(
              onPressed: _refresh,
              child: Text(l10n.retryButton),
            ),
          ],
        ],
      );
    }

    if (items == null) {
      return ListView(
        children: const [
          SizedBox(
            height: 240,
            child: Center(child: CircularProgressIndicator()),
          ),
        ],
      );
    }

    final isStale = error != null || content.activitiesCacheIsStale;
    final staleMessage = _staleMessage(
      context,
      refreshFailed: error != null,
    );
    if (items.isEmpty) {
      return ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (isStale)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(staleMessage),
            ),
          EmptyStateCard(l10n.activitiesEmpty),
        ],
      );
    }

    final sortedItems = orderActivities(items);
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
      children: [
        if (isStale)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(staleMessage),
          ),
        for (var index = 0; index < sortedItems.length; index++) ...[
          if (index > 0) const Divider(height: 8),
          ActivityTile(item: sortedItems[index]),
        ],
      ],
    );
  }

  String _staleMessage(
    BuildContext context, {
    required bool refreshFailed,
  }) {
    final english = Localizations.localeOf(context).languageCode == 'en';
    if (english) {
      return refreshFailed
          ? 'Showing saved data; SIGAA could not be refreshed.'
          : 'Showing saved data; it may be out of date.';
    }
    return refreshFailed
        ? 'Exibindo dados salvos; não foi possível atualizar o SIGAA.'
        : 'Exibindo dados salvos; eles podem estar desatualizados.';
  }
}

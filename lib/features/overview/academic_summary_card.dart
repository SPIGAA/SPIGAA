import 'package:material_ui/material_ui.dart';

import '../../app/l10n.dart';
import '../../core/models/classic.dart';
import '../../data/classic/classic.dart';
import '../../state/app_state.dart';
import '../classic/classic_data_controller.dart';
import '../classic/classic_error_text.dart';
import '../classic/classic_link_screen.dart';

/// Displays SIGAA's curricular progress and academic indices.
class AcademicSummaryCard extends StatefulWidget {
  const AcademicSummaryCard({super.key, required this.state});

  final AppState state;

  @override
  State<AcademicSummaryCard> createState() => _AcademicSummaryCardState();
}

class _AcademicSummaryCardState extends State<AcademicSummaryCard> {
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
        widget.state.classicContent.ensureAcademicSummary();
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
  /// is idempotent, so an already loaded or in-flight slot is untouched —
  /// important because the 1024px Overview layout recreates this card.
  void _onStateChanged() {
    if (!mounted) return;
    final linked = widget.state.classicLinked;
    final linkedChanged = linked != _lastLinked;
    _lastLinked = linked;
    if (linkedChanged || linked) setState(() {});
    if (linked) widget.state.classicContent.ensureAcademicSummary();
  }

  void _onContentChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _refresh() {
    if (!widget.state.classicLinked) return Future<void>.value();
    return widget.state.classicContent.refreshAcademicSummary();
  }

  /// A session that the transport already reports as needing a re-link wins
  /// over stale controller data, matching the previous card behaviour.
  Object? _error() {
    final controller = widget.state.classicContent;
    if (controller.academicSummary == null &&
        widget.state.classicData.status == ClassicDataStatus.needsRelink) {
      return const ClassicNeedsRelinkException();
    }
    return controller.academicSummaryError;
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.state.classicLinked) return const SizedBox.shrink();

    final theme = Theme.of(context);
    final l10n = context.l10n;
    final error = _error();
    final summary = widget.state.classicContent.academicSummary;
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              l10n.academicSummaryTitle,
              style: theme.textTheme.titleSmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 12),
            if (summary != null) ...[
              if (error != null ||
                  widget.state.classicContent.academicSummaryCacheIsStale)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(
                    (Localizations.localeOf(context).languageCode == 'en'
                        ? (error != null
                              ? 'Showing saved data; SIGAA could not be refreshed.'
                              : 'Showing saved data; it may be out of date.')
                        : (error != null
                              ? 'Exibindo dados salvos; não foi possível atualizar o SIGAA.'
                              : 'Exibindo dados salvos; eles podem estar desatualizados.')),
                    style: theme.textTheme.bodySmall,
                  ),
                ),
              _SummaryContent(summary: summary),
            ] else if (error != null)
              _ErrorContent(
                error: error,
                onRetry: _refresh,
                state: widget.state,
              )
            else if (widget.state.classicContent.academicSummaryLoading)
              const Center(
                child: Padding(
                  padding: EdgeInsets.symmetric(vertical: 12),
                  child: SizedBox(
                    width: 24,
                    height: 24,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _SummaryContent extends StatelessWidget {
  const _SummaryContent({required this.summary});

  final AcademicSummary summary;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final integralization = summary.integralization;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (integralization != null) ...[
          _SectionTitle(title: l10n.integralizationsTitle),
          const SizedBox(height: 10),
          if (integralization.percentComplete case final percent?) ...[
            Row(
              children: [
                Expanded(
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: LinearProgressIndicator(
                      minHeight: 9,
                      value: (percent / 100).clamp(0.0, 1.0),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Text(
                  l10n.integralizationComplete(_number(percent)),
                  style: Theme.of(context).textTheme.labelLarge,
                ),
              ],
            ),
            const SizedBox(height: 12),
          ],
          Wrap(
            spacing: 20,
            runSpacing: 12,
            children: [
              if (integralization.pendingRequiredHours case final value?)
                _HoursValue(
                  label: l10n.integralizationPendingRequired,
                  value: value,
                ),
              if (integralization.pendingElectiveHours case final value?)
                _HoursValue(
                  label: l10n.integralizationPendingElective,
                  value: value,
                ),
              if (integralization.totalCurriculumHours case final value?)
                _HoursValue(
                  label: l10n.integralizationTotalHours,
                  value: value,
                ),
            ],
          ),
        ],
        if (summary.indices.isNotEmpty) ...[
          if (integralization != null) const SizedBox(height: 18),
          _SectionTitle(title: l10n.academicIndicesTitle),
          const SizedBox(height: 8),
          LayoutBuilder(
            builder: (context, constraints) {
              final columns = constraints.maxWidth >= 520 ? 3 : 2;
              return GridView.builder(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                itemCount: summary.indices.length,
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: columns,
                  crossAxisSpacing: 8,
                  mainAxisSpacing: 8,
                  mainAxisExtent: 66,
                ),
                itemBuilder: (context, index) =>
                    _IndexTile(item: summary.indices[index]),
              );
            },
          ),
        ],
      ],
    );
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle({required this.title});

  final String title;

  @override
  Widget build(BuildContext context) =>
      Text(title, style: Theme.of(context).textTheme.titleMedium);
}

class _HoursValue extends StatelessWidget {
  const _HoursValue({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          value,
          style: theme.textTheme.titleMedium?.copyWith(
            fontWeight: FontWeight.w600,
          ),
        ),
        Text(
          label,
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}

class _IndexTile extends StatelessWidget {
  const _IndexTile({required this.item});

  final AcademicIndex item;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Tooltip(
      message: item.title,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: theme.colorScheme.surfaceContainerHighest.withValues(
            alpha: 0.45,
          ),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    item.acronym,
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  Text(
                    item.value,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
            Icon(
              Icons.info_outline,
              size: 16,
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ],
        ),
      ),
    );
  }
}

String _number(double value) => value == value.roundToDouble()
    ? value.toStringAsFixed(0)
    : value.toString();

class _ErrorContent extends StatelessWidget {
  const _ErrorContent({
    required this.error,
    required this.onRetry,
    required this.state,
  });

  final Object error;
  final VoidCallback onRetry;
  final AppState state;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final relink = classicNeedsRelink(error);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(classicErrorText(error, l10n)),
        Align(
          alignment: Alignment.centerRight,
          child: TextButton(
            onPressed: relink
                ? () => Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => ClassicLinkScreen(state: state),
                    ),
                  )
                : onRetry,
            child: Text(relink ? l10n.classicLinkButton : l10n.retryButton),
          ),
        ),
      ],
    );
  }
}

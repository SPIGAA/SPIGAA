import 'package:material_ui/material_ui.dart';

import '../../app/l10n.dart';
import '../../core/models/classic.dart';
import '../../data/classic/classic.dart';
import '../../state/app_state.dart';
import '../classic/classic_data_controller.dart';
import '../classic/classic_error_text.dart';
import '../classic/classic_link_screen.dart';

/// Displays the classic portal's curricular progress and academic indices.
class AcademicSummaryCard extends StatefulWidget {
  const AcademicSummaryCard({super.key, required this.state});

  final AppState state;

  @override
  State<AcademicSummaryCard> createState() => _AcademicSummaryCardState();
}

class _AcademicSummaryCardState extends State<AcademicSummaryCard> {
  late final ClassicApi _api = ClassicApi(widget.state.classicSource);

  AcademicSummary? _summary;
  Object? _error;
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    widget.state.addListener(_onStateChanged);
    _load();
  }

  @override
  void dispose() {
    widget.state.removeListener(_onStateChanged);
    super.dispose();
  }

  void _onStateChanged() {
    if (widget.state.classicLinked &&
        widget.state.classicData.status == ClassicDataStatus.needsRelink) {
      if (_error is! ClassicNeedsRelinkException || _loading) {
        setState(() {
          _error = const ClassicNeedsRelinkException();
          _loading = false;
        });
      }
      return;
    }

    if (widget.state.classicLinked &&
        _summary == null &&
        !_loading &&
        (_error == null || _error is ClassicNeedsRelinkException)) {
      _load();
    }
  }

  Future<void> _load() async {
    if (!widget.state.classicLinked) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final summary = await _api.academicSummary();
      if (!mounted) return;
      setState(() {
        _summary = summary;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error;
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.state.classicLinked) return const SizedBox.shrink();

    final theme = Theme.of(context);
    final l10n = context.l10n;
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
            if (_error case final error?)
              _ErrorContent(error: error, onRetry: _load, state: widget.state)
            else if (_summary case final summary?)
              _SummaryContent(summary: summary)
            else if (_loading)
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

import 'package:material_ui/material_ui.dart';

import '../../app/l10n.dart';
import '../../core/models/quiz.dart';
import '../../data/classic/classic.dart';
import '../../widgets/empty_state_card.dart';
import '../classic/classic_error_text.dart';

/// Read-only summary of a submitted quiz. It never exposes a send control.
class QuizResultScreen extends StatefulWidget {
  const QuizResultScreen({
    super.key,
    required this.title,
    this.load,
    this.result,
    this.fromSubmission = false,
    this.coordinator,
  }) : assert(
         load != null || result != null,
         'either load or result must be provided',
       );

  final String title;
  final Future<QuizResult> Function()? load;
  final QuizResult? result;

  /// True when this screen was opened right after the app sent the attempt.
  final bool fromSubmission;

  /// Suppresses queued navigation while a fetched result is being read.
  final ClassicSessionCoordinator? coordinator;

  @override
  State<QuizResultScreen> createState() => _QuizResultScreenState();
}

class _QuizResultScreenState extends State<QuizResultScreen> {
  late Future<QuizResult> _future;
  ClassicBackgroundGuard? _backgroundGuard;

  @override
  void initState() {
    super.initState();
    _backgroundGuard = widget.coordinator?.suppressBackground(
      'quiz result',
      blockNormal: true,
    );
    widget.coordinator?.cancelPendingNonInteractive();
    _future = widget.result != null
        ? Future.value(widget.result)
        : widget.load!();
  }

  @override
  void dispose() {
    _backgroundGuard?.release();
    super.dispose();
  }

  void _retry() {
    setState(() {
      _future = widget.load!();
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(title: Text(l10n.quizResultTitle)),
      body: FutureBuilder<QuizResult>(
        future: _future,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const Center(child: CircularProgressIndicator());
          }
          if (snapshot.hasError) {
            return ListView(
              padding: const EdgeInsets.all(16),
              children: [
                EmptyStateCard(classicErrorText(snapshot.error!, l10n)),
                const SizedBox(height: 16),
                FilledButton.tonal(
                  onPressed: _retry,
                  child: Text(l10n.retryButton),
                ),
              ],
            );
          }

          final result = snapshot.data!;
          final fields = result.fields;
          final hasSummary =
              result.scoreText != null ||
              result.feedbackText != null ||
              result.sentAtText != null;
          return ListView(
            padding: const EdgeInsets.all(16),
            children: [
              if (widget.fromSubmission)
                Card(
                  color: theme.colorScheme.primaryContainer,
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Row(
                      children: [
                        Icon(
                          Icons.check_circle_outline,
                          color: theme.colorScheme.onPrimaryContainer,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            l10n.quizSentNotice,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: theme.colorScheme.onPrimaryContainer,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              if (widget.fromSubmission) const SizedBox(height: 16),
              Text(
                result.title.isEmpty ? widget.title : result.title,
                style: theme.textTheme.headlineSmall,
              ),
              const SizedBox(height: 16),
              if (fields.isEmpty)
                EmptyStateCard(l10n.quizResultEmpty)
              else if (!hasSummary)
                for (final field in fields)
                  _ResultRow(label: field.label, value: field.value),
              const SizedBox(height: 24),
              if (result.scoreText != null)
                _ResultRow(
                  label: l10n.quizResultScore,
                  value: result.scoreText!,
                ),
              if (result.feedbackText != null)
                _ResultRow(
                  label: l10n.quizResultFeedback,
                  value: result.feedbackText!,
                ),
              if (result.sentAtText != null)
                _ResultRow(
                  label: l10n.quizResultSentAt,
                  value: result.sentAtText!,
                ),
            ],
          );
        },
      ),
    );
  }
}

class _ResultRow extends StatelessWidget {
  const _ResultRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: theme.textTheme.labelMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 4),
          Text(value, style: theme.textTheme.bodyLarge),
        ],
      ),
    );
  }
}

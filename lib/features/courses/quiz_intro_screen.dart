import 'package:material_ui/material_ui.dart';

import '../../app/l10n.dart';
import '../../data/classic/classic.dart';
import '../../data/sync/classic_operation_runner.dart';
import '../../models.dart';
import '../../widgets/empty_state_card.dart';
import '../classic/classic_error_text.dart';
import 'quiz_attempt_screen.dart';
import 'quiz_result_screen.dart';

/// Instructions for one quiz, plus the user-confirmed start/resume action.
///
/// Opening this page ("Responder") does not count an attempt; SIGAA only
/// counts it when "Acessar Questionário" is posted. That is why the risk
/// disclosure is shown before [ClassicApi.startQuizAttempt].
class QuizIntroScreen extends StatefulWidget {
  const QuizIntroScreen({
    super.key,
    required this.api,
    required this.quiz,
    required this.runner,
  });

  final ClassicApi api;
  final Quiz quiz;

  /// Runner of the shared queue; the intro read is one logical operation.
  final ClassicOperationRunner runner;

  @override
  State<QuizIntroScreen> createState() => _QuizIntroScreenState();
}

class _QuizIntroScreenState extends State<QuizIntroScreen> {
  QuizIntro? _intro;
  Object? _error;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final outcome = await widget.runner.run<QuizIntro>(
        label: 'quiz-intro',
        isStale: () => !mounted,
        body: (token) => widget.api.quizIntro(widget.quiz),
      );
      if (!mounted || outcome.skipped) return;
      setState(() {
        _intro = outcome.value!;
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

  Future<void> _start(QuizIntro intro) async {
    final l10n = context.l10n;
    final accepted = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l10n.quizDisclosureTitle),
        content: SingleChildScrollView(child: Text(l10n.quizDisclosureBody)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(l10n.quizCancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(l10n.quizDisclosureAccept),
          ),
        ],
      ),
    );
    if (accepted != true || !mounted) return;

    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => QuizAttemptScreen(
          api: widget.api,
          intro: intro,
          title: widget.quiz.title,
          runner: widget.runner,
        ),
      ),
    );
    if (mounted) _load();
  }

  Future<void> _viewResult(JsfForm form) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => QuizResultScreen(
          title: widget.quiz.title,
          load: () => _loadResult(form),
        ),
      ),
    );
    if (mounted) _load();
  }

  /// Reads a submitted attempt through the shared queue.
  ///
  /// A skipped operation resolves with null: the result screen then shows
  /// nothing instead of an error it cannot fix.
  Future<QuizResult?> _loadResult(JsfForm form) async {
    final outcome = await widget.runner.run<QuizResult>(
      label: 'quiz-result',
      isStale: () => !mounted,
      body: (token) => widget.api.quizResultFromForm(form),
    );
    return outcome.value;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final intro = _intro;

    return Scaffold(
      appBar: AppBar(title: Text(widget.quiz.title)),
      body: _loading
          ? Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const CircularProgressIndicator(),
                  const SizedBox(height: 12),
                  Text(l10n.quizLoadIntro),
                ],
              ),
            )
          : _error != null
          ? ListView(
              padding: const EdgeInsets.all(16),
              children: [
                EmptyStateCard(classicErrorText(_error!, l10n)),
                const SizedBox(height: 16),
                FilledButton.tonal(
                  onPressed: _load,
                  child: Text(l10n.retryButton),
                ),
              ],
            )
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                Text(intro!.title, style: theme.textTheme.headlineSmall),
                if (intro.windowText.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Text(
                    intro.windowText,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
                if (intro.attemptsText.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    intro.attemptsText,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
                if (intro.hasActiveAttempt) ...[
                  const SizedBox(height: 16),
                  Card(
                    color: theme.colorScheme.secondaryContainer,
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(
                            Icons.timer_outlined,
                            color: theme.colorScheme.onSecondaryContainer,
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Text(
                              l10n.quizActiveAttempt,
                              style: theme.textTheme.bodyMedium?.copyWith(
                                color: theme.colorScheme.onSecondaryContainer,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
                if (intro.instructions.isNotEmpty) ...[
                  const SizedBox(height: 20),
                  Text(
                    l10n.quizInstructions,
                    style: theme.textTheme.titleMedium,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    intro.instructions,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
                const SizedBox(height: 24),
                if (intro.accessForm != null)
                  FilledButton.icon(
                    onPressed: () => _start(intro),
                    icon: const Icon(Icons.play_arrow),
                    label: Text(
                      intro.hasActiveAttempt
                          ? l10n.quizResumeAttempt
                          : l10n.quizStartAttempt,
                    ),
                  ),
                if (intro.resultForm != null) ...[
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    onPressed: () => _viewResult(intro.resultForm!),
                    icon: const Icon(Icons.visibility_outlined),
                    label: Text(l10n.quizViewResult),
                  ),
                ],
                if (intro.accessForm == null && intro.resultForm == null)
                  EmptyStateCard(l10n.quizResultEmpty),
              ],
            ),
    );
  }
}

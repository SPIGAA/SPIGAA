import 'package:material_ui/material_ui.dart';
import 'package:html/dom.dart' hide Text;

import '../../app/l10n.dart';
import '../../data/classic/classic.dart';
import '../../data/sync/classic_operation_runner.dart';
import '../../models.dart';
import '../../widgets/empty_state_card.dart';
import '../classic/classic_error_text.dart';
import 'quiz_intro_screen.dart';
import 'quiz_result_screen.dart';
import 'quiz_tile.dart';

/// Quiz tab (source label: "Questionários"). Rows with attempts left open the
/// answering flow on tap, even after a previous submission; rows with no
/// attempts left open the read-only summary. Starting/sending always require
/// the user's explicit confirmation.
class QuizzesTab extends StatefulWidget {
  const QuizzesTab({
    super.key,
    required this.api,
    required this.base,
    required this.runner,
  });

  final ClassicApi api;
  final Document base;

  /// Runner of the shared queue; the tab's read is one logical operation.
  final ClassicOperationRunner runner;

  @override
  State<QuizzesTab> createState() => _QuizzesTabState();
}

class _QuizzesTabState extends State<QuizzesTab>
    with AutomaticKeepAliveClientMixin {
  List<Quiz>? _questionarios;
  Object? _error;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _error = null);
    try {
      final outcome = await widget.runner.run<List<Quiz>>(
        label: 'class-quizzes',
        isStale: () => !mounted,
        body: (token) => widget.api.quizzes(widget.base),
      );
      if (!mounted || outcome.skipped) return;
      setState(() => _questionarios = outcome.value!);
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = e);
    }
  }

  Future<void> _openQuiz(Quiz quiz) async {
    if (quiz.canRespond && quiz.openAnswersForm != null) {
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => QuizIntroScreen(
            api: widget.api,
            quiz: quiz,
            runner: widget.runner,
          ),
        ),
      );
    } else if (quiz.submitted && quiz.viewAnswersForm != null) {
      await _openResult(quiz);
      return;
    } else {
      return;
    }
    if (mounted) _load();
  }

  Future<void> _openResult(Quiz quiz) async {
    final form = quiz.viewAnswersForm;
    if (form == null) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => QuizResultScreen(
          title: quiz.title,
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
    super.build(context);
    final l10n = context.l10n;

    final error = _error;
    if (error != null) {
      return ListView(
        padding: const EdgeInsets.all(16),
        children: [
          EmptyStateCard(classicErrorText(error, l10n)),
          const SizedBox(height: 16),
          FilledButton.tonal(onPressed: _load, child: Text(l10n.retryButton)),
        ],
      );
    }
    final quizzes = _questionarios;
    if (quizzes == null) {
      return const Center(child: CircularProgressIndicator());
    }
    if (quizzes.isEmpty) {
      return ListView(
        padding: const EdgeInsets.all(16),
        children: [EmptyStateCard(l10n.quizzesEmpty)],
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.symmetric(vertical: 8),
      itemCount: quizzes.length,
      separatorBuilder: (_, _) => const Divider(height: 8),
      itemBuilder: (context, index) {
        final quiz = quizzes[index];
        final hasResult = quiz.submitted && quiz.viewAnswersForm != null;
        final canAnswer = quiz.canRespond && quiz.openAnswersForm != null;
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: QuizTile(
            item: quiz,
            onTap: canAnswer
                ? () => _openQuiz(quiz)
                : hasResult
                ? () => _openResult(quiz)
                : null,
            onSecondaryAction: hasResult && canAnswer
                ? () => _openResult(quiz)
                : null,
            secondaryLabel: l10n.quizViewResult,
          ),
        );
      },
    );
  }
}

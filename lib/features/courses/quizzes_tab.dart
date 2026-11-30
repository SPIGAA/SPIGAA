import 'package:material_ui/material_ui.dart';

import '../../app/l10n.dart';
import '../../data/classic/classic.dart';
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
///
/// Data is loaded by the class-detail screen inside a single session lease.
class QuizzesTab extends StatelessWidget {
  const QuizzesTab({
    super.key,
    required this.api,
    required this.data,
    required this.error,
    required this.onRetry,
  });

  final ClassicApi api;
  final List<Quiz>? data;
  final Object? error;

  /// Reloads this tab after a quiz flow changes the server-side state.
  final VoidCallback onRetry;

  Future<void> _openQuiz(BuildContext context, Quiz quiz) async {
    if (quiz.canRespond && quiz.openAnswersForm != null) {
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => QuizIntroScreen(api: api, quiz: quiz),
        ),
      );
    } else if (quiz.submitted && quiz.viewAnswersForm != null) {
      await _openResult(context, quiz);
      return;
    } else {
      return;
    }
    onRetry();
  }

  Future<void> _openResult(BuildContext context, Quiz quiz) async {
    final form = quiz.viewAnswersForm;
    if (form == null) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => QuizResultScreen(
          title: quiz.title,
          coordinator: api.coordinator,
          load: () => api.quizResultFromForm(form),
        ),
      ),
    );
    onRetry();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;

    final error = this.error;
    if (error != null) {
      return ListView(
        padding: const EdgeInsets.all(16),
        children: [
          EmptyStateCard(classicErrorText(error, l10n)),
          const SizedBox(height: 16),
          FilledButton.tonal(onPressed: onRetry, child: Text(l10n.retryButton)),
        ],
      );
    }
    final quizzes = data;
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
                ? () => _openQuiz(context, quiz)
                : hasResult
                ? () => _openResult(context, quiz)
                : null,
            onSecondaryAction: hasResult && canAnswer
                ? () => _openResult(context, quiz)
                : null,
            secondaryLabel: l10n.quizViewResult,
          ),
        );
      },
    );
  }
}

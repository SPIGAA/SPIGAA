import 'dart:async';

import 'package:html/dom.dart' hide Text;
import 'package:material_ui/material_ui.dart';
import 'package:spigaa/app/l10n.dart';
import 'package:spigaa/data/classic/classic.dart';
import 'package:spigaa/features/classic/classic_error_text.dart';
import 'package:spigaa/features/courses/quiz_intro_screen.dart';
import 'package:spigaa/features/courses/quiz_result_screen.dart';
import 'package:spigaa/features/courses/quiz_tile.dart';
import 'package:spigaa/models.dart';
import 'package:spigaa/widgets/empty_state_card.dart';

/// Quiz tab (source label: "Questionários"). Rows with attempts left open the
/// answering flow on tap, even after a previous submission; rows with no
/// attempts left open the read-only summary. Starting/sending always require
/// the user's explicit confirmation.
class QuizzesTab extends StatefulWidget {
  const QuizzesTab({super.key, required this.api, required this.base});

  final ClassicApi api;
  final Document base;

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
    unawaited(_load());
  }

  Future<void> _load() async {
    setState(() => _error = null);
    try {
      final quizzes = await widget.api.quizzes(widget.base);
      if (!mounted) return;
      setState(() => _questionarios = quizzes);
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = e);
    }
  }

  Future<void> _openQuiz(Quiz quiz) async {
    if (quiz.canRespond && quiz.openAnswersForm != null) {
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => QuizIntroScreen(api: widget.api, quiz: quiz),
        ),
      );
    } else if (quiz.submitted && quiz.viewAnswersForm != null) {
      await _openResult(quiz);
      return;
    } else {
      return;
    }
    if (mounted) await _load();
  }

  Future<void> _openResult(Quiz quiz) async {
    final form = quiz.viewAnswersForm;
    if (form == null) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => QuizResultScreen(
          title: quiz.title,
          load: () => widget.api.quizResultFromForm(form),
        ),
      ),
    );
    if (mounted) await _load();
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

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../app/l10n.dart';
import '../../core/models/classic.dart';
import '../../core/models/quiz.dart';
import '../../data/classic/classic.dart';
import '../../data/logging.dart';
import '../../widgets/empty_state_card.dart';
import '../classic/classic_error_text.dart';
import 'quiz_content.dart';
import 'quiz_result_screen.dart';

/// Renders one live attempt and sends it only after an explicit confirmation.
class QuizAttemptScreen extends StatefulWidget {
  const QuizAttemptScreen({
    super.key,
    required this.api,
    required this.title,
    this.quiz,
    this.intro,
    this.attempt,
  }) : assert(
          quiz != null || intro != null || attempt != null,
          'a quiz, intro, or started attempt is required',
        );

  final ClassicApi api;

  /// Preferred retry source: re-establishes the quiz context in one lease.
  final Quiz? quiz;

  /// Legacy/offline entry point used by tests and deep links.
  final QuizIntro? intro;

  /// An attempt already started atomically by the intro screen.
  final QuizAttempt? attempt;
  final String title;

  @override
  State<QuizAttemptScreen> createState() => _QuizAttemptScreenState();
}

class _QuizAttemptScreenState extends State<QuizAttemptScreen> {
  QuizAttempt? _attempt;
  Object? _error;
  bool _loading = true;
  bool _submitting = false;

  /// A failed send may already have reached SIGAA. Retrying blindly could
  /// submit twice, so the user must reopen the intro to re-establish context.
  bool _sendInDoubt = false;
  bool _startInDoubt = false;
  ClassicBackgroundGuard? _backgroundGuard;
  ClassicOperationHandle<QuizAttempt>? _loadHandle;

  final _answers = <String, QuizAnswer>{};
  final _textControllers = <String, TextEditingController>{};

  @override
  void initState() {
    super.initState();
    // An active attempt must never see SIGAA navigated by queued class or
    // background work. Only high-priority quiz/submission calls can run.
    _backgroundGuard = widget.api.coordinator.suppressBackground(
      'quiz attempt',
      blockNormal: true,
    );
    widget.api.coordinator.cancelPendingNonInteractive();
    final initial = widget.attempt;
    if (initial != null) {
      _prepareAttempt(initial);
      _attempt = initial;
      _loading = false;
    } else {
      _load();
    }
  }

  @override
  void dispose() {
    _loadHandle?.cancel();
    _backgroundGuard?.release();
    for (final controller in _textControllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  void _prepareAttempt(QuizAttempt attempt) {
    for (final question in attempt.questions) {
      if (question.kind == QuizQuestionKind.text) {
        _textControllers.putIfAbsent(
          question.fieldName,
          () => TextEditingController(),
        );
      }
    }
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final quiz = widget.quiz;
      _loadHandle = widget.api.coordinator.schedule(
        quiz != null ? 'quiz atomic start' : 'quiz start attempt',
        (lease) => quiz != null
            ? widget.api.startQuizFrom(quiz, lease: lease)
            : widget.api.startQuizAttempt(widget.intro!, lease: lease),
        priority: ClassicOperationPriority.high,
      );
      final attempt = await _loadHandle!.future;
      if (!mounted) return;
      _prepareAttempt(attempt);
      setState(() {
        _attempt = attempt;
        _loading = false;
      });
    } catch (error) {
      _startInDoubt = true;
      if (!mounted) return;
      setState(() {
        _error = error;
        _loading = false;
      });
    }
  }

  QuizAnswer _answer(QuizQuestion question) => _answers.putIfAbsent(
    question.fieldName,
    () => QuizAnswer(fieldName: question.fieldName),
  );

  void _selectSingle(QuizQuestion question, String value) {
    setState(() {
      _answers[question.fieldName] = QuizAnswer(
        fieldName: question.fieldName,
        values: [value],
      );
    });
  }

  void _toggleMultiple(QuizQuestion question, String value, bool checked) {
    final answer = _answer(question);
    final values = {...answer.values};
    if (checked) {
      values.add(value);
    } else {
      values.remove(value);
    }
    setState(() {
      _answers[question.fieldName] = QuizAnswer(
        fieldName: question.fieldName,
        values: values.toList(),
      );
    });
  }

  void _updateText(QuizQuestion question, String text) {
    setState(() {
      _answers[question.fieldName] = QuizAnswer(
        fieldName: question.fieldName,
        text: text,
      );
    });
  }

  int get _answeredCount {
    final attempt = _attempt;
    if (attempt == null) return 0;
    return attempt.questions.where((q) => _answer(q).isAnswered).length;
  }

  Future<void> _submit() async {
    final l10n = context.l10n;
    final attempt = _attempt;
    if (attempt == null || _submitting) return;

    if (attempt.hasUnsupportedQuestions) {
      _showMessage(l10n.quizSubmitBlockedUnsupported);
      return;
    }
    if (_answeredCount != attempt.questions.length) {
      _showMessage(l10n.quizAnswerRequired);
      return;
    }

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l10n.quizConfirmTitle),
        content: Text(
          l10n.quizConfirmBody(_answeredCount, attempt.questions.length),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(l10n.quizCancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(l10n.quizConfirmSend),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _submitting = true);
    try {
      final result = await widget.api.submitQuiz(attempt, [
        for (final question in attempt.questions) _answer(question),
      ]);
      if (!mounted) return;
      await Navigator.of(context).pushReplacement(
        MaterialPageRoute<void>(
          builder: (_) => QuizResultScreen(
            title: attempt.title.isEmpty ? widget.title : attempt.title,
            coordinator: widget.api.coordinator,
            result:
                result ?? QuizResult(title: attempt.title, fields: const []),
            fromSubmission: true,
          ),
        ),
      );
    } catch (error) {
      _sendInDoubt = true;
      if (!mounted) return;
      _showMessage(l10n.quizSubmitError);
      appLog('quiz submit failed: ${error.runtimeType}');
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  void _showMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final attempt = _attempt;
    final total = attempt?.questions.length ?? 0;
    final answered = _answeredCount;
    final canSubmit =
        attempt != null &&
        !attempt.hasUnsupportedQuestions &&
        answered == total &&
        !_submitting &&
        !_sendInDoubt;

    return Scaffold(
      appBar: AppBar(title: Text(attempt?.title ?? widget.title)),
      body: _loading
          ? Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const CircularProgressIndicator(),
                  const SizedBox(height: 12),
                  Text(l10n.quizLoadAttempt),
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
                  onPressed: _startInDoubt ? null : _load,
                  child: Text(l10n.retryButton),
                ),
              ],
            )
          : Column(
              children: [
                if (attempt!.timerText != null)
                  Container(
                    width: double.infinity,
                    color: theme.colorScheme.secondaryContainer,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 10,
                    ),
                    child: Text(
                      attempt.timerText!,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: theme.colorScheme.onSecondaryContainer,
                      ),
                    ),
                  ),
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 12,
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          l10n.quizQuestionProgress(answered, total),
                          style: theme.textTheme.titleSmall,
                        ),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: ListView.separated(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    itemCount: attempt.questions.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 12),
                    itemBuilder: (context, index) =>
                        _questionCard(attempt.questions[index], theme),
                  ),
                ),
                SafeArea(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: SizedBox(
                      width: double.infinity,
                      child: FilledButton.icon(
                        onPressed: canSubmit ? _submit : null,
                        icon: _submitting
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Icon(Icons.send),
                        label: Text(
                          _submitting ? l10n.quizSubmitting : l10n.quizSubmit,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
    );
  }

  Widget _questionCard(QuizQuestion question, ThemeData theme) {
    final l10n = context.l10n;
    final answer = _answer(question);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              question.statement.isEmpty
                  ? '${question.number}.'
                  : '${question.number}. ${question.statement}',
              style: theme.textTheme.bodyLarge?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            QuizContentView(api: widget.api, blocks: question.content),
            const SizedBox(height: 12),
            switch (question.kind) {
              QuizQuestionKind.singleChoice => RadioGroup<String>(
                groupValue: answer.values.isEmpty ? null : answer.values.first,
                onChanged: (value) {
                  if (value != null) _selectSingle(question, value);
                },
                child: Column(
                  children: [
                    for (final option in question.options)
                      RadioListTile<String>(
                        value: option.value,
                        title: Text(option.label),
                        enabled: !option.disabled && !_submitting,
                      ),
                  ],
                ),
              ),
              QuizQuestionKind.multipleChoice => Column(
                children: [
                  for (final option in question.options)
                    CheckboxListTile(
                      value: answer.values.contains(option.value),
                      onChanged: option.disabled || _submitting
                          ? null
                          : (checked) => _toggleMultiple(
                              question,
                              option.value,
                              checked ?? false,
                            ),
                      title: Text(option.label),
                    ),
                ],
              ),
              QuizQuestionKind.text => TextField(
                controller: _textControllers[question.fieldName],
                enabled: !_submitting,
                minLines: 2,
                maxLines: 6,
                decoration: InputDecoration(
                  labelText: l10n.quizAnswerTextHint,
                  border: const OutlineInputBorder(),
                ),
                onChanged: (value) => _updateText(question, value),
              ),
              QuizQuestionKind.unsupported => Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.error_outline, color: theme.colorScheme.error),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      l10n.quizUnsupportedQuestion,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: theme.colorScheme.error,
                      ),
                    ),
                  ),
                ],
              ),
            },
          ],
        ),
      ),
    );
  }
}

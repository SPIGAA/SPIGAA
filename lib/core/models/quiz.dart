/// Models for SIGAA quiz attempts (the AVA "Questionário" flow).
///
/// Pure data (no Flutter imports). The answering page renders one or more
/// questions; each question owns either option inputs (radio/checkbox/select)
/// or a free-text input. Submission metadata travels with the attempt so the
/// UI never touches raw HTML.
library;

import 'package:spigaa/core/models/classic.dart';

/// What kind of answer a question expects.
enum QuizQuestionKind { singleChoice, multipleChoice, text, unsupported }

/// A piece of question content, kept in document order.
sealed class QuizContentBlock {
  const QuizContentBlock();
}

/// A paragraph of question text (line breaks preserved).
class QuizTextBlock extends QuizContentBlock {
  const QuizTextBlock(this.text);

  final String text;
}

/// An authenticated image inside a question (`/shared/verImagem?...`).
class QuizImageBlock extends QuizContentBlock {
  const QuizImageBlock(this.uri, {this.alt = ''});

  final Uri uri;
  final String alt;
}

/// A link inside a question.
class QuizLinkBlock extends QuizContentBlock {
  const QuizLinkBlock({required this.text, required this.uri});

  final String text;
  final Uri uri;
}

/// One selectable option of a quiz question.
class QuizOption {
  const QuizOption({
    required this.value,
    required this.label,
    this.disabled = false,
  });

  /// The value SIGAA posts for this option (stable across page reloads).
  final String value;
  final String label;
  final bool disabled;
}

/// One question on the answering page.
class QuizQuestion {
  const QuizQuestion({
    required this.key,
    required this.number,
    required this.statement,
    required this.content,
    required this.kind,
    required this.fieldName,
    this.options = const [],
    this.required = true,
  });

  /// Stable identity across reloads (SIGAA shuffles question order).
  final String key;

  /// Display number ("1", "2", …).
  final int number;

  /// The question statement (`span.pergunta`), without its number prefix.
  final String statement;

  /// Rich content from the question (`descricaoPergunta`), in order.
  final List<QuizContentBlock> content;

  final QuizQuestionKind kind;

  /// Form field name for the answer group.
  final String fieldName;

  final List<QuizOption> options;

  final bool required;

  bool get isSelectable =>
      kind == QuizQuestionKind.singleChoice ||
      kind == QuizQuestionKind.multipleChoice;
}

/// The answering page, ready to render and submit.
class QuizAttempt {
  const QuizAttempt({
    required this.title,
    required this.questions,
    required this.submitAction,
    required this.baseFields,
    required this.submitField,
    required this.submitValue,
    this.remainingSeconds,
    this.timerText,
  });

  final String title;
  final List<QuizQuestion> questions;

  final Uri submitAction;

  /// Hidden fields of the answering form (including `javax.faces.ViewState`).
  final Map<String, String> baseFields;

  final String submitField;
  final String submitValue;

  /// Server-provided remaining time for this attempt, when present.
  final int? remainingSeconds;
  final String? timerText;

  bool get hasUnsupportedQuestions =>
      questions.any((q) => q.kind == QuizQuestionKind.unsupported);
}

/// The pre-attempt page ("Questionário Isomeria"): instructions, attempt
/// counters, and the command forms to start/resume or view the result.
class QuizIntro {
  const QuizIntro({
    required this.title,
    required this.instructions,
    required this.windowText,
    required this.attemptsText,
    required this.hasActiveAttempt,
    this.remainingAttempts,
    this.accessForm,
    this.resultForm,
  });

  final String title;

  /// SIGAA's warning about counting attempts / losing connection.
  final String instructions;

  /// "Inicia em … e finaliza em …".
  final String windowText;

  /// "Este questionário permite N tentativa(s)…".
  final String attemptsText;

  /// True when SIGAA says an unfinished attempt is still open.
  final bool hasActiveAttempt;

  /// Remaining attempts parsed from [attemptsText], when available.
  final int? remainingAttempts;

  /// POST that opens (or resumes) the attempt — counts a new attempt.
  final JsfForm? accessForm;

  /// POST that opens the submitted result, when SIGAA offers it.
  final JsfForm? resultForm;
}

/// A quiz answer supplied by the UI.
class QuizAnswer {
  const QuizAnswer({
    required this.fieldName,
    this.values = const [],
    this.text = '',
  });

  final String fieldName;
  final List<String> values;
  final String text;

  bool get isAnswered => values.isNotEmpty || text.trim().isNotEmpty;
}

/// One row of the submitted-result summary.
class QuizResultField {
  const QuizResultField({required this.label, required this.value});

  final String label;
  final String value;
}

/// The read-only result page (`visualizarResultado.jsf`).
class QuizResult {
  const QuizResult({
    required this.title,
    required this.fields,
    this.scoreText,
    this.feedbackText,
    this.sentAtText,
  });

  final String title;
  final List<QuizResultField> fields;
  final String? scoreText;
  final String? feedbackText;
  final String? sentAtText;

  bool get isEmpty => fields.isEmpty && title.isEmpty;
}

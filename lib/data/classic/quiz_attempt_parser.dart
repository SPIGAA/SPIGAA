/// Parsers for the AVA quiz flow: intro page, answering page, result page.
///
/// Evidence from the live IFSC "Questionário Isomeria" page (2026-11-29):
/// - Intro: the start form carries `Acessar Questionário` and a
///   `Visualizar Resultado` submit; the text warns that starting counts an
///   attempt and that an unfinished attempt can be resumed.
/// - Answering: `table.tabelaQuestionario` rows contain `span.pergunta`,
///   `span.descricaoPergunta` (rich HTML with `/shared/verImagem` images) and a
///   nested radio/checkbox/select/input group.
/// - Result: `table#resultado` rows with `th.campos` + `td.valor`.
///
/// SIGAA shuffles question order on each load; [QuizQuestion.key] is derived
/// from the stable option values so a local draft still matches.
library;

import 'package:html/dom.dart';

import 'package:spigaa/core/models/classic.dart';
import 'package:spigaa/core/models/quiz.dart';
import 'package:spigaa/data/classic/classic_errors.dart';
import 'package:spigaa/data/classic/html_text.dart';

// ------------------------------------------------------------------ intro

QuizIntro parseQuizIntro(Document doc, Uri origin) {
  final bodyText = cellText(doc.body);
  final hasActiveAttempt = bodyText.contains('Você iniciou uma resposta');

  final accessForm = _formForSubmit(doc, 'Acessar Questionário', origin);
  final resultForm = _formForSubmit(doc, 'Visualizar Resultado', origin);
  final introForm =
      _formWithSubmitValue(doc, 'Acessar Questionário') ??
      _formContainingText(doc, 'Questionário');

  final instructions = introForm == null
      ? ''
      : blockText(introForm.querySelector('.descricaoOperacao'));
  final windowText = _paragraphContaining(introForm, 'Inicia em') ?? '';
  final attemptsText = _paragraphContaining(introForm, 'permite') ?? '';
  final remaining = RegExp(
    r'ainda tem\s+(\d+)\s+tentativa',
    caseSensitive: false,
  ).firstMatch(attemptsText);

  return QuizIntro(
    title: _title(doc),
    instructions: instructions,
    windowText: windowText,
    attemptsText: attemptsText,
    hasActiveAttempt: hasActiveAttempt,
    remainingAttempts: remaining == null
        ? null
        : int.tryParse(remaining.group(1)!),
    accessForm: accessForm,
    resultForm: resultForm,
  );
}

// --------------------------------------------------------------- attempt

QuizAttempt parseQuizAttempt(Document doc, Uri origin) {
  final table = _questionTable(doc);
  if (table == null) {
    throw const ClassicFormatException('quiz page has no question table');
  }

  final questions = <QuizQuestion>[];
  var fallbackNumber = 0;
  // Only the table's own rows are questions: the nested option tables also
  // have `tr`/`input` elements and would otherwise become phantom questions.
  for (final row in _directRows(table)) {
    final pergunta = row.querySelector('span.pergunta');
    final descricao = row.querySelector('span.descricaoPergunta');
    final hasInputs = row.querySelector('input, textarea, select') != null;
    if (pergunta == null && descricao == null && !hasInputs) continue;
    final cell = row.querySelector('td');
    if (cell == null) continue;
    fallbackNumber++;
    questions.addAll(_parseQuestionCell(cell, fallbackNumber, origin));
  }

  if (questions.isEmpty) {
    throw const ClassicFormatException('quiz page has no questions');
  }

  final form = _enclosingForm(table);
  if (form == null) {
    throw const ClassicFormatException('quiz page has no answering form');
  }
  final submit = _findSubmit(
    form,
    names: const ['enviarrespostas'],
    values: const ['enviar'],
  );
  if (submit == null) {
    throw const ClassicFormatException('quiz page has no submit button');
  }
  final submitName = submit.attributes['name'];
  final action = form.attributes['action'];
  if (submitName == null ||
      submitName.isEmpty ||
      action == null ||
      action.isEmpty) {
    throw const ClassicFormatException('quiz answering form is incomplete');
  }

  final timer = _parseTimer(cellText(doc.body));
  return QuizAttempt(
    title: _title(doc),
    questions: questions,
    submitAction: origin.resolve(action),
    baseFields: _hiddenFields(form),
    submitField: submitName,
    submitValue: submit.attributes['value'] ?? 'Enviar',
    remainingSeconds: timer?.seconds,
    timerText: timer?.text,
  );
}

List<QuizQuestion> _parseQuestionCell(
  Element cell,
  int fallbackNumber,
  Uri origin,
) {
  final pergunta = cell.querySelector('span.pergunta');
  final descricao = cell.querySelector('span.descricaoPergunta');

  final rawStatement = cellText(pergunta);
  final numberMatch = RegExp(r'^\s*(\d+)\s*[\.\)]\s*').firstMatch(rawStatement);
  final number = numberMatch == null
      ? fallbackNumber
      : int.tryParse(numberMatch.group(1)!) ?? fallbackNumber;
  final statement = numberMatch == null
      ? rawStatement
      : rawStatement.substring(numberMatch.end).trim();

  final content = <QuizContentBlock>[
    ..._contentBlocks(pergunta, origin).where((b) => b is! QuizTextBlock),
    ..._contentBlocks(descricao, origin),
  ];

  final groups = <String, List<Element>>{};
  for (final input in cell.querySelectorAll('input, textarea, select')) {
    final kind = _inputKind(input);
    if (kind == 'hidden' ||
        kind == 'submit' ||
        kind == 'button' ||
        kind == 'image' ||
        kind == 'reset') {
      continue;
    }
    final name = input.attributes['name'];
    if (name == null || name.isEmpty) continue;
    groups.putIfAbsent(name, () => []).add(input);
  }

  if (groups.isEmpty) {
    return [
      QuizQuestion(
        key: statement.isEmpty ? 'question-$fallbackNumber' : statement,
        number: number,
        statement: statement,
        content: content,
        kind: QuizQuestionKind.unsupported,
        fieldName: '',
      ),
    ];
  }

  final questions = <QuizQuestion>[];
  for (final entry in groups.entries) {
    final fieldName = entry.key;
    final inputs = entry.value;
    final kinds = inputs.map(_inputKind).toSet();

    QuizQuestionKind kind;
    if (kinds.contains('radio') || kinds.contains('select')) {
      kind = QuizQuestionKind.singleChoice;
    } else if (kinds.contains('checkbox')) {
      kind = QuizQuestionKind.multipleChoice;
    } else if (kinds.any((k) => k == 'text' || k == 'textarea')) {
      kind = QuizQuestionKind.text;
    } else {
      kind = QuizQuestionKind.unsupported;
    }

    var options = <QuizOption>[];
    if (kind == QuizQuestionKind.singleChoice ||
        kind == QuizQuestionKind.multipleChoice) {
      options = _options(cell, inputs, kind == QuizQuestionKind.singleChoice);
    }

    questions.add(
      QuizQuestion(
        key: _questionKey(
          fieldName: fieldName,
          statement: statement,
          options: options,
          textQuestion: kind == QuizQuestionKind.text,
        ),
        number: number,
        statement: statement,
        content: content,
        kind: kind,
        fieldName: fieldName,
        options: options,
      ),
    );
  }
  return questions;
}

List<QuizOption> _options(Element cell, List<Element> inputs, bool single) {
  final options = <QuizOption>[];
  if (inputs.length == 1 && inputs.first.localName?.toLowerCase() == 'select') {
    for (final option in inputs.first.querySelectorAll('option')) {
      final value = option.attributes['value'] ?? '';
      if (value.isEmpty) continue;
      options.add(
        QuizOption(
          value: value,
          label: cellText(option),
          disabled: option.attributes.containsKey('disabled'),
        ),
      );
    }
    return options;
  }

  for (final input in inputs) {
    final value = input.attributes['value'] ?? '';
    if (value.isEmpty) continue;
    options.add(
      QuizOption(
        value: value,
        label: _optionLabel(cell, input),
        disabled: input.attributes.containsKey('disabled'),
      ),
    );
  }
  return options;
}

String _optionLabel(Element cell, Element input) {
  final id = input.attributes['id'];
  if (id != null && id.isNotEmpty) {
    final label = cell.querySelector('label[for="$id"]');
    final text = cellText(label);
    if (text.isNotEmpty) return text;
  }
  final parentText = cellText(input.parent);
  if (parentText.isNotEmpty) return parentText;
  return input.attributes['value'] ?? '';
}

String _questionKey({
  required String fieldName,
  required String statement,
  required List<QuizOption> options,
  required bool textQuestion,
}) {
  if (options.isNotEmpty) {
    final values = options.map((o) => o.value).toList()..sort();
    return 'options:${values.join("|")}';
  }
  final normalized = statement.replaceAll(RegExp(r'\s+'), ' ').trim();
  return '${textQuestion ? "text" : "field"}:$fieldName:$normalized';
}

// ---------------------------------------------------------------- result

QuizResult parseQuizResult(Document doc) {
  final table =
      doc.querySelector('table#resultado') ??
      doc.querySelector('table[id="resultado"]');
  final title = _title(doc);
  if (table == null) {
    throw const ClassicFormatException('quiz result table was not found');
  }

  final fields = <QuizResultField>[];
  for (final row in table.querySelectorAll('tr')) {
    final labelCell = row.querySelector('th.campos') ?? row.querySelector('th');
    final valueCell = row.querySelector('td.valor') ?? row.querySelector('td');
    if (labelCell == null || valueCell == null) continue;
    final label = cellText(labelCell);
    final value = cellText(valueCell);
    if (label.isEmpty && value.isEmpty) continue;
    fields.add(QuizResultField(label: label, value: value));
  }

  String? valueFor(String prefix) {
    for (final field in fields) {
      if (field.label.toLowerCase().startsWith(prefix)) return field.value;
    }
    return null;
  }

  return QuizResult(
    title: title,
    fields: fields,
    scoreText: valueFor('acerto'),
    feedbackText: valueFor('feedback geral'),
    sentAtText: valueFor('horário de envio') ?? valueFor('horario de envio'),
  );
}

// --------------------------------------------------------------- helpers

List<Element> _directRows(Element table) {
  final rows = <Element>[];
  for (final child in table.children) {
    final tag = child.localName?.toLowerCase() ?? '';
    if (tag == 'tr') {
      rows.add(child);
      continue;
    }
    if (tag == 'tbody' || tag == 'thead' || tag == 'tfoot') {
      for (final row in child.children) {
        if (row.localName?.toLowerCase() == 'tr') rows.add(row);
      }
    }
  }
  return rows;
}

Element? _questionTable(Document doc) {
  for (final table in doc.querySelectorAll('table')) {
    final id = table.attributes['id'] ?? '';
    if (id.endsWith('dataTableQuestionario') ||
        table.classes.contains('tabelaQuestionario')) {
      return table;
    }
  }
  return null;
}

Element? _enclosingForm(Element element) {
  Element? current = element.parent;
  while (current != null) {
    if (current.localName?.toLowerCase() == 'form') return current;
    current = current.parent;
  }
  return null;
}

Element? _formWithSubmitValue(Document doc, String label) {
  for (final form in doc.querySelectorAll('form')) {
    if (_findSubmit(form, values: [label.toLowerCase()]) != null) return form;
  }
  return null;
}

Element? _formContainingText(Document doc, String text) {
  for (final form in doc.querySelectorAll('form')) {
    if (cellText(form).contains(text)) return form;
  }
  return null;
}

JsfForm? _formForSubmit(Document doc, String label, Uri origin) {
  for (final form in doc.querySelectorAll('form')) {
    final submit = _findSubmit(form, values: [label.toLowerCase()]);
    if (submit == null) continue;
    final action = form.attributes['action'];
    final name = submit.attributes['name'];
    if (action == null || action.isEmpty || name == null || name.isEmpty) {
      continue;
    }
    final fields = _hiddenFields(form);
    fields[name] = submit.attributes['value'] ?? label;
    return JsfForm(action: origin.resolve(action), fields: fields);
  }
  return null;
}

Element? _findSubmit(
  Element form, {
  List<String> names = const [],
  List<String> values = const [],
}) {
  for (final input in form.querySelectorAll('input[type="submit"]')) {
    final name = (input.attributes['name'] ?? '').toLowerCase();
    final value = (input.attributes['value'] ?? '').toLowerCase();
    if (names.any(name.endsWith) || values.any(value.startsWith)) {
      return input;
    }
  }
  return null;
}

Map<String, String> _hiddenFields(Element form) {
  final fields = <String, String>{};
  for (final input in form.querySelectorAll('input[type="hidden"][name]')) {
    fields[input.attributes['name']!] = input.attributes['value'] ?? '';
  }
  return fields;
}

String? _paragraphContaining(Element? form, String text) {
  if (form == null) return null;
  for (final paragraph in form.querySelectorAll('p')) {
    final value = cellText(paragraph);
    if (value.contains(text)) return value;
  }
  return null;
}

String _title(Document doc) {
  for (final div in doc.querySelectorAll('div')) {
    final style = (div.attributes['style'] ?? '').toLowerCase();
    if (!style.contains('font-weight:bold') ||
        !style.contains('text-align:center')) {
      continue;
    }
    final text = cellText(div);
    if (text.isNotEmpty && text.length < 200) return text;
  }
  final title = cellText(doc.querySelector('title'));
  return title.isEmpty ? 'Questionário' : title;
}

List<QuizContentBlock> _contentBlocks(Element? root, Uri origin) {
  if (root == null) return const [];
  final blocks = <QuizContentBlock>[];
  final buffer = StringBuffer();

  void flush() {
    final text = _cleanText(buffer.toString());
    if (text.isNotEmpty) blocks.add(QuizTextBlock(text));
    buffer.clear();
  }

  void walk(Node node) {
    if (node is Text) {
      buffer.write(node.text);
      return;
    }
    if (node is! Element) return;
    final tag = node.localName?.toLowerCase() ?? '';
    if (const {
      'script',
      'style',
      'noscript',
      'template',
      'svg',
    }.contains(tag)) {
      return;
    }
    if (tag == 'img') {
      final src = node.attributes['src'];
      final uri = src == null ? null : _safeUri(origin, src);
      if (uri != null) {
        flush();
        blocks.add(QuizImageBlock(uri, alt: node.attributes['alt'] ?? ''));
      }
      return;
    }
    if (tag == 'a') {
      final uri = _safeUri(origin, node.attributes['href'] ?? '');
      final text = cellText(node);
      if (uri != null && text.isNotEmpty) {
        flush();
        blocks.add(QuizLinkBlock(text: text, uri: uri));
        return;
      }
    }
    if (tag == 'br') {
      buffer.write('\n');
      return;
    }
    final isBlock = const {
      'address',
      'article',
      'blockquote',
      'dd',
      'div',
      'dl',
      'dt',
      'fieldset',
      'h1',
      'h2',
      'h3',
      'h4',
      'h5',
      'h6',
      'li',
      'ol',
      'p',
      'pre',
      'section',
      'table',
      'tbody',
      'td',
      'tfoot',
      'th',
      'thead',
      'tr',
      'ul',
    }.contains(tag);
    if (isBlock) buffer.write('\n');
    for (final child in node.nodes) {
      walk(child);
    }
    if (isBlock) buffer.write('\n');
  }

  for (final child in root.nodes) {
    walk(child);
  }
  flush();
  return blocks;
}

String _cleanText(String value) => value
    .split('\n')
    .map((line) => line.replaceAll(RegExp(r'\s+'), ' ').trim())
    .where((line) => line.isNotEmpty)
    .join('\n');

Uri? _safeUri(Uri origin, String href) {
  if (href.isEmpty || href.startsWith('#')) return null;
  final uri = Uri.tryParse(href);
  if (uri == null) return null;
  if (uri.scheme == 'javascript' || uri.scheme == 'data') return null;
  if (uri.scheme.isNotEmpty && uri.scheme != 'http' && uri.scheme != 'https') {
    return null;
  }
  final resolved = origin.resolveUri(uri);
  if (resolved.scheme != 'http' && resolved.scheme != 'https') return null;
  return resolved;
}

String _inputKind(Element input) {
  final tag = input.localName?.toLowerCase() ?? '';
  if (tag == 'textarea') return 'textarea';
  if (tag == 'select') return 'select';
  return (input.attributes['type'] ?? 'text').toLowerCase();
}

({int seconds, String text})? _parseTimer(String bodyText) {
  final match = RegExp(
    r'Tempo restante:\s*(\d{1,2})\s*horas?\s*(\d{1,2})\s*minutos?\s*(\d{1,2})\s*segundos?',
    caseSensitive: false,
  ).firstMatch(bodyText);
  if (match == null) return null;
  final hours = int.tryParse(match.group(1)!) ?? 0;
  final minutes = int.tryParse(match.group(2)!) ?? 0;
  final seconds = int.tryParse(match.group(3)!) ?? 0;
  return (
    seconds: hours * 3600 + minutes * 60 + seconds,
    text: match.group(0)!,
  );
}

/// Parses only the existing-submission view page. Delivery forms and upload
/// controls are deliberately outside this parser's scope.
library;

import 'package:html/dom.dart';

import 'package:spigaa/core/models/classic.dart';
import 'package:spigaa/data/classic/classic_errors.dart';
import 'package:spigaa/data/classic/html_text.dart';

TaskSubmissionDetails parseTaskSubmission(Document document, Uri origin) {
  Element? section(String heading) {
    for (final fieldset in document.querySelectorAll('fieldset')) {
      if (cellText(fieldset.querySelector('legend')) == heading) {
        return fieldset;
      }
    }
    return null;
  }

  final submitted = section('Resposta enviada');
  if (submitted == null) {
    throw const ClassicFormatException('submitted-task details are missing');
  }
  final correction = section('Correção');

  return TaskSubmissionDetails(
    submittedFiles: _files(submitted, origin),
    submissionComments: _value(submitted, 'Comentários:'),
    gradeText: _value(correction, 'Nota:'),
    correctionComments: _value(correction, 'Comentários:'),
    correctionFiles: correction == null ? const [] : _files(correction, origin),
  );
}

String _value(Element? section, String label) {
  if (section == null) return '';
  for (final item in section.querySelectorAll('li')) {
    if (cellText(item.querySelector('label')) == label) {
      return blockText(item, skip: (element) => element.localName == 'label');
    }
  }
  return '';
}

List<TaskSubmissionFile> _files(Element section, Uri origin) {
  final files = <TaskSubmissionFile>[];
  for (final anchor in section.querySelectorAll('a[href]')) {
    final title = anchor.attributes['title'] ?? '';
    final href = anchor.attributes['href'];
    if (!title.toLowerCase().contains('baixar arquivo') || href == null) {
      continue;
    }
    final name = cellText(anchor);
    if (name.isEmpty) continue;
    files.add(TaskSubmissionFile(name: name, uri: origin.resolve(href)));
  }
  return files;
}

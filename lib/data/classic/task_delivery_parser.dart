import 'package:html/dom.dart';

import 'package:spigaa/data/classic/classic_errors.dart';

class TaskDeliveryForm {
  const TaskDeliveryForm({
    required this.action,
    required this.fields,
    required this.fileField,
    required this.commentsField,
    required this.submitField,
    required this.submitValue,
  });

  final Uri action;
  final Map<String, String> fields;
  final String fileField;
  final String commentsField;
  final String submitField;
  final String submitValue;
}

/// Reads only the task's upload form metadata. It never reads or submits a
/// browser file input; the attachment is provided explicitly by the user UI.
TaskDeliveryForm parseTaskDeliveryForm(Document document, Uri origin) {
  final forms = document.querySelectorAll('form[enctype]');
  Element? form;
  for (final candidate in forms) {
    if ((candidate.attributes['enctype'] ?? '').toLowerCase() ==
            'multipart/form-data' &&
        candidate.querySelector('input[type="file"]') != null) {
      form = candidate;
      break;
    }
  }
  if (form == null) {
    throw const ClassicFormatException('task upload form was not found');
  }
  final action = form.attributes['action'];
  if (action == null || action.isEmpty) {
    throw const ClassicFormatException('task upload form has no action');
  }
  final fileName = form.querySelector('input[type="file"]')?.attributes['name'];
  final commentsName = form.querySelector('textarea[name]')?.attributes['name'];
  final submit = form.querySelector('input[type="submit"][value="Enviar"]');
  final submitName = submit?.attributes['name'];
  if (fileName == null || commentsName == null || submitName == null) {
    throw const ClassicFormatException('task upload form is incomplete');
  }

  final fields = <String, String>{};
  for (final input in form.querySelectorAll('input[type="hidden"][name]')) {
    fields[input.attributes['name']!] = input.attributes['value'] ?? '';
  }
  return TaskDeliveryForm(
    action: origin.resolve(action),
    fields: fields,
    fileField: fileName,
    commentsField: commentsName,
    submitField: submitName,
    submitValue: submit!.attributes['value'] ?? 'Enviar',
  );
}

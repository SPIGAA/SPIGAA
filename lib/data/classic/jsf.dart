/// Parses IFSC's `jsfcljs(...)` command links into POST-ready forms.
///
/// Mirrors `sigaa-api`'s IFSC `parseJSFCLJS` (see
/// `sigaa_classic/third_party/sigaa-api/src/session/page/sigaa-page-ifsc.ts`):
/// the form id comes from `document.getElementById('…')`, the target URL from
/// that form's `action`, the base fields from its hidden inputs (including
/// `javax.faces.ViewState`), and the object literal from the onclick is
/// merged on top. Both observed wrappers are accepted:
///
/// ```js
/// if(typeof jsfcljs == 'function'){jsfcljs(document.getElementById('F'),{'F:x':'F:x'},'');}return false
/// jsfcljs(document.getElementById('F'),{'F:x':'F:x'},false)
/// ```
library;

import 'dart:convert';

import 'package:html/dom.dart';

import 'package:spigaa/core/models/classic.dart';
import 'package:spigaa/data/classic/classic_errors.dart';

/// Regexes exposed for unit tests (the onclick shapes are a contract).
final RegExp jsfFormIdRe = RegExp(r"getElementById\('([\w:]+)'\)");
final RegExp jsfParamsRe = RegExp(
  r'jsfcljs\s*\(\s*document\.getElementById\([^)]*\)\s*,\s*(\{.*?\})\s*,',
  dotAll: true,
);

/// Builds the [JsfForm] for an `onclick` handler found on [doc], looking
/// the form up by its id.
JsfForm parseCommandLink(Document doc, String onclick, Uri origin) {
  final idMatch = jsfFormIdRe.firstMatch(onclick);
  if (idMatch == null) {
    throw const ClassicFormatException('jsfcljs has no form ID');
  }
  final formId = idMatch.group(1)!;
  final form = doc.querySelector('form[id="$formId"]');
  if (form == null) {
    throw ClassicFormatException('form #$formId was not found');
  }
  return jsfFormFromElement(form, onclick, origin);
}

/// Same as [parseCommandLink], for callers that already hold the exact form
/// element. The portal repeats `id="form_acessarTurmaVirtual"` on every
/// class row, so looking it up by id would take the first row's hidden
/// inputs (wrong `courseSectionId`) — callers with duplicate ids pass their element.
JsfForm jsfFormFromElement(Element form, String onclick, Uri origin) {
  final actionAttr = form.attributes['action'];
  if (actionAttr == null || actionAttr.isEmpty) {
    throw const ClassicFormatException('form has no action');
  }

  final fields = <String, String>{};
  for (final input in form.querySelectorAll('input')) {
    final type = (input.attributes['type'] ?? 'text').toLowerCase();
    if (type == 'submit' || type == 'button' || type == 'image') continue;
    final name = input.attributes['name'];
    if (name == null || name.isEmpty) continue;
    fields[name] = input.attributes['value'] ?? '';
  }
  fields.addAll(jsfcljsParams(onclick));

  return JsfForm(action: origin.resolve(actionAttr), fields: fields);
}

/// The `{…}` object literal from the onclick, normalized to a Map.
Map<String, String> jsfcljsParams(String onclick) {
  final match = jsfParamsRe.firstMatch(onclick);
  if (match == null) {
    throw const ClassicFormatException('jsfcljs has no parameters');
  }
  // The literal uses single quotes; its values are component ids (no
  // apostrophes), which is the same assumption sigaa-api makes.
  final normalized = match.group(1)!.replaceAll("'", '"');
  try {
    final decoded = jsonDecode(normalized);
    if (decoded is! Map<String, dynamic>) {
      throw const ClassicFormatException(
        'jsfcljs parameters are not an object',
      );
    }
    return decoded.map((key, value) => MapEntry(key, '$value'));
  } on FormatException {
    throw const ClassicFormatException('jsfcljs contains invalid JSON');
  }
}

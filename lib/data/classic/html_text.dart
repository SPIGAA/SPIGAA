/// HTML → text helpers for the classic-site parsers.
///
/// Pure Dart (`package:html`): block-level boundaries become newlines,
/// entities are decoded by the parser, and callers pick single-line
/// ([cellText]) or multi-line ([blockText]) output.
library;

import 'package:html/dom.dart';
import 'package:html/parser.dart' as html_parser;

/// Tags after/before which [blockText] inserts a line break.
const Set<String> _blockTags = {
  'address', 'article', 'blockquote', 'dd', 'div', 'dl', 'dt', 'fieldset',
  'form', 'h1', 'h2', 'h3', 'h4', 'h5', 'h6', 'li', 'ol', 'p', 'pre',
  'section', 'table', 'tbody', 'td', 'tfoot', 'th', 'thead', 'tr', 'ul',
  // 'br' handled explicitly.
};

/// Subtrees that never hold visible text: JSF/RichFaces pages embed whole
/// programs and icon markup inside content areas (the Principal tab's
/// materials drag-drop panel is all `<script>`), and their source must not
/// leak into parsed descriptions.
const Set<String> _skipTags = {
  'script',
  'style',
  'noscript',
  'template',
  'svg',
};

/// Parses a full HTML document.
Document parseDocument(String html) => html_parser.parse(html);

/// Parses an HTML fragment (the portal's `fcontent` news snippets).
DocumentFragment parseFragment(String html) => html_parser.parseFragment(html);

/// Multi-line text of [node]: block boundaries → newlines, whitespace
/// collapsed per line, empty lines dropped.
///
/// [skip] drops subtrees before they are read (used to keep binary
/// attachment rows out of lesson content while their titles go to a list).
String blockText(Node? node, {bool Function(Element)? skip}) {
  if (node == null) return '';
  final buf = StringBuffer();
  var pendingBreak = false;

  void write(String s) {
    if (s.isEmpty) return;
    if (pendingBreak) {
      buf.write('\n');
      pendingBreak = false;
    }
    buf.write(s);
  }

  void breakLine() {
    if (buf.isNotEmpty) pendingBreak = true;
  }

  void walk(Node n) {
    if (n is Text) {
      write(n.text);
      return;
    }
    if (n is! Element) return;
    if (skip != null && skip(n)) return;
    final tag = n.localName?.toLowerCase() ?? '';
    if (_skipTags.contains(tag)) return;
    if (tag == 'br') {
      breakLine();
      return;
    }
    final isBlock = _blockTags.contains(tag);
    if (isBlock) breakLine();
    for (final child in n.nodes) {
      walk(child);
    }
    if (isBlock) breakLine();
  }

  walk(node);

  return buf
      .toString()
      .split('\n')
      .map((line) => line.replaceAll(RegExp(r'\s+'), ' ').trim())
      .where((line) => line.isNotEmpty)
      .join('\n');
}

/// Single-line text of [node]: whitespace (including line breaks) collapsed.
String cellText(Node? node) =>
    blockText(node).replaceAll(RegExp(r'\s+'), ' ').trim();

/// Nearest ancestor element with the given tag name (package:html has no
/// `closest`; its `parent` already walks to the nearest Element ancestor).
Element? ancestorTag(Node? node, String tag) {
  var current = node?.parent;
  while (current != null) {
    if (current.localName?.toLowerCase() == tag) return current;
    current = current.parent;
  }
  return null;
}

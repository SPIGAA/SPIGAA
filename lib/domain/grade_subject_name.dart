/// Normalization used to compare subject display names.
///
/// Pure Dart (no Flutter imports) so the provisional resolver can be unit
/// tested without Flutter.
///
/// The normalizer only looks at the display name. Grades, identifiers, course
/// codes and list order never take part in a comparison.
library;

import 'package:unorm_dart/unorm_dart.dart' as unorm;

/// Normalizes a subject display name for conservative candidate matching.
///
/// The result is:
/// - Unicode compatibility-normalized and case-folded;
/// - accent-folded, so "FÍSICA", "Física" and decomposed "Fi'sica" compare
///   equal;
/// - punctuation- and symbol-normalized to spaces;
/// - whitespace-normalized to one space and trimmed.
///
/// Compatibility normalization also folds compatibility forms such as the
/// full-width Latin letters. Other scripts keep their letters; only their
/// punctuation is neutralized.
String normalizeGradeSubjectName(String value) {
  final normalized = unorm.nfkd(value).toLowerCase();
  final buffer = StringBuffer();
  for (final rune in normalized.runes) {
    if (_isCombiningMark(rune)) continue;
    final folded = _foldCase(rune);
    if (_isSeparator(rune)) {
      buffer.write(' ');
      continue;
    }
    buffer.write(folded);
  }
  return buffer.toString().replaceAll(RegExp(r' +'), ' ').trim();
}

/// Folds case differences not covered by lowercasing.
///
/// Upper-then-lower folding handles the common Unicode casefold pairs whose
/// lowercase form differs from their casefold form: German ß -> ss, Greek final
/// sigma -> sigma, and the long s -> s.
String _foldCase(int rune) {
  if (rune == 0x00DF) return 'ss'; // German sharp s.
  if (rune == 0x017F) return 's'; // Latin long s.
  if (rune == 0x03C2) return 'σ'; // Greek final sigma.
  final character = String.fromCharCode(rune);
  final upper = character.toUpperCase();
  if (upper == character) return character;
  return upper.toLowerCase();
}

/// Whether a rune is a Unicode combining mark.
///
/// The ranges cover the Combining Diacritical Marks blocks used by the
/// scripts commonly present in academic subject names. Compatibility
/// normalization decomposes precomposed accents into these marks first.
bool _isCombiningMark(int rune) {
  if (rune >= 0x0300 && rune <= 0x036F) return true;
  if (rune >= 0x1AB0 && rune <= 0x1AFF) return true;
  if (rune >= 0x1DC0 && rune <= 0x1DFF) return true;
  if (rune >= 0x20D0 && rune <= 0x20FF) return true;
  if (rune >= 0xFE20 && rune <= 0xFE2F) return true;
  return false;
}

/// Whether a rune separates words instead of being part of a word.
///
/// Whitespace, punctuation and symbols all become a single space, so
/// "Física-I" and "Física I" normalize to the same value.
bool _isSeparator(int rune) {
  // ASCII whitespace.
  if (rune == 0x20 || (rune >= 0x09 && rune <= 0x0D)) return true;
  // Unicode spaces.
  if (rune == 0xA0 || rune == 0x1680) return true;
  if (rune >= 0x2000 && rune <= 0x200A) return true;
  if (rune == 0x2028 || rune == 0x2029 || rune == 0x202F || rune == 0x205F) {
    return true;
  }
  if (rune == 0x3000) return true;
  // ASCII punctuation and symbols.
  if (rune >= 0x21 && rune <= 0x2F) return true;
  if (rune >= 0x3A && rune <= 0x40) return true;
  if (rune >= 0x5B && rune <= 0x60) return true;
  if (rune >= 0x7B && rune <= 0x7E) return true;
  // Latin-1 punctuation and symbols (ª and º are letters, so they stay).
  if (rune >= 0xA1 && rune <= 0xBF) {
    return rune != 0xAA && rune != 0xBA && rune != 0xB5;
  }
  if (rune == 0xD7 || rune == 0xF7) return true; // multiplication and division.
  // General punctuation, currency, letterlike symbols, arrows and math.
  if (rune >= 0x2000 && rune <= 0x206F) return true;
  if (rune >= 0x20A0 && rune <= 0x20CF) return true;
  if (rune >= 0x2100 && rune <= 0x214F) return true;
  if (rune >= 0x2190 && rune <= 0x2BFF) return true;
  // CJK punctuation and fullwidth forms.
  if (rune >= 0x3001 && rune <= 0x303F) return true;
  if (rune >= 0xFE30 && rune <= 0xFE6F) return true;
  if (rune >= 0xFF01 && rune <= 0xFF20) return true;
  if (rune >= 0xFF3B && rune <= 0xFF40) return true;
  if (rune >= 0xFF5B && rune <= 0xFF65) return true;
  return false;
}

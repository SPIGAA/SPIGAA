/// Lenient parsers for SIGAA's pt-BR date strings.
///
/// Accepts `dd/MM/yyyy`, `dd/MM/yy`, `dd/MM` (current year) with an optional
/// `HH:mm`, matching what `sigaa-api`'s `parseDates` accepts. A missing year
/// falls back to the current one — SIGAA always writes it for cross-period
/// ranges (lessons, news), so this only matters for short ranges.
library;

final _dateRe = RegExp(
  r'(\d{1,2})/(\d{1,2})(?:/(\d{2,4}))?(?:\D{1,6}(\d{1,2}):(\d{2}))?',
);

/// First date found in [text], or null.
DateTime? parseBrazilianDate(String text) {
  final matches = parseBrazilianDates(text, max: 1);
  return matches.isEmpty ? null : matches.first;
}

/// Up to [max] dates found in [text], in order of appearance.
List<DateTime> parseBrazilianDates(String text, {int max = 2}) {
  final out = <DateTime>[];
  for (final m in _dateRe.allMatches(text)) {
    if (out.length >= max) break;
    final day = int.parse(m.group(1)!);
    final month = int.parse(m.group(2)!);
    final yearRaw = m.group(3);
    var year = DateTime.now().year;
    if (yearRaw != null) {
      final parsed = int.parse(yearRaw);
      year = parsed < 100 ? 2000 + parsed : parsed;
    }
    if (month < 1 || month > 12 || day < 1 || day > 31) continue;
    final hour = int.tryParse(m.group(4) ?? '') ?? 0;
    final minute = int.tryParse(m.group(5) ?? '') ?? 0;
    if (hour > 23 || minute > 59) continue;
    out.add(DateTime(year, month, day, hour, minute));
  }
  return out;
}

import 'package:material_ui/material_ui.dart';

import 'package:spigaa/app/l10n.dart';
import 'package:spigaa/state/app_state.dart';

/// Lets the user follow the device language or explicitly choose Portuguese
/// or English.
class LanguageCard extends StatelessWidget {
  const LanguageCard({super.key, required this.state});

  final AppState state;

  static const _system = 'system';
  static const _portuguese = 'pt';
  static const _english = 'en';

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    final selected = state.localePreference?.languageCode ?? _system;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              l10n.languageTitle,
              style: theme.textTheme.titleSmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 12),
            SegmentedButton<String>(
              segments: [
                ButtonSegment(value: _system, label: Text(l10n.languageSystem)),
                ButtonSegment(
                  value: _portuguese,
                  label: Text(l10n.languagePortuguese),
                ),
                ButtonSegment(
                  value: _english,
                  label: Text(l10n.languageEnglish),
                ),
              ],
              selected: {selected},
              showSelectedIcon: false,
              onSelectionChanged: (selection) async {
                final languageCode = selection.first;
                final locale = switch (languageCode) {
                  _portuguese => const Locale('pt'),
                  _english => const Locale('en'),
                  _ => null,
                };
                await state.setLocalePreference(locale);
              },
            ),
          ],
        ),
      ),
    );
  }
}

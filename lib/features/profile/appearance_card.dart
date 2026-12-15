import 'package:material_ui/material_ui.dart';

import 'package:spigaa/app/l10n.dart';
import 'package:spigaa/app/theme.dart';
import 'package:spigaa/state/app_state.dart';

/// Card with a system/light/dark appearance switch.
class AppearanceCard extends StatelessWidget {
  const AppearanceCard({super.key, required this.state});

  final AppState state;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              l10n.appearanceTitle,
              style: theme.textTheme.titleSmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 12),
            SegmentedButton<ThemeMode>(
              segments: [
                ButtonSegment(
                  value: ThemeMode.system,
                  label: Text(l10n.themeSystem),
                ),
                ButtonSegment(
                  value: ThemeMode.light,
                  label: Text(l10n.themeLight),
                ),
                ButtonSegment(
                  value: ThemeMode.dark,
                  label: Text(l10n.themeDark),
                ),
              ],
              selected: {state.themeMode},
              showSelectedIcon: false,
              onSelectionChanged: (selection) =>
                  state.setThemeMode(selection.first),
            ),
            const SizedBox(height: 16),
            Text(
              l10n.themeColorTitle,
              style: theme.textTheme.titleSmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 4,
              runSpacing: 4,
              children: [
                for (final color in AppThemeColor.values)
                  Tooltip(
                    message: _colorLabel(l10n, color),
                    child: Semantics(
                      button: true,
                      selected: state.themeColor == color,
                      child: InkWell(
                        customBorder: const CircleBorder(),
                        onTap: () => state.setThemeColor(color),
                        child: Container(
                          width: 40,
                          height: 40,
                          padding: const EdgeInsets.all(4),
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: state.themeColor == color
                                  ? theme.colorScheme.onSurface
                                  : Colors.transparent,
                              width: 2,
                            ),
                          ),
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              color: color.seedColor,
                              shape: BoxShape.circle,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  String _colorLabel(AppLocalizations l10n, AppThemeColor color) =>
      switch (color) {
        AppThemeColor.green => l10n.themeColorGreen,
        AppThemeColor.blue => l10n.themeColorBlue,
        AppThemeColor.purple => l10n.themeColorPurple,
        AppThemeColor.orange => l10n.themeColorOrange,
        AppThemeColor.red => l10n.themeColorRed,
        AppThemeColor.teal => l10n.themeColorTeal,
        AppThemeColor.pink => l10n.themeColorPink,
        AppThemeColor.indigo => l10n.themeColorIndigo,
      };
}

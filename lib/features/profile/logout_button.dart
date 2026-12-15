import 'package:material_ui/material_ui.dart';

import 'package:spigaa/app/l10n.dart';
import 'package:spigaa/state/app_state.dart';

/// Outlined "sign out" button with a confirmation dialog.
class LogoutButton extends StatelessWidget {
  const LogoutButton({super.key, required this.state});

  final AppState state;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;

    return OutlinedButton.icon(
      icon: const Icon(Icons.logout),
      label: Text(l10n.logoutButton),
      style: OutlinedButton.styleFrom(foregroundColor: theme.colorScheme.error),
      onPressed: () async {
        final ok = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: Text(l10n.logoutDialogTitle),
            content: Text(l10n.logoutDialogMessage),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: Text(l10n.dialogCancel),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: Text(l10n.logoutButton),
              ),
            ],
          ),
        );
        if (ok == true) {
          await state.logout();
          if (!context.mounted) return;
          Navigator.of(context).popUntil((route) => route.isFirst);
        }
      },
    );
  }
}

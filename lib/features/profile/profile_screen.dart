import 'package:material_ui/material_ui.dart';

import '../../app/l10n.dart';
import '../../state/app_state.dart';
import '../../widgets/user_avatar.dart';
import '../../widgets/responsive_content.dart';
import 'account_card.dart';
import 'appearance_card.dart';
import 'classic_card.dart';
import 'language_card.dart';
import 'logout_button.dart';
import 'update_card.dart';

/// Perfil: account date from /user + logout.
class ProfileScreen extends StatelessWidget {
  const ProfileScreen({super.key, required this.state});

  final AppState state;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    final user = state.userProfile;

    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.profileTitle),
        leading: IconButton(
          icon: const Icon(Icons.arrow_back),
          onPressed: () => Navigator.pop(context),
        ),
      ),
      body: ResponsiveContent(
        maxWidth: 760,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Center(
              child: UserAvatar(
                photoUrl: state.classicPhotoUrl,
                radius: 40,
                child: Text(
                  (user?.name.isNotEmpty ?? false)
                      ? user!.name[0].toUpperCase()
                      : '?',
                  style: theme.textTheme.headlineMedium?.copyWith(
                    color: theme.colorScheme.onPrimaryContainer,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 16),
            Center(
              child: Text(
                user?.fullName ?? '—',
                style: theme.textTheme.titleLarge,
              ),
            ),
            Center(
              child: Text(
                user?.email ?? '',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
            const SizedBox(height: 24),
            AccountCard(
              userProfile: state.userProfile,
              enrollment: state.enrollment,
            ),
            const SizedBox(height: 24),
            AppearanceCard(state: state),
            const SizedBox(height: 24),
            LanguageCard(state: state),
            const SizedBox(height: 24),
            ClassicCard(state: state),
            const SizedBox(height: 24),
            UpdateCard(state: state),
            const SizedBox(height: 24),
            FilledButton(
              onPressed: () {
                showLicensePage(context: context);
              },
              child: Text(l10n.licensesButton),
            ),
            const SizedBox(height: 8),
            LogoutButton(state: state),
          ],
        ),
      ),
    );
  }
}

import 'package:material_ui/material_ui.dart';

import 'package:spigaa/app/l10n.dart';
import 'package:spigaa/state/app_state.dart';

/// Keeps returning users out of the sign-in form while their saved session is
/// being restored, and provides recovery actions if restoration temporarily fails.
class SessionRestoreScreen extends StatelessWidget {
  const SessionRestoreScreen({super.key, required this.state});

  final AppState state;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final isRestoring = state.status == AppStatus.restoring;

    return Scaffold(
      body: SafeArea(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: isRestoring
                  ? Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Semantics(
                          image: true,
                          label: l10n.appTitle,
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(26),
                            child: Image.asset(
                              'assets/branding/app_icon.png',
                              key: const ValueKey('session-restore-app-icon'),
                              width: 96,
                              height: 96,
                              fit: BoxFit.cover,
                            ),
                          ),
                        ),
                        const SizedBox(height: 28),
                        Semantics(
                          label: l10n.restoreLoading,
                          liveRegion: true,
                          child: const SizedBox(
                            width: 24,
                            height: 24,
                            child: CircularProgressIndicator(strokeWidth: 2.5),
                          ),
                        ),
                      ],
                    )
                  : Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(
                          l10n.restoreFailureTitle,
                          style: Theme.of(context).textTheme.headlineSmall,
                          textAlign: TextAlign.center,
                        ),
                        const SizedBox(height: 12),
                        Text(
                          l10n.restoreFailureMessage,
                          textAlign: TextAlign.center,
                        ),
                        const SizedBox(height: 24),
                        FilledButton(
                          onPressed: state.restore,
                          child: Text(l10n.retryButton),
                        ),
                        if (state.hasCachedClassicData) ...[
                          const SizedBox(height: 8),
                          OutlinedButton(
                            onPressed: state.viewCachedClassicData,
                            child: Text(l10n.restoreViewCachedData),
                          ),
                        ],
                        TextButton(
                          onPressed: state.signInInstead,
                          child: Text(l10n.restoreSignInButton),
                        ),
                      ],
                    ),
            ),
          ),
        ),
      ),
    );
  }
}

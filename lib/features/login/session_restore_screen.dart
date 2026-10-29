import 'package:flutter/material.dart';

import '../../app/l10n.dart';
import '../../state/app_state.dart';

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
                        // Neutral temporary app mark until the final logo is chosen.
                        Semantics(
                          image: true,
                          label: l10n.appTitle,
                          child: Container(
                            width: 96,
                            height: 96,
                            decoration: BoxDecoration(
                              color: Theme.of(context)
                                  .colorScheme
                                  .primaryContainer,
                              borderRadius: BorderRadius.circular(26),
                            ),
                            alignment: Alignment.center,
                            child: Icon(
                              Icons.school_rounded,
                              size: 56,
                              color: Theme.of(context).colorScheme.primary,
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

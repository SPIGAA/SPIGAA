import 'package:material_ui/material_ui.dart';

import '../app/l10n.dart';
import '../features/classic/classic_link_screen.dart';
import '../features/classic/classic_session_recovery.dart';
import '../state/app_state.dart';
import 'empty_state_card.dart';

/// "Link SIGAA" prompt: message + CTA that opens the link flow.
///
/// Shared by every screen gated on the SIGAA session (Courses, news) so the
/// unlinked / expired states look and behave the same everywhere.
///
/// Now recovery-aware: shows different UI based on the session recovery state.
class ClassicLinkPrompt extends StatelessWidget {
  const ClassicLinkPrompt({
    super.key,
    required this.state,
    required this.message,
  });

  final AppState state;
  final String message;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final recoveryState = state.recoveryState;

    // Never linked → unchanged (message + link CTA)
    if (!state.classicLinked) {
      return _buildNeverLinked(context, l10n);
    }

    // SIGAA was linked but session expired
    switch (recoveryState) {
      case ClassicRecoveryState.recovering:
        // Expired session and a recovery is running → show progress, no manual CTA
        return _buildReconnecting(context, l10n);

      case ClassicRecoveryState.requiresAuthentication:
        // Recovery needs the user (missing/rejected credentials, human verification)
        // → show classicRelinkNeeded + the link CTA
        return _buildNeedsAuthentication(context, l10n);

      case ClassicRecoveryState.failed:
        // Recovery failed (transient, budget exhausted) → show classicRelinkFailed
        // + a "try again" button wired to requestSessionRecovery()
        return _buildFailed(context, l10n);

      case ClassicRecoveryState.idle:
        // Idle but session expired (e.g. initial expiry before recovery starts,
        // or recovery was cancelled) → show classicRelinkNeeded + link CTA
        return _buildNeedsAuthentication(context, l10n);
    }
  }

  Widget _buildNeverLinked(BuildContext context, AppLocalizations l10n) {
    return Column(
      children: [
        EmptyStateCard(message),
        const SizedBox(height: 16),
        FilledButton.icon(
          onPressed: () => Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => ClassicLinkScreen(state: state)),
          ),
          icon: const Icon(Icons.link),
          label: Text(l10n.classicLinkButton),
        ),
      ],
    );
  }

  Widget _buildReconnecting(BuildContext context, AppLocalizations l10n) {
    return Column(
      children: [
        EmptyStateCard(l10n.classicRelinkProgress),
        const SizedBox(height: 16),
        // No manual CTA — the app is reconnecting by itself
        const SizedBox(
          width: 24,
          height: 24,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
      ],
    );
  }

  Widget _buildNeedsAuthentication(
    BuildContext context,
    AppLocalizations l10n,
  ) {
    return Column(
      children: [
        EmptyStateCard(l10n.classicRelinkNeeded),
        const SizedBox(height: 16),
        FilledButton.icon(
          onPressed: () => Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => ClassicLinkScreen(state: state)),
          ),
          icon: const Icon(Icons.link),
          label: Text(l10n.classicLinkButton),
        ),
      ],
    );
  }

  Widget _buildFailed(BuildContext context, AppLocalizations l10n) {
    return Column(
      children: [
        EmptyStateCard(l10n.classicRelinkFailed),
        const SizedBox(height: 16),
        FilledButton.icon(
          onPressed: () => state.requestSessionRecovery(),
          icon: const Icon(Icons.refresh),
          label: Text(l10n.retryButton),
        ),
      ],
    );
  }
}

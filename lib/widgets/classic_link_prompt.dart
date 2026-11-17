import 'package:material_ui/material_ui.dart';

import '../app/l10n.dart';
import '../features/classic/classic_link_screen.dart';
import '../state/app_state.dart';
import 'empty_state_card.dart';

/// "Link the classic site" prompt: message + CTA that opens the link flow.
///
/// Shared by every screen gated on the classic session (Courses, news) so the
/// unlinked / expired states look and behave the same everywhere.
class ClassicLinkPrompt extends StatelessWidget {
  const ClassicLinkPrompt({
    super.key,
    required this.state,
    required this.message,
  });

  final AppState state;

  /// Why the prompt shows: never linked ([ClassicLinkPrompt.unlinked]
  /// text from the caller) or session expired.
  final String message;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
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
}

import 'package:material_ui/material_ui.dart';

/// A card with a single centered message, shown when a list has no content.
///
/// Shared across features (Home / Schedule / Grades) so the "nothing here"
/// state looks the same everywhere.
class EmptyStateCard extends StatelessWidget {
  const EmptyStateCard(this.message, {super.key});

  final String message;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(padding: const EdgeInsets.all(16), child: Text(message)),
    );
  }
}

import 'package:material_ui/material_ui.dart';
import 'package:html/dom.dart' hide Text;

import '../../app/l10n.dart';
import '../../data/classic/classic.dart';
import '../../models.dart';
import '../../widgets/empty_state_card.dart';
import '../classic/classic_error_text.dart';
import 'quiz_tile.dart';

/// Quiz tab (source label: "Questionários"): a status list, **view-only** (plan
/// M6): rows carry no tap action, nothing is ever answered from the app;
/// answering happens on the website itself.
class QuizzesTab extends StatefulWidget {
  const QuizzesTab({super.key, required this.api, required this.base});

  final ClassicApi api;
  final Document base;

  @override
  State<QuizzesTab> createState() => _QuizzesTabState();
}

class _QuizzesTabState extends State<QuizzesTab>
    with AutomaticKeepAliveClientMixin {
  List<Quiz>? _questionarios;
  Object? _error;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _error = null);
    try {
      final quizzes = await widget.api.quizzes(widget.base);
      if (!mounted) return;
      setState(() => _questionarios = quizzes);
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = e);
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final l10n = context.l10n;

    final error = _error;
    if (error != null) {
      return ListView(
        padding: const EdgeInsets.all(16),
        children: [
          EmptyStateCard(classicErrorText(error, l10n)),
          const SizedBox(height: 16),
          FilledButton.tonal(onPressed: _load, child: Text(l10n.retryButton)),
        ],
      );
    }
    final quizzes = _questionarios;
    if (quizzes == null) {
      return const Center(child: CircularProgressIndicator());
    }
    if (quizzes.isEmpty) {
      return ListView(
        padding: const EdgeInsets.all(16),
        children: [EmptyStateCard(l10n.quizzesEmpty)],
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.symmetric(vertical: 8),
      itemCount: quizzes.length,
      separatorBuilder: (_, _) => const Divider(height: 8),
      itemBuilder: (context, index) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: QuizTile(item: quizzes[index]),
      ),
    );
  }
}

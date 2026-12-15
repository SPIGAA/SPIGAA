import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:spigaa/app/l10n.dart';
import 'package:spigaa/core/models/quiz.dart';
import 'package:spigaa/data/classic/classic_api.dart';

/// Renders the text/image/link blocks of a quiz question in document order.
class QuizContentView extends StatelessWidget {
  const QuizContentView({super.key, required this.api, required this.blocks});

  final ClassicApi api;
  final List<QuizContentBlock> blocks;

  @override
  Widget build(BuildContext context) {
    if (blocks.isEmpty) return const SizedBox.shrink();
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final block in blocks)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: switch (block) {
              QuizTextBlock(:final text) => Text(
                text,
                style: theme.textTheme.bodyMedium,
              ),
              QuizImageBlock(:final uri, :final alt) => _QuizImage(
                api: api,
                uri: uri,
                alt: alt,
              ),
              QuizLinkBlock(:final text, :final uri) => InkWell(
                onTap: () => _openLink(context, uri),
                child: Text(
                  text,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.primary,
                    decoration: TextDecoration.underline,
                  ),
                ),
              ),
            },
          ),
      ],
    );
  }

  Future<void> _openLink(BuildContext context, Uri uri) async {
    final l10n = context.l10n;
    var opened = false;
    try {
      opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {
      opened = false;
    }
    if (!opened && context.mounted) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(l10n.newsLinkError)));
    }
  }
}

/// Authenticated SIGAA image. The hidden SIGAA session supplies the bytes,
/// so a plain `Image.network` would get the login page instead.
class _QuizImage extends StatefulWidget {
  const _QuizImage({required this.api, required this.uri, required this.alt});

  final ClassicApi api;
  final Uri uri;
  final String alt;

  @override
  State<_QuizImage> createState() => _QuizImageState();
}

class _QuizImageState extends State<_QuizImage> {
  static final Map<String, Future<Uint8List>> _cache = {};

  late final Future<Uint8List> _bytes = _load();

  Future<Uint8List> _load() => _cache.putIfAbsent(
    widget.uri.toString(),
    () => widget.api.quizImage(widget.uri),
  );

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<Uint8List>(
      future: _bytes,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const SizedBox(
            height: 96,
            child: Center(child: CircularProgressIndicator()),
          );
        }
        final bytes = snapshot.data;
        if (bytes == null || bytes.isEmpty) {
          return _placeholder(context);
        }
        return ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 320),
          child: Image.memory(
            bytes,
            fit: BoxFit.contain,
            semanticLabel: widget.alt.isEmpty ? null : widget.alt,
            errorBuilder: (_, _, _) => _placeholder(context),
          ),
        );
      },
    );
  }

  Widget _placeholder(BuildContext context) {
    final theme = Theme.of(context);
    return Icon(
      Icons.image_not_supported_outlined,
      color: theme.colorScheme.onSurfaceVariant,
      semanticLabel: widget.alt,
    );
  }
}

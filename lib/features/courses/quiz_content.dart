import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../app/l10n.dart';
import '../../core/models/quiz.dart';
import '../../data/classic/classic_api.dart';
import '../../data/sync/classic_operation_queue.dart';
import '../../data/sync/classic_operation_runner.dart';

/// Renders the text/image/link blocks of a quiz question in document order.
class QuizContentView extends StatelessWidget {
  const QuizContentView({
    super.key,
    required this.api,
    required this.blocks,
    required this.runner,
  });

  final ClassicApi api;
  final List<QuizContentBlock> blocks;

  /// Runner of the shared queue; the image read is one logical operation.
  final ClassicOperationRunner runner;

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
                runner: runner,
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
  const _QuizImage({
    required this.api,
    required this.uri,
    required this.alt,
    required this.runner,
  });

  final ClassicApi api;
  final Uri uri;
  final String alt;

  /// Runner of the shared queue; the image read is one logical operation.
  final ClassicOperationRunner runner;

  @override
  State<_QuizImage> createState() => _QuizImageState();
}

class _QuizImageState extends State<_QuizImage> {
  static final Map<String, Future<Uint8List?>> _cache = {};

  late final Future<Uint8List?> _bytes = _load();

  /// Loads the image through the shared queue, caching the pending read.
  ///
  /// The cache holds the read, not the bytes: a second widget showing the
  /// same image waits for the same queued operation instead of asking the
  /// shared WebView twice.
  Future<Uint8List?> _load() async {
    final key = widget.uri.toString();
    final pending = _cache[key];
    if (pending != null) return pending;
    final future = widget.runner.valueOrNull<Uint8List>(
      label: 'quiz-image',
      priority: ClassicOperationPriority.foreground,
      isStale: () => !mounted,
      body: (token) => widget.api.quizImage(widget.uri),
    );
    _cache[key] = future;
    final bytes = await future;
    if (bytes == null && identical(_cache[key], future)) {
      // A skipped read (a disposed screen, a session transition) must not
      // poison the cache for the next widget that shows the same image.
      _cache.remove(key);
    }
    return bytes;
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<Uint8List?>(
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

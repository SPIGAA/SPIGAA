import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:spigaa/app/l10n.dart';
import 'package:spigaa/data/classic/classic.dart';
import 'package:spigaa/models.dart';
import 'package:spigaa/features/classic/attachment_downloader.dart';
import 'package:spigaa/features/classic/classic_error_text.dart';

/// One attachment row: files download and offer an explicit open action, links
/// open in the browser, internal-page shortcuts (tasks, quizzes, etc.)
/// render as a plain label.
class AttachmentChip extends StatefulWidget {
  const AttachmentChip({
    super.key,
    required this.api,
    required this.attachment,
  });

  final ClassicApi api;
  final Attachment attachment;

  @override
  State<AttachmentChip> createState() => _AttachmentChipState();
}

class _AttachmentChipState extends State<AttachmentChip> {
  bool _busy = false;

  Future<void> _activate() async {
    final l10n = context.l10n;
    final attachment = widget.attachment;

    if (attachment.command == null) {
      final link = attachment.link;
      if (link == null) return;
      try {
        final ok = await launchUrl(link, mode: LaunchMode.externalApplication);
        if (!ok && mounted) _snack(l10n.newsLinkError);
      } catch (_) {
        if (mounted) _snack(l10n.newsLinkError);
      }
      return;
    }

    setState(() => _busy = true);
    try {
      final downloaded = await AttachmentDownloader(widget.api)
          .download(attachment);
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(l10n.attachmentDownloaded(attachment.name)),
            duration: const Duration(seconds: 8),
            action: SnackBarAction(
              label: l10n.openButton,
              onPressed: () => unawaited(_openDownloaded(downloaded, l10n)),
            ),
          ),
        );
    } catch (e) {
      if (mounted) _snack(classicErrorText(e, l10n));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _openDownloaded(
    DownloadedAttachment attachment,
    AppLocalizations l10n,
  ) async {
    try {
      await AttachmentDownloader(widget.api).openDownloaded(attachment);
    } on AttachmentOpenException catch (e) {
      if (mounted) _snack(_openErrorText(e, l10n));
    } catch (e) {
      if (mounted) _snack(classicErrorText(e, l10n));
    }
  }

  /// Why the viewer refused: the generic message for ordinary failures, or
  /// — when no app handles the file type — the precise one, naming the
  /// extension and where the saved file is available.
  String _openErrorText(AttachmentOpenException e, AppLocalizations l10n) {
    if (!e.noHandlerAvailable) return l10n.attachmentOpenError;
    final ext = e.extension;
    final type = (ext == null || ext.isEmpty)
        ? l10n.attachmentFileType
        : ext.toUpperCase();
    if (!e.published) return l10n.attachmentWithoutReader(type);
    return Platform.isIOS
        ? l10n.attachmentSavedInDocuments(type)
        : l10n.attachmentSavedWithoutReader(type);
  }

  void _snack(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final attachment = widget.attachment;
    if (!attachment.actionable) {
      return Chip(
        visualDensity: VisualDensity.compact,
        avatar: const Icon(Icons.attach_file, size: 16),
        label: Text(attachment.name),
      );
    }
    return ActionChip(
      visualDensity: VisualDensity.compact,
      avatar: _busy
          ? const SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : Icon(
              attachment.command != null ? Icons.download_outlined : Icons.link,
              size: 16,
            ),
      label: Text(attachment.name),
      onPressed: _busy ? null : _activate,
    );
  }
}

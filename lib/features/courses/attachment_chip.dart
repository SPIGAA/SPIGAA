import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../app/l10n.dart';
import '../../data/classic/classic.dart';
import '../../data/sync/classic_operation_runner.dart';
import '../../models.dart';
import '../classic/attachment_downloader.dart';
import '../classic/classic_error_text.dart';

/// One attachment row: files download and offer an explicit open action, links
/// open in the browser, internal-page shortcuts (tasks, quizzes, etc.)
/// render as a plain label.
class AttachmentChip extends StatefulWidget {
  const AttachmentChip({
    super.key,
    required this.api,
    required this.attachment,
    required this.runner,
  });

  final ClassicApi api;
  final Attachment attachment;

  /// Runner of the shared queue; the download is one logical operation.
  final ClassicOperationRunner runner;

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
      final downloader = AttachmentDownloader(widget.api);
      // A copy already on the device needs no session read at all.
      final saved = await downloader.savedCopy(attachment.name);
      final downloaded = saved ?? await _fetchAndSave(downloader);
      if (downloaded == null || !mounted) return;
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

  /// Reads the file through the shared session and saves it afterwards.
  ///
  /// The download replays the attachment's JSF command: it shares the
  /// session's ViewState, so the read runs as one queued operation. Only the
  /// read holds the permit — the filesystem write happens after it is
  /// released, so a slow disk never blocks the other logical operations.
  ///
  /// Returns null when the operation was skipped (a session transition, a
  /// disposed screen): nothing must be published then.
  Future<DownloadedAttachment?> _fetchAndSave(
    AttachmentDownloader downloader,
  ) async {
    final attachment = widget.attachment;
    final outcome = await widget.runner.run<Uint8List>(
      label: 'attachment-download',
      isStale: () => !mounted,
      body: (token) => widget.api.downloadAttachment(attachment),
    );
    if (outcome.skipped) return null;
    return downloader.saveBytes(name: attachment.name, bytes: outcome.value!);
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

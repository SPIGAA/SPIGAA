import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'package:spigaa/app/l10n.dart';
import 'package:spigaa/core/contracts/classic_status.dart';
import 'package:spigaa/data/classic/classic.dart';
import 'package:spigaa/models.dart';
import 'package:spigaa/state/app_state.dart';
import 'package:spigaa/widgets/empty_state_card.dart';
import 'package:spigaa/features/classic/attachment_downloader.dart';
import 'package:spigaa/features/classic/classic_error_text.dart';

/// Read-only details for work that has already been submitted. This screen
/// only follows `viewSubmissionForm` and signed file-download links; it has no
/// access to the task's delivery form or any submission operation.
class TaskSubmissionScreen extends StatefulWidget {
  const TaskSubmissionScreen({
    super.key,
    required this.state,
    required this.api,
    required this.task,
  });

  final AppState state;
  final ClassicApi api;
  final Task task;

  @override
  State<TaskSubmissionScreen> createState() => _TaskSubmissionScreenState();
}

class _TaskSubmissionScreenState extends State<TaskSubmissionScreen> {
  TaskSubmissionDetails? _details;
  Object? _error;
  bool _loading = true;
  String? _downloadingName;

  @override
  void initState() {
    super.initState();
    widget.state.addListener(_onStateChanged);
    unawaited(_load());
  }

  @override
  void dispose() {
    widget.state.removeListener(_onStateChanged);
    super.dispose();
  }

  void _onStateChanged() {
    if (widget.state.classicData.status == ClassicDataStatus.ready &&
        _error != null &&
        classicNeedsRelink(_error!)) {
      unawaited(_load());
    }
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final details = await widget.api.taskSubmission(widget.task);
      if (!mounted) return;
      setState(() {
        _details = details;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error;
        _loading = false;
      });
    }
  }

  Future<void> _download(TaskSubmissionFile file) async {
    final l10n = context.l10n;
    setState(() => _downloadingName = file.name);
    try {
      final bytes = await widget.api.downloadTaskSubmissionFile(file);
      final downloaded = await AttachmentDownloader(widget.api)
          .saveBytes(name: file.name, bytes: bytes);
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(l10n.attachmentDownloaded(file.name)),
            duration: const Duration(seconds: 8),
            action: SnackBarAction(
              label: l10n.openButton,
              onPressed: () => unawaited(_openDownloaded(downloaded, l10n)),
            ),
          ),
        );
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(content: Text(classicErrorText(error, l10n))),
          );
      }
    } finally {
      if (mounted) setState(() => _downloadingName = null);
    }
  }

  Future<void> _openDownloaded(
    DownloadedAttachment attachment,
    AppLocalizations l10n,
  ) async {
    final isIOS = Theme.of(context).platform == TargetPlatform.iOS;
    try {
      await AttachmentDownloader(widget.api).openDownloaded(attachment);
    } on AttachmentOpenException catch (error) {
      final ext = error.extension;
      final type = ext == null || ext.isEmpty ? l10n.attachmentFileType : ext;
      final message = !error.noHandlerAvailable
          ? l10n.attachmentOpenError
          : !error.published
          ? l10n.attachmentWithoutReader(type)
          : isIOS
          ? l10n.attachmentSavedInDocuments(type)
          : l10n.attachmentSavedWithoutReader(type);
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(content: Text(message)));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final details = _details;
    final error = _error;

    return Scaffold(
      appBar: AppBar(title: Text(widget.task.title)),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : error != null
          ? ListView(
              padding: const EdgeInsets.all(16),
              children: [
                EmptyStateCard(classicErrorText(error, l10n)),
                const SizedBox(height: 16),
                FilledButton.tonal(
                  onPressed: _load,
                  child: Text(l10n.retryButton),
                ),
              ],
            )
          : _detailsView(details!, l10n, theme),
    );
  }

  Widget _detailsView(
    TaskSubmissionDetails details,
    AppLocalizations l10n,
    ThemeData theme,
  ) {
    final hasCorrection =
        details.gradeText.isNotEmpty ||
        details.correctionComments.isNotEmpty ||
        details.correctionFiles.isNotEmpty;

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        if (widget.task.dateText.isNotEmpty) ...[
          Text(
            widget.task.dateText,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 12),
        ],
        if (widget.task.description.isNotEmpty) ...[
          Text(widget.task.description, style: theme.textTheme.bodyMedium),
          const SizedBox(height: 20),
        ],
        _sectionHeading(context, l10n.taskYourSubmission),
        if (details.submittedFiles.isEmpty &&
            details.submissionComments.isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(l10n.taskNoSubmissionContent),
          ),
        for (final file in details.submittedFiles) _fileTile(file, l10n),
        if (details.submissionComments.isNotEmpty) ...[
          const SizedBox(height: 8),
          Text(l10n.taskSubmissionComments, style: theme.textTheme.titleSmall),
          const SizedBox(height: 4),
          Text(details.submissionComments),
        ],
        const SizedBox(height: 24),
        _sectionHeading(context, l10n.taskCorrection),
        if (!hasCorrection)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              l10n.taskNoCorrection,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        if (details.gradeText.isNotEmpty) ...[
          const SizedBox(height: 8),
          Text(
            l10n.taskGrade(details.gradeText),
            style: theme.textTheme.titleMedium,
          ),
        ],
        if (details.correctionComments.isNotEmpty) ...[
          const SizedBox(height: 8),
          Text(l10n.taskTeacherComments, style: theme.textTheme.titleSmall),
          const SizedBox(height: 4),
          Text(details.correctionComments),
        ],
        for (final file in details.correctionFiles) _fileTile(file, l10n),
      ],
    );
  }

  Widget _sectionHeading(BuildContext context, String text) => Padding(
    padding: const EdgeInsets.only(bottom: 4),
    child: Text(text, style: Theme.of(context).textTheme.titleLarge),
  );

  Widget _fileTile(TaskSubmissionFile file, AppLocalizations l10n) {
    final busy = _downloadingName == file.name;
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: const Icon(Icons.attach_file),
      title: Text(file.name, maxLines: 2, overflow: TextOverflow.ellipsis),
      trailing: IconButton(
        tooltip: l10n.taskDownloadFile,
        onPressed: _downloadingName == null ? () => _download(file) : null,
        icon: busy
            ? const SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : const Icon(Icons.download_outlined),
      ),
    );
  }
}

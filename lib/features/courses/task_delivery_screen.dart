import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';

import '../../app/l10n.dart';
import '../../data/classic/classic.dart';
import '../../models.dart';

/// Task delivery UI. The student picks a file and confirms the send; while
/// the form is open, background navigation is suppressed so SIGAA stays on
/// the delivery page.
class TaskDeliveryScreen extends StatefulWidget {
  const TaskDeliveryScreen({super.key, required this.task, required this.api});

  final Task task;
  final ClassicApi api;

  @override
  State<TaskDeliveryScreen> createState() => _TaskDeliveryScreenState();
}

class _SelectedTaskFile {
  const _SelectedTaskFile({
    required this.name,
    required this.size,
    required this.isImage,
    required this.isVideo,
    required this.path,
  });

  final String name;
  final int size;
  final bool isImage;
  final bool isVideo;
  final String? path;
}

enum _AttachmentSource { photo, file }

class _TaskDeliveryScreenState extends State<TaskDeliveryScreen> {
  static const _mediaChannel = MethodChannel('student_portal/task_media');
  static const _maxFileSizeBytes = 10 * 1024 * 1024;

  _SelectedTaskFile? _file;
  bool _picking = false;
  bool _submitting = false;

  /// Once a multipart send was attempted, its outcome may be unknown (the
  /// POST can reach SIGAA even when the response is lost). A second tap could
  /// deliver the file twice, so this screen never offers another send.
  bool _submitInDoubt = false;
  final _commentController = TextEditingController();
  ClassicBackgroundGuard? _backgroundGuard;

  @override
  void initState() {
    super.initState();
    _backgroundGuard = widget.api.coordinator.suppressBackground(
      'task delivery',
      blockNormal: true,
    );
    widget.api.coordinator.cancelPendingNonInteractive();
  }

  @override
  void dispose() {
    _backgroundGuard?.release();
    _commentController.dispose();
    super.dispose();
  }

  Future<void> _chooseAttachment() async {
    final l10n = context.l10n;
    final source = await showModalBottomSheet<_AttachmentSource>(
      context: context,
      builder: (context) => SafeArea(
        child: Wrap(
          children: [
            ListTile(
              leading: const Icon(Icons.photo_library_outlined),
              title: Text(l10n.taskSelectPhoto),
              onTap: () => Navigator.pop(context, _AttachmentSource.photo),
            ),
            ListTile(
              leading: const Icon(Icons.folder_open_outlined),
              title: Text(l10n.taskSelectFile),
              onTap: () => Navigator.pop(context, _AttachmentSource.file),
            ),
          ],
        ),
      ),
    );
    if (!mounted || source == null) return;
    switch (source) {
      case _AttachmentSource.photo:
        await _pickPhoto();
      case _AttachmentSource.file:
        await _pickFile();
    }
  }

  Future<void> _pickPhoto() async {
    setState(() => _picking = true);
    try {
      final result = await ImagePicker().pickMedia(requestFullMetadata: false);
      if (!mounted || result == null) return;
      final size = await result.length();
      if (!mounted) return;
      final selected = await _normalizeSelectedFile(
        name: result.name,
        path: result.path,
        originalSize: size,
      );
      if (!mounted) return;
      setState(() => _file = selected);
    } catch (error) {
      _showPickerError(error);
    } finally {
      if (mounted) {
        setState(() => _picking = false);
      }
    }
  }

  Future<void> _pickFile() async {
    setState(() => _picking = true);
    try {
      final result = await FilePicker.pickFile(type: FileType.any);
      if (!mounted || result == null) return;
      final size = result.lengthSync() ?? await result.length();
      if (size == null) throw StateError('Selected file size is unavailable.');
      if (!mounted) return;
      final selected = await _normalizeSelectedFile(
        name: result.name,
        path: result.path,
        originalSize: size,
      );
      if (!mounted) return;
      setState(() => _file = selected);
    } catch (error) {
      _showPickerError(error);
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  Future<_SelectedTaskFile> _normalizeSelectedFile({
    required String name,
    required String? path,
    required int originalSize,
  }) async {
    if (originalSize > _maxFileSizeBytes) {
      throw const _TaskFileTooLargeException();
    }

    var savedPath = path;
    var savedName = name;
    final extension = name.split('.').last.toLowerCase();
    final outputFormat = switch (extension) {
      'heic' || 'heif' => 'png',
      'mov' => 'mp4',
      _ => null,
    };

    if (Platform.isIOS && outputFormat != null) {
      if (path == null || path.isEmpty) {
        throw StateError('Selected media has no local path for conversion.');
      }
      savedPath = await _mediaChannel.invokeMethod<String>(
        'convertSelectedTaskMedia',
        {'path': path, 'format': outputFormat},
      );
      if (savedPath == null || savedPath.isEmpty) {
        throw StateError('Selected media could not be converted.');
      }
      final baseName = name.contains('.')
          ? name.substring(0, name.lastIndexOf('.'))
          : name;
      savedName = '$baseName.$outputFormat';
    }

    final size = Platform.isIOS && savedPath != null
        ? await File(savedPath).length()
        : originalSize;
    if (size > _maxFileSizeBytes) {
      if (Platform.isIOS && outputFormat != null && savedPath != null) {
        try {
          await File(savedPath).delete();
        } catch (_) {
          // Cleanup of a temporary conversion is best effort.
        }
      }
      throw const _TaskFileTooLargeException();
    }
    final finalExtension = savedName.split('.').last.toLowerCase();
    return _SelectedTaskFile(
      name: savedName,
      size: size,
      isImage: const {
        'png',
        'jpg',
        'jpeg',
        'heic',
        'heif',
      }.contains(finalExtension),
      isVideo: const {'mp4', 'mov', 'm4v'}.contains(finalExtension),
      path: savedPath,
    );
  }

  Future<void> _submit() async {
    final file = _file;
    if (file == null || file.path == null || file.path!.isEmpty) {
      _showPickerError();
      return;
    }
    setState(() => _submitting = true);

    // Local validation happens before any POST, so a failure here is safe to
    // retry after the user picks another file.
    late final Uint8List bytes;
    try {
      bytes = await File(file.path!).readAsBytes();
      if (bytes.length > _maxFileSizeBytes) {
        throw const _TaskFileTooLargeException();
      }
    } catch (error) {
      if (!mounted) return;
      _showSubmitError(error);
      setState(() => _submitting = false);
      return;
    }

    try {
      await widget.api.submitTask(
        widget.task,
        fileName: file.name,
        fileBytes: bytes,
        comments: _commentController.text,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(context.l10n.taskSubmitSuccess)));
      Navigator.of(context).pop();
    } catch (error) {
      // The POST may already have reached SIGAA. Never send it a second time
      // from this screen; the user must reopen the task to re-establish state.
      _submitInDoubt = true;
      if (!mounted) return;
      _showSubmitError(error);
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  void _showSubmitError(Object error) {
    if (!mounted) return;
    final message = error is _TaskFileTooLargeException
        ? context.l10n.taskFileTooLarge
        : context.l10n.taskSubmitError;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  void _showPickerError([Object? error]) {
    if (!mounted) return;
    final message = error is _TaskFileTooLargeException
        ? context.l10n.taskFileTooLarge
        : context.l10n.taskFilePickerError;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  String _sizeLabel(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final file = _file;

    return Scaffold(
      appBar: AppBar(title: Text(l10n.taskDeliveryTitle)),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(widget.task.title, style: theme.textTheme.headlineSmall),
          if (widget.task.dateText.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              widget.task.dateText,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
          if (widget.task.description.isNotEmpty) ...[
            const SizedBox(height: 20),
            Text(widget.task.description, style: theme.textTheme.bodyMedium),
          ],
          const SizedBox(height: 24),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(l10n.taskChooseFile, style: theme.textTheme.titleMedium),
                  const SizedBox(height: 6),
                  Text(
                    l10n.taskLocalOnlyNotice,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 16),
                  if (file != null) ...[
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(
                        file.isImage
                            ? Icons.photo_outlined
                            : file.isVideo
                            ? Icons.video_file_outlined
                            : Icons.insert_drive_file_outlined,
                      ),
                      title: Text(
                        file.name,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(_sizeLabel(file.size)),
                      trailing: IconButton(
                        tooltip: l10n.taskRemoveFile,
                        onPressed: _picking || _submitting
                            ? null
                            : () => setState(() => _file = null),
                        icon: const Icon(Icons.close),
                      ),
                    ),
                  ],
                  OutlinedButton.icon(
                    onPressed: _picking || _submitting
                        ? null
                        : _chooseAttachment,
                    icon: _picking
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : Icon(
                            file == null ? Icons.attach_file : Icons.swap_horiz,
                          ),
                    label: Text(
                      _picking
                          ? l10n.taskOpeningPicker
                          : file == null
                          ? l10n.taskSelectAttachment
                          : l10n.taskReplaceAttachment,
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 20),
          TextField(
            controller: _commentController,
            minLines: 3,
            maxLines: 6,
            textCapitalization: TextCapitalization.sentences,
            decoration: InputDecoration(
              labelText: l10n.taskCommentsVisibleToTeacher,
              alignLabelWithHint: true,
              border: const OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 16),
          FilledButton.icon(
            onPressed: _picking || _submitting || _submitInDoubt || file == null
                ? null
                : _submit,
            icon: _submitting
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.upload_file),
            label: Text(_submitting ? l10n.taskSubmitting : l10n.taskSubmit),
          ),
          const SizedBox(height: 8),
          Text(
            l10n.taskSubmitReadyNotice,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

class _TaskFileTooLargeException implements Exception {
  const _TaskFileTooLargeException();
}

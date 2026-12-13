/// Saves a lesson attachment and hands it to the system viewer.
///
/// Android writes a public **Downloads** copy (MediaStore on Android 10+)
/// and an app-private twin. iOS has no shared Downloads folder, so its copy
/// lives in the app's File Sharing-enabled Documents folder. These also act
/// as the cache — a saved copy opens without re-downloading (a name without
/// an extension is stored with one sniffed from its bytes).
/// Every filesystem/plugin call sits behind a static seam so widget tests
/// run fully in-memory — no platform channels, no real I/O.
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:file_saver/file_saver.dart';
import 'package:open_filex/open_filex.dart';
import 'package:path_provider/path_provider.dart';

import '../../data/classic/classic.dart';
import '../../data/logging.dart';
import '../../models.dart';

/// What the system viewer answered with.
enum AttachmentOpenResult {
  /// Opened.
  opened,

  /// Nothing installed handles this file type (no PDF reader…).
  noHandlerAvailable,

  /// Any other failure: missing file, permission, internal error.
  failed,
}

/// The file could not be handed to a viewer; [noHandlerAvailable], [published] and
/// [extension] let the chip explain *why* ("no app opens .pdf") and where the
/// saved copy is available.
class AttachmentOpenException implements Exception {
  const AttachmentOpenException({
    required this.noHandlerAvailable,
    required this.published,
    this.extension,
  });

  /// The failure was "no app on the device opens this type".
  final bool noHandlerAvailable;

  /// The copy was saved to the user's accessible Downloads/Documents location.
  final bool published;

  /// Extension of the file that failed ('' when it had none); the chip
  /// renders it as "PDF", falling back to a localized "this file".
  final String? extension;
}

/// A downloaded file ready for a user-requested open action.
class DownloadedAttachment {
  const DownloadedAttachment({
    required this.path,
    required this.published,
    required this.extension,
  });

  final String path;
  final bool published;
  final String extension;
}

class AttachmentDownloader {
  AttachmentDownloader(this.api);

  final ClassicApi api;

  /// Target path for a (sanitized) file name — creates the folder.
  /// Overridden in tests.
  static Future<String> Function(String name) prepare = _prepare;

  /// The saved copy for [path]: its (possibly sniffed-extension) path
  /// plus bytes, or null when nothing was saved yet. Overridden in tests.
  static Future<({String path, List<int> bytes})?> Function(String path) read =
      _read;

  /// Persists the app-private twin at [path]. Overridden in tests.
  static Future<void> Function(String path, List<int> bytes) write = _write;

  /// Publishes [name] (carrying the extension) into the public Downloads
  /// folder. Overridden in tests.
  static Future<void> Function(String name, List<int> bytes) publish = _publish;

  /// Opens [path] with the system viewer. Overridden in tests.
  static Future<AttachmentOpenResult> Function(String path) open = _open;

  /// Downloads [attachment] (or reuses the saved copy) without opening it.
  Future<DownloadedAttachment> download(Attachment attachment) async {
    final saved = await savedCopy(attachment.name);
    if (saved != null) return saved;
    final bytes = await api.downloadAttachment(attachment);
    return saveBytes(name: attachment.name, bytes: bytes);
  }

  /// The copy of [name] already saved on the device, or null when there is
  /// none.
  ///
  /// Read-only: it never downloads and never writes. It lets a caller keep
  /// the session read — the only part that needs the shared WebView — apart
  /// from the filesystem work.
  Future<DownloadedAttachment?> savedCopy(String name) async {
    final path = await prepare(sanitizeAttachmentName(name));
    final saved = await read(path);
    if (saved == null) return null;
    return DownloadedAttachment(
      path: saved.path,
      // A cached file is already in the user's accessible Documents or
      // Downloads location.
      published: true,
      extension: _extensionOf(saved.path),
    );
  }

  /// Saves bytes fetched from a read-only existing-submission link.
  Future<DownloadedAttachment> saveBytes({
    required String name,
    required List<int> bytes,
  }) async {
    final path = await prepare(sanitizeAttachmentName(name));
    final saved = await read(path);
    if (saved != null) {
      return DownloadedAttachment(
        path: saved.path,
        published: true,
        extension: _extensionOf(saved.path),
      );
    }
    return _storeBytes(path, bytes);
  }

  Future<DownloadedAttachment> _storeBytes(String path, List<int> bytes) async {
    var destinationPath = path;
    if (_extensionOf(path).isEmpty) {
      // SIGAA sometimes labels files without an extension; sniff a common
      // type so Files/download managers can identify it.
      final ext = guessAttachmentExtension(Uint8List.fromList(bytes));
      if (ext != null) destinationPath = '$path.$ext';
    }
    await write(destinationPath, bytes);
    var published = false;
    try {
      await publish(destinationPath.split('/').last, bytes);
      published = true;
    } catch (e) {
      appLog('attachment: failed to save in Downloads (${e.runtimeType})');
    }
    return DownloadedAttachment(
      path: destinationPath,
      published: published,
      extension: _extensionOf(destinationPath),
    );
  }

  /// Opens a previously downloaded file after an explicit user action.
  Future<void> openDownloaded(DownloadedAttachment attachment) async {
    final openForm = await open(attachment.path);
    if (openForm != AttachmentOpenResult.opened) {
      throw AttachmentOpenException(
        noHandlerAvailable: openForm == AttachmentOpenResult.noHandlerAvailable,
        published: attachment.published,
        extension: attachment.extension,
      );
    }
  }
}

/// File name safe for storage: no path separators, no hidden files, never
/// empty.
String sanitizeAttachmentName(String name) {
  var cleaned = name.replaceAll(RegExp(r'[/\\:*?"<>|]'), '_').trim();
  while (cleaned.startsWith('.')) {
    cleaned = cleaned.substring(1).trim();
  }
  return cleaned.isEmpty ? 'attachment' : cleaned;
}

/// Extension from magic bytes, for names SIGAA gave without one
/// (null when the format isn't recognized).
String? guessAttachmentExtension(Uint8List bytes) {
  bool at(int i, List<int> sig) =>
      bytes.length >= i + sig.length &&
      List.generate(sig.length, (k) => bytes[i + k]).join(',') == sig.join(',');
  if (at(0, [0x25, 0x50, 0x44, 0x46])) return 'pdf'; // %PDF
  if (at(0, [0x89, 0x50, 0x4E, 0x47])) return 'png';
  if (at(0, [0xFF, 0xD8, 0xFF])) return 'jpg';
  if (at(0, [0x47, 0x49, 0x46, 0x38])) return 'gif'; // GIF8
  if (at(0, [0x50, 0x4B])) return 'zip';
  if (at(8, [0x66, 0x74, 0x79, 0x70])) return 'mp4'; // ....ftyp
  return null;
}

/// Among [nomes], the previously saved copy of [path] that gained a
/// sniffed extension (`relatorio` → `relatorio.pdf`); null when absent.
/// Names that already have an extension never match (their copy is
/// [path] itself).
String? sniffedMate(String path, Iterable<String> nomes) {
  if (_extensionOf(path).isNotEmpty) return null;
  final name = path.split('/').last;
  for (final other in nomes) {
    if (other.startsWith('$name.')) return other;
  }
  return null;
}

String _extensionOf(String path) {
  final name = path.split('/').last;
  final dot = name.lastIndexOf('.');
  return (dot > 0 && dot < name.length - 1) ? name.substring(dot + 1) : '';
}

Future<String> _prepare(String name) async {
  final docs = await getApplicationDocumentsDirectory();
  // iOS has no shared Downloads directory. Keep exported attachments at the
  // Documents root so Files and iTunes/File Sharing can expose them.
  if (Platform.isIOS) return '${docs.path}/$name';

  // The pre-Downloads build cached privately without ever publishing to
  // the real Downloads folder — drop it once so the first tap after the
  // update re-downloads and lands there (the legacy folder never returns).
  final legacy = Directory('${docs.path}/anexos');
  if (await legacy.exists()) await legacy.delete(recursive: true);
  final dir = Directory('${docs.path}/downloads');
  if (!await dir.exists()) await dir.create(recursive: true);
  return '${dir.path}/$name';
}

Future<({String path, List<int> bytes})?> _read(String path) async {
  final file = File(path);
  try {
    if (await file.exists()) {
      return (path: path, bytes: await file.readAsBytes());
    }
    final mate = sniffedMate(
      path,
      await file.parent
          .list()
          .where((e) => e is File)
          .map((e) => e.path.split('/').last)
          .toList(),
    );
    if (mate != null) {
      final other = File('${file.parent.path}/$mate');
      return (path: other.path, bytes: await other.readAsBytes());
    }
  } catch (_) {
    // Folder missing (or unreadable) → nothing saved.
  }
  return null;
}

Future<void> _write(String path, List<int> bytes) async {
  final file = File(path);
  await file.parent.create(recursive: true);
  await file.writeAsBytes(bytes, flush: true);
}

/// Writes [bytes] into the public Downloads folder as [name] (MediaStore
/// on Android 10+; the system renames on name clashes, so this is only
/// ever called once per download).
Future<void> _publish(String name, List<int> bytes) async {
  // The iOS copy is already in the app's shared Documents folder. The plugin's
  // saveToDownloads API is Android-only and throws on iOS.
  if (Platform.isIOS) {
    appLog('attachment: saved in app Documents');
    return;
  }

  final ext = _extensionOf(name);
  final base = ext.isEmpty
      ? name
      : name.substring(0, name.length - ext.length - 1);
  await FileSaver.instance.saveToDownloads(
    name: base,
    bytes: bytes is Uint8List ? bytes : Uint8List.fromList(bytes),
    fileExtension: ext,
    mimeType: _mimeType(ext),
  );
  appLog('attachment: saved in Downloads');
}

MimeType _mimeType(String ext) => switch (ext.toLowerCase()) {
  'pdf' => MimeType.pdf,
  'png' => MimeType.png,
  'jpg' || 'jpeg' => MimeType.jpeg,
  'gif' => MimeType.gif,
  'zip' => MimeType.zip,
  'mp4' => MimeType.mp4Video,
  _ => MimeType.other,
};

Future<AttachmentOpenResult> _open(String path) async {
  try {
    final result = await OpenFilex.open(path);
    return switch (result.type) {
      ResultType.done => AttachmentOpenResult.opened,
      ResultType.noAppToOpen => AttachmentOpenResult.noHandlerAvailable,
      _ => AttachmentOpenResult.failed,
    };
  } catch (_) {
    return AttachmentOpenResult.failed;
  }
}

/// Where SIGAA pages come from: same-origin GETs, JSF POSTs, and
/// byte-streaming reads for existing files.
///
/// Production implements this on the linked WebView
/// ([ClassicDataController]); tests feed saved fixtures through a fake.
/// Same code path, no network, no WebView.
library;

import 'dart:typed_data';

/// Where SIGAA pages come from: same-origin GETs, JSF POSTs, and
/// byte-streaming reads for existing files.
abstract interface class ClassicHtmlSource {
  Future<String> get(String path);

  /// Same-origin GET whose response is an existing file rather than HTML.
  Future<Uint8List> getBytes(Uri url);

  Future<String> post(Uri action, Map<String, String> fields);

  /// Like [post], but preserves repeated field names (SIGAA's checkbox groups
  /// post one entry per selected value).
  Future<String> postFields(Uri action, List<MapEntry<String, String>> fields);

  /// Replays [action] as a POST and returns the response body as bytes
  /// (SIGAA streams attachments straight from the JSF command).
  Future<Uint8List> postBytes(Uri action, Map<String, String> fields);

  /// Sends a user-confirmed task attachment as a multipart form submission.
  Future<String> postMultipart(
    Uri action,
    Map<String, String> fields, {
    required String fileField,
    required String fileName,
    required Uint8List fileBytes,
  });

  /// Invalidates any cached response for [path], forcing a fresh fetch on the
  /// next [get] call. Implementations that don't cache may leave this as a
  /// no-op.
  void invalidateCache(String path);
}

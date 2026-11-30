// Shared classic-site fixtures for tests: file access + an in-memory
// ClassicHtmlSource serving them (no network, no WebView).

import 'dart:io';
import 'dart:typed_data';

import 'package:student_portal/data/classic/classic.dart';

/// Reads a fixture from `test/fixtures/classic/`.
String fixture(String name) =>
    File('test/fixtures/classic/$name').readAsStringSync();

/// Serves one queued response per (method, path); the queue advances on each
/// call so a single path can answer differently across a flow (e.g. the
/// paginated Principal page first, the list view after the toggle POST).
class FakeClassicSource implements ClassicHtmlSource, ClassicSessionHost {
  FakeClassicSource({
    ClassicSessionCoordinator? coordinator,
    bool seedClassList = true,
  }) : sessionCoordinator = coordinator ?? ClassicSessionCoordinator() {
    // Opening a class now validates against the canonical class list. Most
    // fixtures only care about the selected class, so provide the shared list
    // by default; tests can disable it to exercise listing failures.
    if (seedClassList) {
      onGet(ClassicApi.coursesPath, fixture('turmas.html'));
    }
  }

  /// Shared with every `ClassicApi` built from this fake, just like the real
  /// WebView controller shares one session with its APIs.
  @override
  final ClassicSessionCoordinator sessionCoordinator;

  final _gets = <String, List<String>>{};
  final _getBytes = <String, List<Uint8List>>{};
  final _posts = <String, List<String>>{};
  final _postBytes = <String, List<Uint8List>>{};
  final log = <String>[];

  /// Every POST's fields, in call order (repeated names preserved), for
  /// asserting exactly what a submission sent.
  final postFieldsLog = <List<MapEntry<String, String>>>[];

  void onGet(String path, String html) =>
      _gets.putIfAbsent(path, () => []).add(html);

  void onGetBytes(String url, List<int> bytes) =>
      _getBytes.putIfAbsent(url, () => []).add(Uint8List.fromList(bytes));

  void onPost(String path, String html) =>
      _posts.putIfAbsent(path, () => []).add(html);

  void onPostBytes(String path, List<int> bytes) =>
      _postBytes.putIfAbsent(path, () => []).add(Uint8List.fromList(bytes));

  T _next<T>(Map<String, List<T>> queues, String key) {
    final queue = queues[key];
    if (queue == null || queue.isEmpty) {
      throw StateError('missing fixture for $key');
    }
    return queue.length == 1 ? queue.first : queue.removeAt(0);
  }

  @override
  Future<String> get(String path) async {
    log.add('GET $path');
    return _next(_gets, path);
  }

  @override
  Future<Uint8List> getBytes(Uri url) async {
    log.add('GET_BYTES ${url.path}');
    return _next(_getBytes, url.toString());
  }

  @override
  Future<String> post(Uri action, Map<String, String> fields) =>
      postFields(action, fields.entries.toList(growable: false));

  @override
  Future<String> postFields(
    Uri action,
    List<MapEntry<String, String>> fields,
  ) async {
    log.add('POST ${action.path}');
    postFieldsLog.add(List.of(fields));
    return _next(_posts, action.path);
  }

  @override
  Future<Uint8List> postBytes(Uri action, Map<String, String> fields) async {
    log.add('POST_BYTES ${action.path}');
    return _next(_postBytes, action.path);
  }

  @override
  Future<String> postMultipart(
    Uri action,
    Map<String, String> fields, {
    required String fileField,
    required String fileName,
    required Uint8List fileBytes,
  }) async {
    log.add('POST_MULTIPART ${action.path}');
    return _next(_posts, action.path);
  }
}

// Shared SIGAA fixtures for tests: file access + an in-memory
// ClassicHtmlSource serving them (no network, no WebView).

import 'dart:io';
import 'dart:typed_data';

import 'package:student_portal/data/classic/classic.dart';
import 'package:student_portal/data/sync/classic_operation_queue.dart';
import 'package:student_portal/data/sync/classic_operation_runner.dart';

/// Reads a fixture from `test/fixtures/classic/`.
String fixture(String name) =>
    File('test/fixtures/classic/$name').readAsStringSync();

/// A runner over [queue], or over a fresh queue when none is given.
///
/// Widgets that are built without an [AppState] (a tab, a quiz screen) still
/// have to take part in the shared queue; the tests pass this runner when
/// they only exercise one surface in isolation.
ClassicOperationRunner testRunner([ClassicOperationQueue? queue]) =>
    ClassicOperationRunner(queue ?? ClassicOperationQueue());

/// Serves one queued response per (method, path); the queue advances on each
/// call so a single path can answer differently across a flow (e.g. the
/// paginated Principal page first, the list view after the toggle POST).
class FakeClassicSource implements ClassicHtmlSource {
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

  @override
  void invalidateCache(String path) {
    // Fake source doesn't cache GETs; each call consumes the next queued response.
    // This is a no-op for tests but satisfies the interface.
  }
}

/// The course page for one of the two same-name sections. The form action is
/// rewritten to the grade-report endpoint, like the other grade fixtures do.
String sameNameCoursePage(String courseCode) => fixture('course_base.html')
    .replaceFirst('TEST101', courseCode)
    .replaceFirst(
      '/sigaa/ensino/turma/consultar_turma.jsf',
      '/sigaa/ava/index.jsf',
    );

/// Serves two current sections that share the same display name
/// ("Synthetic Course") but have distinct `idTurma`s, so only the id can tell
/// them apart. Used to prove identity never falls back to the description.
///
/// Course pages are answered by `idTurma`; grade reports have no subject field,
/// so they are queued in request order (the batch is sequential).
class TwoSectionGradeSource extends FakeClassicSource {
  TwoSectionGradeSource({
    Set<String> failingSubjects = const {},
    Map<String, int> maxFailuresBySubject = const {},
    this._failure = const ClassicNeedsRelinkException(),
    List<String> gradeReports = const [
      'grades.html',
      'grades_same_name_b.html',
    ],
  }) : _failing = failingSubjects,
       _maxFailures = maxFailuresBySubject,
       _reports = List.of(gradeReports) {
    onGet(ClassicApi.portalPath, fixture('portal_same_name.html'));
    onGet(ClassicApi.coursesPath, fixture('turmas_same_name.html'));
  }

  static const String sectionA = 'fixture-section-a';
  static const String sectionB = 'fixture-section-b';

  final Set<String> _failing;
  final Map<String, int> _maxFailures;
  final Object _failure;
  final List<String> _reports;
  final Map<String, int> _attempts = {};

  int attemptsFor(String subjectId) => _attempts[subjectId] ?? 0;

  /// Appends grade reports for later loads (each successful subject consumes one).
  void queueReports(Iterable<String> fixtureNames) =>
      _reports.addAll(fixtureNames);

  @override
  Future<String> post(Uri action, Map<String, String> fields) async {
    if (action.path == '/sigaa/portais/discente/turmas.jsf') {
      final idTurma = fields['idTurma'];
      if (idTurma != null) {
        final attempts = (_attempts[idTurma] ?? 0) + 1;
        _attempts[idTurma] = attempts;
        if (_failing.contains(idTurma) &&
            attempts <= (_maxFailures[idTurma] ?? 0)) {
          throw _failure;
        }
      }
      if (idTurma == sectionA) return sameNameCoursePage('TEST101');
      if (idTurma == sectionB) return sameNameCoursePage('TEST102');
    }
    if (action.path == '/sigaa/ava/index.jsf' && _reports.isNotEmpty) {
      return fixture(_reports.removeAt(0));
    }
    return super.post(action, fields);
  }
}

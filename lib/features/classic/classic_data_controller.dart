/// The hidden WebView session that fetches classic-SIGAA pages.
///
/// Production transport for [ClassicHtmlSource]: one long-lived, off-screen
/// WebView (cookies persist app-wide via Android's `CookieManager`), warmed
/// by loading the portal so the Radware JS state is fresh, then queried with
/// in-page `fetch()` — same-origin, carries the session. Tests never touch
/// this class: they inject a fake source into `AppState.classicSource`.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:webview_all/webview_all.dart';

import '../../data/classic/classic.dart';
import '../../data/logging.dart';
import 'classic_login_js.dart';

/// Lifecycle of the classic session WebView.
enum ClassicDataStatus {
  /// Not attached (unlinked or host not built yet).
  idle,

  /// Portal is loading / Radware JS running.
  warming,

  /// Portal reached → fetches allowed.
  ready,

  /// Session dead or login wall → run the link flow again.
  needsRelink,
}

class ClassicDataController extends ChangeNotifier
    implements ClassicHtmlSource {
  ClassicDataController({Uri? origin}) : origin = origin ?? _defaultOrigin;

  static final Uri _defaultOrigin = Uri.parse('https://sigaa.ifsc.edu.br');
  static const String portalPath = '/sigaa/portais/discente/discente.jsf';

  /// How long a GET stays warm (screens re-fetching the portal share it).
  static const Duration _ttl = Duration(seconds: 60);

  /// Generous budgets: first load includes the Radware challenge JS.
  static const Duration _attachTimeout = Duration(seconds: 15);
  static const Duration _warmTimeout = Duration(seconds: 40);
  static const Duration _requestTimeout = Duration(seconds: 30);
  static const Duration _downloadTimeout = Duration(seconds: 90);
  static const Duration _autoRelinkTimeout = Duration(seconds: 45);
  static const Duration _autoRelinkPollInterval = Duration(milliseconds: 400);

  /// Base64 characters pulled per poll (multiple of 4 so chunks re-join
  /// cleanly); keeps each `evaluateJavascript` round-trip small even for
  /// multi-megabyte attachments.
  static const int _chunkChars = 512 * 1000;

  /// Sentinel protocol shared by the HTML and byte pollers: `@@WAIT@` keeps
  /// polling, `@@ERR@` carries the in-page error message.
  static const String _htmlPollJs =
      '(function(){'
      'if (window.__sigE) return "@@ERR@" + window.__sigE;'
      'if (window.__sigR === null || window.__sigR === undefined)'
      ' return "@@WAIT@";'
      'return window.__sigR;'
      '})()';

  final Uri origin;

  WebViewController? _controller;
  ClassicDataStatus status = ClassicDataStatus.idle;
  String? _lastPagePath;

  Completer<void> _attached = Completer<void>();
  Completer<void> _warmed = Completer<void>();
  Timer? _warmTimer;
  Timer? _autoRelinkPoll;
  Completer<bool>? _autoRelinkResult;
  String? _autoRelinkUsername;
  String? _autoRelinkPassword;
  DateTime? _autoRelinkStartedAt;
  bool _autoRelinkPostClick = false;
  int _autoRelinkClicks = 0;
  final _cache = <String, _Entry>{};
  Future<void> _requestsBusy = Future<void>.value();

  WebViewController? get webViewController => _controller;
  bool get attached => _controller != null;
  bool get ready => status == ClassicDataStatus.ready;

  /// Creates and warms the platform view. Idempotent; called by the host
  /// widget while the app is linked.
  Future<void> ensureAttached() async {
    if (_controller != null) return;
    final controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setBackgroundColor(const Color(0x00000000))
      ..setNavigationDelegate(
        NavigationDelegate(
          onPageStarted: _onPageStarted,
          onPageFinished: _onPageFinished,
          onProgress: (progress) {
            if (progress == 0 ||
                progress == 25 ||
                progress == 50 ||
                progress == 75 ||
                progress == 100) {
              appLog('classicData: page load progress=$progress%');
            }
          },
          onWebResourceError: (error) {
            if (error.isForMainFrame ?? true) {
              final path = error.url == null
                  ? '(unknown path)'
                  : Uri.tryParse(error.url!)?.path ?? '(unknown path)';
              appLog(
                'classicData: main-frame load error code=${error.errorCode} '
                'path=$path',
              );
            }
          },
        ),
      );
    _controller = controller;
    status = ClassicDataStatus.warming;
    if (!_attached.isCompleted) _attached.complete();
    notifyListeners();
    appLog('classicData: attaching WebView and warming the portal');
    await _installJavaScriptDialogHandlers(controller);
    await controller.loadRequest(origin.replace(path: portalPath));
    _warmTimer?.cancel();
    _warmTimer = Timer(_warmTimeout, _onWarmTimeout);
  }

  /// Answers JavaScript dialogs instead of leaving them to the platform.
  ///
  /// WebKitGTK (Linux) shows a native modal when no handler is registered.
  /// This view is off-screen, so such a modal can never be dismissed and the
  /// page load never finishes — the portal's expired-session page calls
  /// `alert()` before redirecting to the login form. Other engines either
  /// suppress the dialog or route it to the app, but handling it explicitly
  /// keeps the warm-up/relink flow identical on every platform.
  Future<void> _installJavaScriptDialogHandlers(
    WebViewController controller,
  ) async {
    try {
      await controller.setOnJavaScriptAlertDialog((request) async {
        appLog('classicData: dismissed JS alert on ${_safePath(request.url)}');
      });
      await controller.setOnJavaScriptConfirmDialog((request) async {
        appLog('classicData: accepted JS confirm on ${_safePath(request.url)}');
        return true;
      });
      await controller.setOnJavaScriptTextInputDialog((request) async {
        appLog('classicData: dismissed JS prompt on ${_safePath(request.url)}');
        return '';
      });
    } catch (error) {
      // Dialog hooks are best-effort; an engine without them keeps its
      // default behavior instead of failing the whole attach.
      appLog(
        'classicData: could not install JS dialog handlers '
        '(${error.runtimeType})',
      );
    }
  }

  /// Re-authenticates through the existing hidden WebView without navigating
  /// away from the user's current app screen. Returns false if the saved
  /// credentials were rejected, the challenge needed manual interaction, or
  /// the portal could not be reached in time.
  Future<bool> relinkWithCredentials({
    required String username,
    required String password,
  }) async {
    final controller = _controller;
    if (controller == null || _autoRelinkResult != null) return false;

    _cache.clear();
    _warmTimer?.cancel();
    _warmed = Completer<void>();
    _autoRelinkResult = Completer<bool>();
    _autoRelinkUsername = username;
    _autoRelinkPassword = password;
    _autoRelinkStartedAt = DateTime.now();
    _autoRelinkPostClick = false;
    _autoRelinkClicks = 0;
    status = ClassicDataStatus.warming;
    notifyListeners();
    appLog('classicData: starting saved-credential relink');

    final result = _autoRelinkResult!;
    try {
      await controller.loadRequest(
        origin.replace(path: '/sigaa/verTelaLogin.do'),
      );
      return await result.future.timeout(
        _autoRelinkTimeout,
        onTimeout: () {
          _markNeedsRelink('automatic login timed out');
          return false;
        },
      );
    } catch (error) {
      appLog('classicData: automatic relink failed (${error.runtimeType})');
      _markNeedsRelink('automatic login request failed');
      return false;
    } finally {
      _autoRelinkPoll?.cancel();
      _autoRelinkPoll = null;
      _autoRelinkResult = null;
      _autoRelinkUsername = null;
      _autoRelinkPassword = null;
      _autoRelinkStartedAt = null;
      _autoRelinkPostClick = false;
      _autoRelinkClicks = 0;
    }
  }

  /// Best-effort profile photo read after an automatic re-authentication.
  Future<String?> readClassicPhotoUrl() async {
    final controller = _controller;
    if (controller == null || !ready) return null;
    try {
      final photo = decodeJsString(
        await controller.runJavaScriptReturningResult(photoUrlJs),
      );
      return photo.isEmpty ? null : photo;
    } catch (_) {
      return null;
    }
  }

  /// Drops the platform view on host unmount without clearing the WebView's
  /// cookies. Logout uses [clearSession] instead.
  void detach() {
    _warmTimer?.cancel();
    _autoRelinkPoll?.cancel();
    _autoRelinkPoll = null;
    if (_autoRelinkResult case final result? when !result.isCompleted) {
      result.complete(false);
    }
    _autoRelinkResult = null;
    _autoRelinkUsername = null;
    _autoRelinkPassword = null;
    _controller = null;
    _cache.clear();
    status = ClassicDataStatus.idle;
    if (!_attached.isCompleted) _attached.complete();
    _attached = Completer<void>();
    _warmed = Completer<void>();
    notifyListeners();
  }

  /// Clears the classic-site WebView session before dropping it on logout.
  Future<void> clearSession() async {
    try {
      await WebViewCookieManager().clearCookies();
    } catch (error) {
      // Cookie cleanup must not prevent the app from completing logout.
      appLog('classicData: cookie cleanup failed (${error.runtimeType})');
    } finally {
      detach();
    }
  }

  /// Re-warms after a (re)link. No-op until the host attached a WebView —
  /// a fresh attach warms by itself.
  void rewarm() {
    _cache.clear();
    final controller = _controller;
    if (controller == null) return;
    status = ClassicDataStatus.warming;
    _warmed = Completer<void>();
    notifyListeners();
    unawaited(controller.loadRequest(origin.replace(path: portalPath)));
    _warmTimer?.cancel();
    _warmTimer = Timer(_warmTimeout, _onWarmTimeout);
  }

  // ----------------------------------------------------------------- requests

  @override
  Future<String> get(String path) async {
    final cached = _cache[path];
    final now = DateTime.now();
    if (cached != null && now.difference(cached.at) < _ttl) {
      appLog(
        'classicData: GET ${redactLogPath(path)} cache hit '
        '(${cached.html.length} chars)',
      );
      return cached.html;
    }

    final safePath = redactLogPath(path);
    appLog('classicData: GET $safePath cache miss');
    final html = await _request(
      'fetch(${jsonEncode(path)}, {credentials: "include"})'
      '.then(function(r){ return r.text(); })',
      label: 'GET $safePath',
    );
    _cache[path] = _Entry(html, DateTime.now());
    return html;
  }

  @override
  Future<String> post(Uri action, Map<String, String> fields) =>
      postFields(action, fields.entries.toList(growable: false));

  @override
  Future<String> postFields(
    Uri action,
    List<MapEntry<String, String>> fields,
  ) async {
    // POSTs are navigations, not views: never cached (each JSF POST returns
    // the next state of the flow). Pairs (not a map) so repeated checkbox
    // names survive.
    final pairs = [
      for (final field in fields) [field.key, field.value],
    ];
    return _request(
      'fetch(${jsonEncode(action.toString())}, {method: "POST",'
      ' credentials: "include",'
      ' headers: {"Content-Type": "application/x-www-form-urlencoded"},'
      ' body: new URLSearchParams(${jsonEncode(pairs)}).toString()})'
      '.then(function(r){ return r.text(); })',
      label: 'POST ${redactLogPath(action.path)}',
    );
  }

  @override
  Future<Uint8List> postBytes(Uri action, Map<String, String> fields) async {
    return _requestBytes(
      'fetch(${jsonEncode(action.toString())}, {method: "POST",'
      ' credentials: "include",'
      ' headers: {"Content-Type": "application/x-www-form-urlencoded"},'
      ' body: new URLSearchParams(${jsonEncode(fields)}).toString()})',
      label: 'POST_BYTES ${redactLogPath(action.path)}',
    );
  }

  @override
  Future<String> postMultipart(
    Uri action,
    Map<String, String> fields, {
    required String fileField,
    required String fileName,
    required Uint8List fileBytes,
  }) async {
    if (action.origin != origin.origin) {
      throw const ClassicException('cross-origin task submission blocked');
    }
    final encoded = base64.encode(fileBytes);
    final request =
        '(function(){'
        'var data = new FormData();'
        'var fields = ${jsonEncode(fields)};'
        'Object.keys(fields).forEach(function(k){data.append(k, fields[k]);});'
        'var raw = atob(${jsonEncode(encoded)});'
        'var bytes = new Uint8Array(raw.length);'
        'for (var i = 0; i < raw.length; i++) bytes[i] = raw.charCodeAt(i);'
        'data.append(${jsonEncode(fileField)}, new Blob([bytes]), ${jsonEncode(fileName)});'
        'return fetch(${jsonEncode(action.toString())}, '
        '{method:"POST", credentials:"include", body:data})'
        '.then(function(r){return r.text();});'
        '})()';
    return _request(
      request,
      label: 'POST_MULTIPART ${redactLogPath(action.path)}',
    );
  }

  @override
  Future<Uint8List> getBytes(Uri url) async {
    if (url.origin != origin.origin) {
      throw const ClassicException('cross-origin file download blocked');
    }
    return _requestBytes(
      'fetch(${jsonEncode(url.toString())}, {credentials: "include"})',
      label: 'GET_BYTES ${redactLogPath(url.path)}',
    );
  }

  /// Serializes every in-page request. They share the WebView's `__sigR` result
  /// slot and SIGAA's JSF ViewState; overlapping fetches can return another
  /// request's body or advance the server-side class state unexpectedly.
  Future<T> _serializeRequests<T>(Future<T> Function() request) async {
    final previous = _requestsBusy;
    final gate = Completer<void>();
    _requestsBusy = gate.future;
    try {
      await previous;
      return await request();
    } finally {
      gate.complete();
    }
  }

  /// Runs one in-page fetch, polling the stashed result (Android's
  /// `evaluateJavascript` doesn't await Promises).
  Future<String> _request(String expr, {required String label}) =>
      _serializeRequests(() => _requestUnlocked(expr, label: label));

  Future<String> _requestUnlocked(String expr, {required String label}) async {
    final stopwatch = Stopwatch()..start();
    appLog(
      'classicData: $label waiting; controller=${status.name}, '
      'page=${_lastPagePath ?? '(none)'}',
    );
    try {
      await _ensureReady();
    } catch (error) {
      appLog(
        'classicData: $label readiness failed after '
        '${stopwatch.elapsedMilliseconds}ms (${error.runtimeType})',
      );
      rethrow;
    }
    final controller = _controller!;
    try {
      await controller.runJavaScript(
        '(function(){'
        'window.__sigR = null; window.__sigE = null;'
        '($expr)'
        '.then(function(t){ window.__sigR = t; })'
        '.catch(function(e){ window.__sigE = String(e); });'
        'return true;'
        '})()',
      );
      final result = await _signal(
        _htmlPollJs,
        DateTime.now().add(_requestTimeout),
      );
      if (result.startsWith('@@ERR@')) {
        final error = ClassicException(result.substring('@@ERR@'.length));
        appLog(
          'classicData: $label JavaScript fetch failed (${error.runtimeType})',
        );
        throw error;
      }
      if (_containsExpiredSessionMarker(result)) {
        _markNeedsRelink('login page returned for $label');
      }
      appLog(
        'classicData: $label completed in ${stopwatch.elapsedMilliseconds}ms '
        '(${result.length} chars)',
      );
      return result;
    } catch (error) {
      appLog(
        'classicData: $label failed in ${stopwatch.elapsedMilliseconds}ms '
        '(${error.runtimeType})',
      );
      rethrow;
    }
  }

  /// Reads a fetch response back as bytes: the page converts it to base64
  /// once, then Dart collects slices so a whole file needn't fit in one
  /// `evaluateJavascript` call.
  Future<Uint8List> _requestBytes(
    String fetchRequest, {
    required String label,
  }) => _serializeRequests(
    () => _requestBytesUnlocked(fetchRequest, label: label),
  );

  Future<Uint8List> _requestBytesUnlocked(
    String fetchRequest, {
    required String label,
  }) async {
    await _ensureReady();
    final controller = _controller!;
    await controller.runJavaScript(
      '(function(){'
      'window.__sigBR = null; window.__sigBE = null; window.__sigBO = null;'
      '$fetchRequest'
      '.then(function(r){ return r.arrayBuffer(); })'
      '.then(function(buf){'
      ' var b = new Uint8Array(buf); var s = "";'
      ' for (var i = 0; i < b.length; i += 32768)'
      '  s += String.fromCharCode.apply(null, b.subarray(i, i + 32768));'
      ' window.__sigBR = btoa(s);'
      '})'
      '.catch(function(e){ window.__sigBE = String(e); });'
      'return true;'
      '})()',
    );

    const pollJs =
        '(function(){'
        ' if (window.__sigBE) return "@@ERR@" + window.__sigBE;'
        ' if (window.__sigBR === null || window.__sigBR === undefined)'
        '  return "@@WAIT@";'
        ' if (window.__sigBO === null || window.__sigBO === undefined)'
        '  window.__sigBO = 0;'
        ' var off = window.__sigBO;'
        ' var end = Math.min(off + $_chunkChars, window.__sigBR.length);'
        ' window.__sigBO = end;'
        ' var tag = end >= window.__sigBR.length ? "@@END@" : "@@CHN@";'
        ' return tag + "|" + window.__sigBR.length + "|"'
        '  + window.__sigBR.slice(off, end);'
        '})()';

    final buffer = StringBuffer();
    var total = -1;
    final deadline = DateTime.now().add(_downloadTimeout);
    while (true) {
      final result = await _signal(pollJs, deadline);
      if (result.startsWith('@@ERR@')) {
        throw ClassicException(result.substring('@@ERR@'.length));
      }
      final sep1 = result.indexOf('|');
      final sep2 = sep1 < 0 ? -1 : result.indexOf('|', sep1 + 1);
      final length = sep2 < 0
          ? -1
          : int.tryParse(result.substring(sep1 + 1, sep2)) ?? -1;
      if (sep1 < 0 || sep2 < 0 || length < 0) {
        throw const ClassicException('download response is invalid');
      }
      total = length;
      buffer.write(result.substring(sep2 + 1));
      if (result.startsWith('@@END@')) break;
    }
    if (buffer.length != total) {
      throw ClassicException('download incompleto ($total/${buffer.length})');
    }
    final bytes = base64.decode(buffer.toString());
    final head = utf8.decode(
      bytes.length > 64 * 1024 ? bytes.sublist(0, 64 * 1024) : bytes,
      allowMalformed: true,
    );
    if (_containsExpiredSessionMarker(head)) {
      _markNeedsRelink('login page returned for attachment download');
    }
    return bytes;
  }

  /// Polls [pollJs] (150 ms apart) until it yields something other than
  /// `@@WAIT@`; one shared deadline covers the whole transfer.
  Future<String> _signal(String pollJs, DateTime deadline) async {
    while (DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 150));
      final controller = _controller;
      if (controller == null) {
        throw const ClassicException('WebView desanexada');
      }
      final result = decodeJsString(
        await controller.runJavaScriptReturningResult(pollJs),
      );
      if (!result.startsWith('@@WAIT@')) return result;
    }
    throw const ClassicTimeoutException();
  }

  Future<void> _ensureReady() async {
    if (status == ClassicDataStatus.needsRelink) {
      throw const ClassicNeedsRelinkException();
    }
    if (_controller == null) {
      try {
        await _attached.future.timeout(_attachTimeout);
      } on TimeoutException {
        throw const ClassicTimeoutException();
      }
    }
    if (status == ClassicDataStatus.needsRelink) {
      throw const ClassicNeedsRelinkException();
    }
    if (!ready) {
      try {
        await _warmed.future.timeout(_warmTimeout);
      } on TimeoutException {
        throw const ClassicTimeoutException();
      }
    }
    if (status == ClassicDataStatus.needsRelink) {
      throw const ClassicNeedsRelinkException();
    }
  }

  // ------------------------------------------------------------------- warm

  void _onPageFinished(String url) {
    final path = _safePath(url);
    _lastPagePath = path;
    appLog('classicData: page finished path=$path');
    if (isClassicPortalUrl(url)) {
      _warmTimer?.cancel();
      status = ClassicDataStatus.ready;
      if (!_warmed.isCompleted) _warmed.complete();
      appLog('classicData: portal ready (path=${_safePath(url)})');
      notifyListeners();
      final relinkResult = _autoRelinkResult;
      if (relinkResult != null && !relinkResult.isCompleted) {
        appLog('classicData: saved-credential relink reached the portal');
        relinkResult.complete(true);
      }
    } else if (isClassicLoginUrl(url) || url.contains('expirada')) {
      if (_autoRelinkResult != null) {
        appLog('classicData: preparing saved credentials on login page');
        _autoRelinkPostClick = false;
        unawaited(_fillAndPollAutoRelinkForm());
      } else {
        _markNeedsRelink('redirected to ${_safePath(url)}');
      }
    }
    // Any other URL (Radware interstitial) keeps waiting: it redirects here.
  }

  void _onPageStarted(String url) {
    final path = _safePath(url);
    _lastPagePath = path;
    appLog('classicData: page started path=$path');
  }

  String _safePath(String url) =>
      redactLogPath(Uri.tryParse(url)?.path ?? '(unknown path)');

  void _onWarmTimeout() {
    if (status == ClassicDataStatus.warming) {
      appLog(
        'classicData: warm-up timed out after $_warmTimeout '
        '(lastPath=${_lastPagePath ?? '(none)'})',
      );
      _markNeedsRelink('portal did not respond within $_warmTimeout');
    }
  }

  Future<void> _fillAndPollAutoRelinkForm() async {
    final controller = _controller;
    final username = _autoRelinkUsername;
    final password = _autoRelinkPassword;
    if (controller == null || username == null || password == null) return;
    try {
      await controller.runJavaScript(fillCredentialsJs(username, password));
    } catch (_) {
      // A navigation race is harmless; the next login page finish retries.
      return;
    }
    _autoRelinkPoll ??= Timer.periodic(_autoRelinkPollInterval, (_) {
      unawaited(_tickAutoRelink());
    });
  }

  Future<void> _tickAutoRelink() async {
    if (_autoRelinkResult == null ||
        status == ClassicDataStatus.ready ||
        _autoRelinkStartedAt == null) {
      return;
    }
    if (DateTime.now().difference(_autoRelinkStartedAt!) > _autoRelinkTimeout) {
      _markNeedsRelink('automatic login timed out');
      return;
    }
    final controller = _controller;
    if (controller == null) return;
    try {
      final ready = decodeJsBool(
        await controller.runJavaScriptReturningResult(submitReadyJs),
      );
      if (ready && !_autoRelinkPostClick && _autoRelinkClicks < 3) {
        _autoRelinkPostClick = true;
        _autoRelinkClicks++;
        appLog(
          'classicData: submitting the ready login form (attempt $_autoRelinkClicks)',
        );
        await controller.runJavaScript(clickSubmitJs);
      }
    } catch (_) {
      // The next timer tick retries after navigation settles.
    }
  }

  void _markNeedsRelink(String why) {
    if (status == ClassicDataStatus.needsRelink) {
      final result = _autoRelinkResult;
      if (result != null && !result.isCompleted) result.complete(false);
      return;
    }
    appLog('classicData: relink required ($why)');
    status = ClassicDataStatus.needsRelink;
    if (!_warmed.isCompleted) _warmed.complete();
    final result = _autoRelinkResult;
    if (result != null && !result.isCompleted) result.complete(false);
    notifyListeners();
  }

  bool _containsExpiredSessionMarker(String html) =>
      html.contains('expirada.jsp') || html.contains('user.login');
}

class _Entry {
  _Entry(this.html, this.at);

  final String html;
  final DateTime at;
}

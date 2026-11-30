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
    implements ClassicHtmlSource, ClassicSessionHost {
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

  /// Platform calls are bounded independently of the whole-request deadline:
  /// a hung `evaluateJavascript` must not strand the transport serializer.
  static const Duration _platformCallTimeout = Duration(seconds: 15);
  static const Duration _pollTimeout = Duration(seconds: 10);

  /// Base64 characters pulled per poll (multiple of 4 so chunks re-join
  /// cleanly); keeps each `evaluateJavascript` round-trip small even for
  /// multi-megabyte attachments.
  static const int _chunkChars = 512 * 1000;

  /// Each request owns a unique result slot. A late response from a timed-out
  /// fetch can therefore never be read as the result of a later operation.
  String _nextRequestKey() => '__sigReq${++_requestSequence}';

  String _htmlStartJs(String expr, String key) =>
      '(function(){'
      'window.__sigRequests = window.__sigRequests || {};'
      'var key = ${jsonEncode(key)};'
      'window.__sigRequests[key] = {r:null,e:null};'
      '($expr)'
      '.then(function(t){var s=window.__sigRequests[key]; if(s) s.r=t;})'
      '.catch(function(e){var s=window.__sigRequests[key]; if(s) s.e=String(e);});'
      'return true;})()';

  String _htmlPollJs(String key) =>
      '(function(){'
      'var key = ${jsonEncode(key)};'
      'var s = window.__sigRequests && window.__sigRequests[key];'
      'if(!s) return "@@ERR@result slot missing";'
      'if(s.e){var e=s.e; delete window.__sigRequests[key]; return "@@ERR@"+e;}'
      'if(s.r === null || s.r === undefined) return "@@WAIT@";'
      'var r=s.r; delete window.__sigRequests[key]; return r;})()';

  String _bytesStartJs(String fetchRequest, String key) =>
      '(function(){'
      'window.__sigByteRequests = window.__sigByteRequests || {};'
      'var key = ${jsonEncode(key)};'
      'window.__sigByteRequests[key] = {r:null,e:null,off:0};'
      '$fetchRequest'
      '.then(function(r){ return r.arrayBuffer(); })'
      '.then(function(buf){'
      ' var b = new Uint8Array(buf); var s = "";'
      ' for (var i = 0; i < b.length; i += 32768)'
      '  s += String.fromCharCode.apply(null, b.subarray(i, i + 32768));'
      ' var slot = window.__sigByteRequests[key]; if(slot) slot.r = btoa(s);'
      '})'
      '.catch(function(e){var s=window.__sigByteRequests[key]; if(s) s.e=String(e);});'
      'return true;})()';

  String _bytesPollJs(String key) =>
      '(function(){'
      'var key = ${jsonEncode(key)};'
      'var s = window.__sigByteRequests && window.__sigByteRequests[key];'
      'if(!s) return "@@ERR@result slot missing";'
      'if(s.e){var e=s.e; delete window.__sigByteRequests[key]; return "@@ERR@"+e;}'
      'if(s.r === null || s.r === undefined) return "@@WAIT@";'
      'var off = s.off;'
      'var end = Math.min(off + $_chunkChars, s.r.length);'
      's.off = end;'
      'var tag = end >= s.r.length ? "@@END@" : "@@CHN@";'
      'var chunk = s.r.slice(off, end);'
      'if(tag === "@@END@") delete window.__sigByteRequests[key];'
      'return tag + "|" + s.r.length + "|" + chunk;})()';

  final Uri origin;

  /// Shared by every `ClassicApi` built from this controller. Individual
  /// fetches are serialized below by [_serializeRequests]; this queue
  /// serializes complete stateful workflows on top of that.
  @override
  final ClassicSessionCoordinator sessionCoordinator =
      ClassicSessionCoordinator();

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
  int _inFlight = 0;
  int _requestSequence = 0;

  /// Set when a request ended without proof that the WebView finished it. The
  /// session must not be reused until a fresh warm/relink reaches the portal.
  bool _sessionInvalid = false;

  WebViewController? get webViewController => _controller;
  bool get attached => _controller != null;
  bool get ready => status == ClassicDataStatus.ready;

  /// Creates and warms the platform view. Idempotent; called by the host
  /// widget while the app is linked.
  Future<void> ensureAttached() => sessionCoordinator.run(
    'classic attach',
    (_) => _ensureAttached(),
    priority: ClassicOperationPriority.high,
  );

  Future<void> _ensureAttached() async {
    if (_controller != null) return;
    final controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setBackgroundColor(const Color(0x00000000));
    // A platform view can finish navigating after it was detached. Ignore
    // those callbacks so they cannot change the state of a replacement view.
    controller.setNavigationDelegate(
      NavigationDelegate(
        onPageStarted: (url) {
          if (identical(_controller, controller)) _onPageStarted(url);
        },
        onPageFinished: (url) {
          if (identical(_controller, controller)) _onPageFinished(url);
        },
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
          if (!identical(_controller, controller)) return;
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
    // The host can unmount (and detach) while a platform call is pending. A
    // late attach must not revive timers or invalidation after logout.
    if (!identical(_controller, controller)) return;
    try {
      await controller
          .loadRequest(origin.replace(path: portalPath))
          .timeout(_platformCallTimeout);
    } on TimeoutException {
      if (identical(_controller, controller)) {
        _markNeedsRelink('portal attach navigation timed out');
      }
      return;
    }
    if (!identical(_controller, controller)) return;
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
  }) => sessionCoordinator.run(
    'classic relink',
    (_) => _relinkWithCredentials(username: username, password: password),
    priority: ClassicOperationPriority.high,
  );

  Future<bool> _relinkWithCredentials({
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
      await controller
          .loadRequest(origin.replace(path: '/sigaa/verTelaLogin.do'))
          .timeout(_platformCallTimeout);
      return await result.future.timeout(
        _autoRelinkTimeout,
        onTimeout: () {
          _markNeedsRelink('automatic login timed out');
          return false;
        },
      );
    } catch (error) {
      appLog('classicData: automatic relink failed (${error.runtimeType})');
      // A detach during navigation already tore down this view; do not raise
      // a relink prompt for a session that was deliberately discarded.
      if (identical(_controller, controller)) {
        _markNeedsRelink('automatic login request failed');
      }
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
    // Dropping the platform view does not stop an in-page fetch already sent
    // to SIGAA. Treat the server-side session as untrusted until a new view is
    // warmed, and cancel work that has not acquired the lease yet.
    // Dropping the platform view ends this SIGAA session even when no request
    // is in flight. Always drop deferred work (it must not run against the
    // next login) and bump the cache generation.
    sessionCoordinator.invalidateSession();
    // A workflow can hold a lease while it is between requests (`_inFlight`
    // is zero then). Without invalidating that case it would wait forever for
    // a re-attach that cannot be scheduled behind its own lease.
    if (_inFlight > 0 || sessionCoordinator.isBusy) {
      _sessionInvalid = true;
    }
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
    unawaited(
      sessionCoordinator.run(
        'classic re-warm',
        (_) async {
          final current = _controller;
          if (current == null || !identical(current, controller)) return;
          try {
            await current
                .loadRequest(origin.replace(path: portalPath))
                .timeout(_platformCallTimeout);
          } on TimeoutException {
            if (identical(_controller, current)) {
              _markNeedsRelink('portal re-warm navigation timed out');
            }
            return;
          }
          if (!identical(_controller, current)) return;
          _warmTimer?.cancel();
          _warmTimer = Timer(_warmTimeout, _onWarmTimeout);
        },
        // A re-warm navigates the shared WebView. It must not jump ahead of
        // an active quiz/delivery context, so it is ordinary user work rather
        // than a high-priority quiz action.
        priority: ClassicOperationPriority.normal,
      ),
    );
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
    final html = await _request(
      'fetch(${jsonEncode(action.toString())}, {method: "POST",'
      ' credentials: "include",'
      ' headers: {"Content-Type": "application/x-www-form-urlencoded"},'
      ' body: new URLSearchParams(${jsonEncode(pairs)}).toString()})'
      '.then(function(r){ return r.text(); })',
      label: 'POST ${redactLogPath(action.path)}',
    );
    // A POST advances JSF/session state; cached GETs from before it may no
    // longer describe the current portal or class list.
    _cache.clear();
    return html;
  }

  @override
  Future<Uint8List> postBytes(Uri action, Map<String, String> fields) async {
    final bytes = await _requestBytes(
      'fetch(${jsonEncode(action.toString())}, {method: "POST",'
      ' credentials: "include",'
      ' headers: {"Content-Type": "application/x-www-form-urlencoded"},'
      ' body: new URLSearchParams(${jsonEncode(fields)}).toString()})',
      label: 'POST_BYTES ${redactLogPath(action.path)}',
    );
    _cache.clear();
    return bytes;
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
    final html = await _request(
      request,
      label: 'POST_MULTIPART ${redactLogPath(action.path)}',
    );
    _cache.clear();
    return html;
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
      _inFlight++;
      return await request();
    } finally {
      if (_inFlight > 0) _inFlight--;
      // The gate closes only after the body Future settles. On timeout that
      // means the session is invalidated first, so the next request cannot
      // accidentally inherit a late response.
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
    final key = _nextRequestKey();
    try {
      await _runJs(controller, _htmlStartJs(expr, key), label);
      final result = await _signal(
        _htmlPollJs(key),
        DateTime.now().add(_requestTimeout),
        label,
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

  /// Bounds the platform call that starts an in-page fetch. A timeout here
  /// invalidates the session because JS may still be executing.
  Future<void> _runJs(
    WebViewController controller,
    String js,
    String label,
  ) async {
    try {
      await controller.runJavaScript(js).timeout(_platformCallTimeout);
    } on TimeoutException {
      _markNeedsRelink('$label JavaScript start timed out');
      throw const ClassicTimeoutException();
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
    final key = _nextRequestKey();
    await _runJs(controller, _bytesStartJs(fetchRequest, key), label);

    final pollJs = _bytesPollJs(key);
    final buffer = StringBuffer();
    var total = -1;
    final deadline = DateTime.now().add(_downloadTimeout);
    while (true) {
      final result = await _signal(pollJs, deadline, label);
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
  /// `@@WAIT@`; one shared deadline covers the whole transfer. Each platform
  /// poll is bounded too, and a timeout invalidates the session rather than
  /// letting a late response be mistaken for a later operation's result.
  Future<String> _signal(
    String pollJs,
    DateTime deadline,
    String label,
  ) async {
    while (DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 150));
      final controller = _controller;
      if (controller == null) {
        throw const ClassicException('WebView desanexada');
      }
      late final String result;
      try {
        result = decodeJsString(
          await controller
              .runJavaScriptReturningResult(pollJs)
              .timeout(_pollTimeout),
        );
      } on TimeoutException {
        _markNeedsRelink('$label JavaScript poll timed out');
        throw const ClassicTimeoutException();
      }
      if (!result.startsWith('@@WAIT@')) return result;
    }
    _markNeedsRelink('$label exceeded its response deadline');
    throw const ClassicTimeoutException();
  }

  Future<void> _ensureReady() async {
    if (_sessionInvalid || status == ClassicDataStatus.needsRelink) {
      throw const ClassicNeedsRelinkException();
    }
    if (_controller == null) {
      try {
        await _attached.future.timeout(_attachTimeout);
      } on TimeoutException {
        throw const ClassicTimeoutException();
      }
    }
    if (_sessionInvalid || status == ClassicDataStatus.needsRelink) {
      throw const ClassicNeedsRelinkException();
    }
    if (!ready) {
      try {
        await _warmed.future.timeout(_warmTimeout);
      } on TimeoutException {
        throw const ClassicTimeoutException();
      }
    }
    if (_sessionInvalid || status == ClassicDataStatus.needsRelink) {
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
      // A fresh portal navigation supersedes any earlier timed-out request.
      _sessionInvalid = false;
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
    // A dead/unknown session must not serve cached HTML or let queued jobs
    // navigate it. `needsRelink` is the single invalidation signal shared with
    // AppState and the hidden host.
    _sessionInvalid = true;
    _cache.clear();
    sessionCoordinator.invalidateSession();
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

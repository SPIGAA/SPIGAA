/// The hidden WebView session that fetches SIGAA pages.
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
import 'classic_session_recovery.dart';

/// Lifecycle of the SIGAA session WebView.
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
  /// Creates the controller.
  ///
  /// [clearCookies] replaces the platform cookie cleanup. It exists so a
  /// test can observe that the portal session was dropped without a WebView;
  /// production uses the platform implementation.
  ClassicDataController({Uri? origin, Future<void> Function()? clearCookies})
    : origin = origin ?? _defaultOrigin,
      _clearCookies = clearCookies ?? _clearPlatformCookies;

  /// Drops the cookies the platform holds for the WebView.
  ///
  /// The cleanup never throws: a session that survives is a lesser problem
  /// than a failed logout or account switch.
  final Future<void> Function() _clearCookies;

  /// The real platform cleanup.
  static Future<void> _clearPlatformCookies() async {
    await WebViewCookieManager().clearCookies();
  }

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
  Completer<ClassicRelinkOutcome>? _autoRelinkResult;
  String? _autoRelinkUsername;
  String? _autoRelinkPassword;
  DateTime? _autoRelinkStartedAt;
  bool _autoRelinkPostClick = false;
  int _autoRelinkClicks = 0;

  /// Whether a relink flow is in progress (set during relinkWithCredentials,
  /// cleared when the relink completes or is cancelled). While true,
  /// _onPageFinished does NOT publish [ClassicDataStatus.ready] — it waits
  /// for the validation probe to succeed via [confirmSessionReady].
  bool _inRelinkFlow = false;
  bool _portalSessionTrusted = true;
  final _cache = <String, _Entry>{};
  Future<void> _requestsBusy = Future<void>.value();

  /// Returns a fresh, non-JSF cached response for [path], or null if the entry
  /// is expired, contains JSF ViewState, or is missing. Evicts JSF and
  /// expired entries on access. For testing use only.
  @visibleForTesting
  String? cachedResponseFor(String path, DateTime now) {
    final entry = _cache[path];
    if (entry == null) return null;
    if (now.difference(entry.at) >= _ttl) {
      _cache.remove(path);
      return null;
    }
    if (containsJsfViewState(entry.html)) {
      _cache.remove(path);
      appLog(
        'classicData: GET ${redactLogPath(path)} evicted JSF ViewState entry',
      );
      return null;
    }
    appLog(
      'classicData: GET ${redactLogPath(path)} cache hit '
      '(${entry.html.length} chars)',
    );
    return entry.html;
  }

  /// Seeds the cache with a synthetic entry at a specific timestamp.
  /// For testing use only.
  @visibleForTesting
  void seedCacheForTest(String path, String html, DateTime at) {
    _cache[path] = _Entry(html, at);
  }

  /// Whether the cache holds any entry for [path] (regardless of freshness or
  /// JSF content). For testing use only.
  @visibleForTesting
  bool hasCachedEntry(String path) => _cache.containsKey(path);

  /// Whether [html] is eligible for caching: it must NOT contain JSF ViewState.
  static bool isCacheableHtml(String html) => !containsJsfViewState(html);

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
  /// away from the user's current app screen.
  ///
  /// Returns a [ClassicRelinkOutcome] classifying the result:
  /// - [ClassicRelinkOutcome.success]: portal reached (session still needs
  ///   validation via [validateSession] before the controller publishes `ready`)
  /// - [ClassicRelinkOutcome.credentialsRejected]: login form returned after
  ///   submit (stored password refused)
  /// - [ClassicRelinkOutcome.humanVerificationRequired]: Turnstile token never
  ///   arrived (submit button stayed disabled)
  /// - [ClassicRelinkOutcome.timedOut]: relink flow timed out
  /// - [ClassicRelinkOutcome.failed]: any other error
  ///
  /// During the relink the controller stays in [ClassicDataStatus.warming]
  /// and does NOT publish [ClassicDataStatus.ready] when the portal URL is
  /// reached. The caller must call [validateSession] and then
  /// [confirmSessionReady] to complete the transition.
  Future<ClassicRelinkOutcome> relinkWithCredentials({
    required String username,
    required String password,
  }) async {
    final controller = _controller;
    if (controller == null || _autoRelinkResult != null) {
      return ClassicRelinkOutcome.failed;
    }

    _cache.clear();
    _warmTimer?.cancel();
    _warmed = Completer<void>();
    _autoRelinkResult = Completer<ClassicRelinkOutcome>();
    _autoRelinkUsername = username;
    _autoRelinkPassword = password;
    _autoRelinkStartedAt = DateTime.now();
    _autoRelinkPostClick = false;
    _autoRelinkClicks = 0;
    _inRelinkFlow = true;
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
          // Complete the completer directly with timedOut to avoid
          // racing with _markNeedsRelink.
          if (!result.isCompleted) {
            result.complete(ClassicRelinkOutcome.timedOut);
          }
          _markNeedsRelink('automatic login timed out');
          return ClassicRelinkOutcome.timedOut;
        },
      );
    } catch (error) {
      appLog('classicData: automatic relink failed (${error.runtimeType})');
      _markNeedsRelink('automatic login request failed');
      return ClassicRelinkOutcome.failed;
    } finally {
      _autoRelinkPoll?.cancel();
      _autoRelinkPoll = null;
      _autoRelinkResult = null;
      _autoRelinkUsername = null;
      _autoRelinkPassword = null;
      _autoRelinkStartedAt = null;
      _autoRelinkPostClick = false;
      _autoRelinkClicks = 0;
      _inRelinkFlow = false;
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

  /// Validates that the current WebView session is authenticated.
  ///
  /// Performs one authenticated in-page fetch of the portal page **without**
  /// waiting for the readiness gate (this method *is* the probe that decides
  /// readiness). Returns `true` if the response is an authenticated portal
  /// page (not the login page, not `expirada.jsp`, not a captcha wall).
  ///
  /// This method bypasses [_ensureReady] intentionally — it must work even
  /// when the controller is still in [ClassicDataStatus.warming] during a
  /// relink flow.
  ///
  /// The probe runs through the request serialization to avoid clobbering
  /// concurrent requests' shared result slot (`window.__sigR`).
  Future<bool> validateSession() async {
    final controller = _controller;
    if (controller == null) return false;
    try {
      // Fetch the portal page directly with credentials; do not wait for
      // the warm-up completer. This is the validation probe.
      final html = await _requestWithoutReady(
        'fetch(${jsonEncode(portalPath)}, {credentials: "include"})'
        '.then(function(r){ return r.text(); })',
        label: 'GET /portais/discente/discente.jsf (validation)',
      );
      // Authenticated portal page should NOT contain the login form markers.
      final isLoginPage =
          html.contains('user.login') ||
          html.contains('verTelaLogin.do') ||
          html.contains('expirada.jsp') ||
          html.contains('cf-turnstile');
      appLog('classicData: validation probe loginPage=$isLoginPage');
      if (isLoginPage) {
        // Validation failed — session is not authenticated. Move controller
        // out of warming so it doesn't get stuck waiting for _warmed.
        _markNeedsRelink('validation probe returned login page');
      }
      return !isLoginPage;
    } catch (error) {
      appLog('classicData: validation probe failed (${error.runtimeType})');
      // On error, also mark needs relink to avoid staying stuck in warming.
      _markNeedsRelink('validation probe error');
      return false;
    }
  }

  /// Confirms the session is ready after a successful validation.
  ///
  /// Publishes [ClassicDataStatus.ready], completes the warm-up completer,
  /// and notifies listeners. Only called after [validateSession] returns
  /// `true` during a relink flow, or when the initial warm-up reaches the
  /// portal naturally.
  void confirmSessionReady() {
    if (status == ClassicDataStatus.ready) return;
    _warmTimer?.cancel();
    status = ClassicDataStatus.ready;
    if (!_warmed.isCompleted) _warmed.complete();
    appLog('classicData: session confirmed ready');
    notifyListeners();
  }

  /// Drops the platform view on host unmount without clearing the WebView's
  /// cookies. Logout uses [clearSession] instead.
  ///
  /// Cancels any in-flight relink and ensures the controller never stays
  /// stuck in [ClassicDataStatus.warming].
  void detach() {
    _warmTimer?.cancel();
    _autoRelinkPoll?.cancel();
    _autoRelinkPoll = null;
    if (_autoRelinkResult case final result? when !result.isCompleted) {
      result.complete(ClassicRelinkOutcome.failed);
    }
    _autoRelinkResult = null;
    _autoRelinkUsername = null;
    _autoRelinkPassword = null;
    _inRelinkFlow = false;
    _controller = null;
    _cache.clear();
    status = ClassicDataStatus.idle;
    if (!_attached.isCompleted) _attached.complete();
    _attached = Completer<void>();
    _warmed = Completer<void>();
    notifyListeners();
  }

  /// Clears the SIGAA WebView session before dropping it on logout.
  ///
  /// Cancels any in-flight relink and ensures the controller never stays
  /// stuck in [ClassicDataStatus.warming].
  Future<void> clearSession() async {
    _cache.clear();
    _portalSessionTrusted = false;
    await _dropCookies();
    detach();
  }

  /// Drops the portal cookies without detaching the transport.
  ///
  /// The portal does not expose the principal it is serving, so the app
  /// cannot tell whose session it holds. The only fail-closed action is to
  /// drop the session itself: a later link then starts from a clean portal
  /// instead of silently reusing the cookies of a previous account.
  ///
  /// The transport stays attached, so a drop does not tear down a WebView
  /// that is about to be used again.
  Future<bool> clearPortalCookies() async {
    _cache.clear();
    _portalSessionTrusted = false;
    status = ClassicDataStatus.needsRelink;
    notifyListeners();
    final cleared = await _dropCookies();
    if (!cleared) return false;
    // Clearing cookies establishes a clean anonymous session. Portal access
    // remains gated until the user explicitly completes a relink.
    return true;
  }

  /// Marks the portal session trusted after an explicit user relink.
  void confirmExplicitRelink() {
    _cache.clear();
    _portalSessionTrusted = true;
  }

  /// Whether portal requests may use the attached WebView.
  bool get portalSessionTrusted => _portalSessionTrusted;

  /// Runs the cookie cleanup, swallowing its failures.
  ///
  /// A cleanup that fails must never fail the logout or the account switch
  /// that asked for it.
  Future<bool> _dropCookies() async {
    try {
      await _clearCookies();
      return true;
    } catch (error) {
      appLog('classicData: cookie cleanup failed (${error.runtimeType})');
      _portalSessionTrusted = false;
      _cache.clear();
      status = ClassicDataStatus.needsRelink;
      notifyListeners();
      return false;
    }
  }

  /// Issues a call through the real request serialization chain.
  ///
  /// It exists so the transport fence can be tested without a WebView: the
  /// call occupies the same slot the in-page requests use, so
  /// [transportIdle] has to wait for it.
  @visibleForTesting
  Future<void> debugIssueTransportCall(Future<void> Function() body) =>
      _serializeRequests<void>(body);

  /// Waits until every WebView request issued so far has settled.
  ///
  /// Read-only: it never starts, cancels or reorders a request. It observes
  /// the same chain the in-page requests use, so it proves that the last
  /// issued call finished — not merely that the logical operation returned.
  ///
  /// Throws a [TimeoutException] when the transport does not settle within
  /// [timeout]; the caller must then treat the transport as poisoned.
  Future<void> transportIdle({required Duration timeout}) async {
    final deadline = DateTime.now().add(timeout);
    while (true) {
      final busy = _requestsBusy;
      final remaining = deadline.difference(DateTime.now());
      if (remaining <= Duration.zero) {
        throw TimeoutException('Transport did not become idle', timeout);
      }
      await busy.timeout(remaining);
      // A new request issued while we waited would have replaced the tail of
      // the chain; in that case the transport is not idle yet.
      if (identical(_requestsBusy, busy)) return;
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
    if (!_portalSessionTrusted) throw const ClassicNeedsRelinkException();
    final now = DateTime.now();
    final cached = cachedResponseFor(path, now);
    if (cached != null) {
      return cached;
    }

    final safePath = redactLogPath(path);
    appLog('classicData: GET $safePath cache miss');
    final html = await _request(
      'fetch(${jsonEncode(path)}, {credentials: "include"})'
      '.then(function(r){ return r.text(); })',
      label: 'GET $safePath',
    );
    if (isCacheableHtml(html)) {
      _cache[path] = _Entry(html, DateTime.now());
    } else {
      appLog('classicData: GET $safePath not cached (contains JSF ViewState)');
    }
    return html;
  }

  /// Returns true if [html] contains a JSF ViewState hidden input.
  /// Such pages carry server-side view state that must not be cached.
  static bool containsJsfViewState(String html) =>
      html.contains('javax.faces.ViewState');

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

  @override
  void invalidateCache(String path) {
    if (_cache.remove(path) != null) {
      appLog('classicData: invalidated cache for ${redactLogPath(path)}');
    }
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

  /// Runs one in-page fetch without waiting for the readiness gate.
  /// Used by the validation probe during relink.
  Future<String> _requestWithoutReady(String expr, {required String label}) =>
      _serializeRequests(
        () => _requestUnlocked(expr, label: label, requireReady: false),
      );

  Future<String> _requestUnlocked(
    String expr, {
    required String label,
    bool requireReady = true,
  }) async {
    final stopwatch = Stopwatch()..start();
    appLog(
      'classicData: $label waiting; controller=${status.name}, '
      'page=${_lastPagePath ?? '(none)'}',
    );
    try {
      if (requireReady) {
        await _ensureReady();
      }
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
    if (!_portalSessionTrusted) throw const ClassicNeedsRelinkException();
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
      if (!_portalSessionTrusted) {
        _markNeedsRelink('portal session has not been explicitly linked');
        return;
      }
      // During a relink flow, do NOT publish ready yet — wait for
      // validateSession + confirmSessionReady from the recovery orchestrator.
      if (_inRelinkFlow) {
        appLog('classicData: relink reached portal; awaiting validation');
        final relinkResult = _autoRelinkResult;
        if (relinkResult != null && !relinkResult.isCompleted) {
          relinkResult.complete(ClassicRelinkOutcome.success);
        }
      } else {
        // Normal warm-up: publish ready immediately.
        status = ClassicDataStatus.ready;
        if (!_warmed.isCompleted) _warmed.complete();
        appLog('classicData: portal ready (path=${_safePath(url)})');
        notifyListeners();
      }
    } else if (isClassicLoginUrl(url) || url.contains('expirada')) {
      if (_autoRelinkResult != null) {
        // We're in a relink flow and landed back on the login page.
        // Distinguish: credentials rejected (form returned after submit)
        // vs human verification required (submit button still disabled).
        if (_autoRelinkPostClick) {
          // A submit was attempted. Check if the button is disabled
          // (Turnstile token never arrived) → humanVerificationRequired.
          // Otherwise the form came back with an error → credentialsRejected.
          final controller = _controller;
          if (controller != null) {
            unawaited(_checkTurnstileAndCompleteRelink(controller));
          } else {
            _completeRelinkWithOutcome(
              ClassicRelinkOutcome.credentialsRejected,
            );
          }
        } else {
          // First visit to login page in this relink flow — fill and poll.
          appLog('classicData: preparing saved credentials on login page');
          _autoRelinkPostClick = false;
          unawaited(_fillAndPollAutoRelinkForm());
        }
      } else {
        _markNeedsRelink('redirected to ${_safePath(url)}');
      }
    }
    // Any other URL (Radware interstitial) keeps waiting: it redirects here.
  }

  /// Checks the Turnstile submit button state on the login page and
  /// completes the relink with the appropriate outcome.
  Future<void> _checkTurnstileAndCompleteRelink(
    WebViewController controller,
  ) async {
    try {
      final ready = decodeJsBool(
        await controller.runJavaScriptReturningResult(submitReadyJs),
      );
      if (ready) {
        // Button is enabled but we're back on login page → credentials rejected.
        _completeRelinkWithOutcome(ClassicRelinkOutcome.credentialsRejected);
      } else {
        // Button still disabled → Turnstile never gave a token.
        _completeRelinkWithOutcome(
          ClassicRelinkOutcome.humanVerificationRequired,
        );
      }
    } catch (_) {
      // JS error — assume credentials rejected.
      _completeRelinkWithOutcome(ClassicRelinkOutcome.credentialsRejected);
    }
  }

  void _completeRelinkWithOutcome(ClassicRelinkOutcome outcome) {
    final result = _autoRelinkResult;
    if (result != null && !result.isCompleted) {
      appLog('classicData: relink outcome=${outcome.name}');
      result.complete(outcome);
    }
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
      final result = _autoRelinkResult!;
      if (!result.isCompleted) {
        result.complete(ClassicRelinkOutcome.timedOut);
      }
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
      if (result != null && !result.isCompleted) {
        result.complete(ClassicRelinkOutcome.failed);
      }
      return;
    }
    appLog('classicData: relink required ($why)');
    status = ClassicDataStatus.needsRelink;
    if (!_warmed.isCompleted) _warmed.complete();
    final result = _autoRelinkResult;
    if (result != null && !result.isCompleted) {
      result.complete(ClassicRelinkOutcome.failed);
    }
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

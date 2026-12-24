/// Background classic-cache synchronization for Android WorkManager workers.
///
/// The worker builds a headless offscreen WebView ([HeadlessClassicHtmlSource])
/// and runs the same classic-SIGAA parsers/validation and persistent cache as
/// the foreground. Credentials, tokens and HTML never enter `inputData` or the
/// worker result; the only shared state is the existing secure-credential store,
/// SharedPreferences link/session markers, and the account-scoped cache files.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:spigaa/app/l10n.dart';
import 'package:spigaa/core/contracts/classic_source.dart';
import 'package:spigaa/data/cache/academic_cache.dart';
import 'package:spigaa/data/cache/classic_cache_backup_exclusion.dart';
import 'package:spigaa/data/classic/classic.dart';
import 'package:spigaa/data/logging.dart';
import 'package:spigaa/data/session_record_store.dart';
import 'package:spigaa/data/tls_policy.dart';
import 'package:spigaa/integration/classic/classic_cache_notification.dart';
import 'package:spigaa/integration/classic/classic_login_js.dart';
import 'package:spigaa/state/classic_credentials.dart';
import 'package:webview_all/webview_all.dart';

typedef ClassicBackgroundSourceFactory = ClassicHtmlSource Function(
  ClassicCredentials credentials,
  Uri origin,
);

/// Headless same-origin classic SIGAA transport backed by an offscreen WebView
/// session. It reads pages with in-page `fetch(..., {credentials: 'include'})`,
/// matching [ClassicDataController]'s request protocol, and logs in through the
/// real login form (`user.login`/`user.senha` + enabled submit button). It never
/// bypasses or automates around CAPTCHA/Turnstile: if the submit button never
/// becomes enabled, it reports auth-required instead.
class HeadlessClassicHtmlSource implements ClassicHtmlSource {
  HeadlessClassicHtmlSource({required this.credentials, Uri? origin})
    : origin = origin ?? defaultOrigin,
      _requireFreshLogin = false;

  HeadlessClassicHtmlSource._freshLogin({required this.credentials, required this.origin})
    : _requireFreshLogin = true;

  /// Proves ownership by signing in through the real form in the shared store.
  /// An existing portal session is never proof of the supplied account.
  static Future<bool> verifyFreshLogin(ClassicCredentials credentials, Uri origin) async {
    if (WebViewPlatform.instance?.supportsOffscreenWebViews != true) return false;
    // The login endpoint may redirect a browser that already has an authenticated
    // cookie. Start with an empty shared store so only a new sign-in can count.
    await WebViewCookieManager().clearCookies();
    final source = HeadlessClassicHtmlSource._freshLogin(
      credentials: credentials,
      origin: origin,
    );
    try {
      await source._ensureReady();
      return true;
    } on ClassicNeedsRelinkException {
      return false;
    } finally {
      await source.close();
    }
  }

  final bool _requireFreshLogin;

  static final Uri defaultOrigin = Uri.parse('https://sigaa.ifsc.edu.br');
  static const String portalPath = '/sigaa/portais/discente/discente.jsf';
  static const String loginPath = '/sigaa/verTelaLogin.do';

  static const Duration _warmTimeout = Duration(seconds: 45);
  static const Duration _loginSubmitTimeout = Duration(seconds: 45);
  static const Duration _requestTimeout = Duration(seconds: 30);
  static const Duration _downloadTimeout = Duration(seconds: 90);
  static const Duration _pollInterval = Duration(milliseconds: 150);
  static const Duration _loginPollInterval = Duration(milliseconds: 400);
  static const int _chunkChars = 512 * 1000;

  /// Monotonic per-request completion token sequence. Every in-page request
  /// embeds its own token so a late callback from a timed-out request can
  /// neither publish results into a newer request's slots nor be read by its
  /// poller (the poller also verifies the token before trusting the slots).
  int _requestSequence = 0;

  final ClassicCredentials credentials;
  final Uri origin;

  OffscreenWebViewSession? _session;
  Future<void>? _readyFuture;
  Future<void> _queue = Future<void>.value();
  final List<Completer<String>> _pageWaiters = [];
  bool _needsRelink = false;
  bool _closed = false;

  WebViewController? get _controller => _closed ? null : _session?.controller;

  /// Releases the offscreen WebView. Safe to call more than once.
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _needsRelink = true;
    for (final waiter in _pageWaiters) {
      if (!waiter.isCompleted) waiter.completeError(const ClassicException('closed'));
    }
    _pageWaiters.clear();
    final session = _session;
    _session = null;
    if (session != null) {
      try {
        await session.close();
      } catch (_) {
        // Cleanup is best-effort.
      }
    }
  }

  void _completePage(String url) {
    if (_pageWaiters.isEmpty) return;
    final waiters = List<Completer<String>>.of(_pageWaiters);
    _pageWaiters.clear();
    for (final waiter in waiters) {
      if (!waiter.isCompleted) waiter.complete(url);
    }
  }

  Future<String> _waitForNextPage(
    Future<void> Function() action,
    Duration timeout,
  ) {
    final waiter = Completer<String>();
    _pageWaiters.add(waiter);
    final navigation = Future.wait<void>([
      waiter.future,
      Future<void>.sync(action),
    ], eagerError: true).then((_) => waiter.future);
    return navigation.whenComplete(() {
      _pageWaiters.remove(waiter);
    }).timeout(
      timeout,
      onTimeout: () {
        _pageWaiters.remove(waiter);
        throw const ClassicTimeoutException();
      },
    );
  }

  Future<void> _ensureReady() {
    if (_closed) return Future<void>.error(const ClassicException('closed'));
    if (_needsRelink) {
      return Future<void>.error(const ClassicNeedsRelinkException());
    }
    final existing = _readyFuture;
    if (existing != null) return existing;
    final ready = _initialize();
    _readyFuture = ready;
    return ready;
  }

  Future<void> _initialize() async {
    appLog('cacheBg: creating offscreen WebView session');
    final session = await OffscreenWebViewSession.create();
    appLog('cacheBg: offscreen WebView session created');
    _session = session;
    final controller = session.controller;
    await controller.setJavaScriptMode(JavaScriptMode.unrestricted);
    await controller.setBackgroundColor(const Color(0x00000000));
    await controller.setNavigationDelegate(
      NavigationDelegate(
        onPageFinished: _completePage,
        onNavigationRequest: (request) {
          // The headless session is single-origin by construction: block
          // main-frame navigation away from the approved origin so a later
          // redirect can never put another page in control of the credentials
          // this session holds.
          if (request.isMainFrame && !_isSameOrigin(request.url)) {
            appLog(
              'classicBg: blocked off-origin navigation '
              '(${redactLogPath(Uri.tryParse(request.url)?.path ?? '?')})',
            );
            return NavigationDecision.prevent;
          }
          return NavigationDecision.navigate;
        },
        onWebResourceError: (error) {
          if (error.isForMainFrame ?? true) {
            appLog('classicBg: main frame load error code=${error.errorCode}');
          }
        },
      ),
    );

    late String url;
    try {
      url = await _waitForNextPage(
        () => controller.loadRequest(origin.replace(path: _requireFreshLogin ? loginPath : portalPath)),
        _warmTimeout,
      );
    } catch (error) {
      appLog('cacheBg: portal load failed (${error.runtimeType})');
      rethrow;
    }
    appLog('cacheBg: portal load finished path=${_safePath(url)}');

    for (var round = 0; round < 3; round++) {
      if (_requireFreshLogin && (Uri.tryParse(url)?.path != loginPath || !_isSameOrigin(url))) {
        throw const ClassicNeedsRelinkException();
      }
      if (!_requireFreshLogin && isClassicPortalUrl(url)) return;
      if (!isClassicLoginUrl(url) && !url.contains('expirada')) {
        // Unknown interstitial; give it a moment to finish redirecting by
        // explicitly navigating to the login form.
        url = await _waitForNextPage(
          () => controller.loadRequest(origin.replace(path: loginPath)),
          _warmTimeout,
        );
        if (isClassicPortalUrl(url)) return;
      } else if (url.contains('expirada') && !isClassicLoginUrl(url)) {
        url = await _waitForNextPage(
          () => controller.loadRequest(origin.replace(path: loginPath)),
          _warmTimeout,
        );
        if (isClassicPortalUrl(url)) return;
      }

      // Fill the real login form and wait for the page's own Turnstile-gated
      // submit button to become enabled. Never solve/bypass the challenge.
      // Credentials are only injected on a page whose origin matches the
      // approved one; anything else aborts with auth-required.
      if (!_isSameOrigin(url)) {
        appLog('classicBg: login page is off-origin; refusing to fill');
        _needsRelink = true;
        throw const ClassicNeedsRelinkException();
      }
      final fill = fillCredentialsJs(credentials.username, credentials.password);
      if (_requireFreshLogin) {
        final filled = decodeJsString(await controller.runJavaScriptReturningResult(fill));
        if (filled != 'ok') throw const ClassicNeedsRelinkException();
      } else {
        await controller.runJavaScript(fill);
      }
      appLog('cacheBg: login form filled; waiting for submit readiness');
      final ready = await _waitForSubmitButton(controller);
      if (!ready) {
        appLog('cacheBg: login submit button never became enabled');
        _needsRelink = true;
        throw const ClassicNeedsRelinkException();
      }
      appLog('cacheBg: login submit button ready; clicking');
      String next;
      try {
        next = await _waitForNextPage(
          () async {
            if (!_requireFreshLogin) {
              await controller.runJavaScript(clickSubmitJs);
              return;
            }
            final clicked = decodeJsString(
              await controller.runJavaScriptReturningResult(clickSubmitJs),
            );
            if (clicked != 'clicked') throw const ClassicNeedsRelinkException();
          },
          _requestTimeout,
        );
      } on ClassicTimeoutException {
        // A login submission that never navigates is an authentication
        // problem, not a transient one: surface it as auth-required so the
        // worker stops for relinking instead of retrying the login.
        _needsRelink = true;
        throw const ClassicNeedsRelinkException();
      }
      url = next;
      appLog('cacheBg: login navigation finished path=${_safePath(url)}');
      if (_requireFreshLogin
          ? _isSameOrigin(url) && Uri.tryParse(url)?.path == portalPath
          : isClassicPortalUrl(url)) {
        return;
      }
      if (_requireFreshLogin || isClassicLoginUrl(url)) {
        _needsRelink = true;
        throw const ClassicNeedsRelinkException();
      }
    }
    _needsRelink = true;
    throw const ClassicNeedsRelinkException();
  }

  Future<bool> _waitForSubmitButton(WebViewController controller) async {
    final deadline = DateTime.now().add(_loginSubmitTimeout);
    while (DateTime.now().isBefore(deadline)) {
      if (_closed) return false;
      try {
        final value = await controller.runJavaScriptReturningResult(
          submitReadyJs,
        );
        if (decodeJsBool(value)) return true;
      } catch (_) {
        // Navigation or page replacement in progress; retry until deadline.
      }
      await Future<void>.delayed(_loginPollInterval);
    }
    return false;
  }

  Future<T> _serialize<T>(Future<T> Function() operation) {
    final previous = _queue;
    final gate = Completer<void>();
    _queue = gate.future;
    return () async {
      await previous;
      try {
        return await operation();
      } finally {
        gate.complete();
      }
    }();
  }

  Future<String> _request(String expr, {required String label}) => _serialize(() async {
    await _ensureReady();
    if (_needsRelink) throw const ClassicNeedsRelinkException();
    final controller = _controller;
    if (controller == null) throw const ClassicException('closed');
    // Request-specific completion token: a fetch whose Dart operation
    // already timed out may still complete later in the page; its callback
    // must never publish into a subsequent request's state.
    final token = 'r${_requestSequence++}';
    await controller.runJavaScript(
      '(function(){'
      'window.__sigR = null; window.__sigE = null; window.__sigT = "$token";'
      '($expr)'
      '.then(function(t){ if (window.__sigT === "$token") window.__sigR = t; })'
      '.catch(function(e){ if (window.__sigT === "$token") window.__sigE = String(e); });'
      'return true;'
      '})()',
    );
    final pollJs =
        '(function(){'
        'if (window.__sigT !== "$token") return "@@WAIT@";'
        'if (window.__sigE) return "@@ERR@" + window.__sigE;'
        'if (window.__sigR === null || window.__sigR === undefined)'
        ' return "@@WAIT@";'
        'return window.__sigR;'
        '})()';
    final result = await _signal(
      pollJs,
      DateTime.now().add(_requestTimeout),
    );
    if (result.startsWith('@@ERR@')) {
      throw ClassicException(result.substring('@@ERR@'.length));
    }
    if (_containsExpiredSessionMarker(result)) {
      _needsRelink = true;
      throw const ClassicNeedsRelinkException();
    }
    // Avoid unused-label lints while keeping the call sites self-documenting.
    assert(label.isNotEmpty);
    return result;
  });

  Future<Uint8List> _requestBytes(String fetchRequest) => _serialize(() async {
    await _ensureReady();
    if (_needsRelink) throw const ClassicNeedsRelinkException();
    final controller = _controller;
    if (controller == null) throw const ClassicException('closed');
    // Same request-specific ownership guard as the HTML channel, applied
    // to the binary result/error slots and the chunk cursor.
    final token = 'b${_requestSequence++}';
    await controller.runJavaScript(
      '(function(){'
      'window.__sigBR = null; window.__sigBE = null; window.__sigBO = null;'
      'window.__sigBT = "$token";'
      '$fetchRequest'
      '.then(function(r){ return r.arrayBuffer(); })'
      '.then(function(buf){'
      ' if (window.__sigBT !== "$token") return;'
      ' var b = new Uint8Array(buf); var s = "";'
      ' for (var i = 0; i < b.length; i += 32768)'
      '  s += String.fromCharCode.apply(null, b.subarray(i, i + 32768));'
      ' window.__sigBR = btoa(s);'
      '})'
      '.catch(function(e){ if (window.__sigBT === "$token") window.__sigBE = String(e); });'
      'return true;'
      '})()',
    );
    final pollJs =
        '(function(){'
        ' if (window.__sigBT !== "$token") return "@@WAIT@";'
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
      final length = sep2 < 0 ? -1 : int.tryParse(result.substring(sep1 + 1, sep2)) ?? -1;
      if (sep1 < 0 || sep2 < 0 || length < 0) {
        throw const ClassicException('download response is invalid');
      }
      total = length;
      buffer.write(result.substring(sep2 + 1));
      if (result.startsWith('@@END@')) break;
    }
    if (buffer.length != total) {
      throw ClassicException('incomplete download ($total/${buffer.length})');
    }
    final bytes = base64.decode(buffer.toString());
    final head = utf8.decode(
      bytes.length > 64 * 1024 ? bytes.sublist(0, 64 * 1024) : bytes,
      allowMalformed: true,
    );
    if (_containsExpiredSessionMarker(head)) {
      _needsRelink = true;
      throw const ClassicNeedsRelinkException();
    }
    return bytes;
  });

  Future<String> _signal(String pollJs, DateTime deadline) async {
    while (DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(_pollInterval);
      final controller = _controller;
      if (controller == null) throw const ClassicException('closed');
      final result = decodeJsString(
        await controller.runJavaScriptReturningResult(pollJs),
      );
      if (!result.startsWith('@@WAIT@')) return result;
    }
    throw const ClassicTimeoutException();
  }

  String _safePath(String url) => redactLogPath(Uri.tryParse(url)?.path ?? '(unknown path)');

  /// Whether [url] points at the approved scheme and host. Substring URL
  /// checks alone are not an origin check: credentials must only ever be
  /// filled on a page of this session's own origin.
  bool _isSameOrigin(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null) return false;
    return uri.scheme == origin.scheme &&
        uri.host == origin.host &&
        (uri.port == 0 || uri.port == origin.port);
  }

  bool _containsExpiredSessionMarker(String html) =>
      html.contains('expirada.jsp') || html.contains('user.login');

  @override
  Future<String> get(String path) => _request(
    'fetch(${jsonEncode(path)}, {credentials: "include"})'
    '.then(function(r){ return r.text(); })',
    label: 'GET',
  );

  @override
  Future<String> post(Uri action, Map<String, String> fields) =>
      postFields(action, fields.entries.toList(growable: false));

  @override
  Future<String> postFields(
    Uri action,
    List<MapEntry<String, String>> fields,
  ) {
    final pairs = [
      for (final field in fields) [field.key, field.value],
    ];
    return _request(
      'fetch(${jsonEncode(action.toString())}, {method: "POST",'
      ' credentials: "include",'
      ' headers: {"Content-Type": "application/x-www-form-urlencoded"},'
      ' body: new URLSearchParams(${jsonEncode(pairs)}).toString()})'
      '.then(function(r){ return r.text(); })',
      label: 'POST',
    );
  }

  @override
  Future<Uint8List> postBytes(Uri action, Map<String, String> fields) => _requestBytes(
    'fetch(${jsonEncode(action.toString())}, {method: "POST",'
    ' credentials: "include",'
    ' headers: {"Content-Type": "application/x-www-form-urlencoded"},'
    ' body: new URLSearchParams(${jsonEncode(fields)}).toString()})',
  );

  @override
  Future<String> postMultipart(
    Uri action,
    Map<String, String> fields, {
    required String fileField,
    required String fileName,
    required Uint8List fileBytes,
  }) {
    if (action.origin != origin.origin) {
      return Future.error(
        const ClassicException('cross-origin task submission blocked'),
      );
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
    return _request(request, label: 'POST_MULTIPART');
  }

  @override
  Future<Uint8List> getBytes(Uri url) {
    if (url.origin != origin.origin) {
      return Future.error(
        const ClassicException('cross-origin file download blocked'),
      );
    }
    return _requestBytes(
      'fetch(${jsonEncode(url.toString())}, {credentials: "include"})',
    );
  }

  @override
  void invalidateCache(String path) {
    // Headless reads are never cached in memory; every call fetches fresh.
  }
}

/// Wraps a classic transport and checks session/account validity before and
/// after every request, so a logged-out or switched session cannot keep
/// scraping or write into a deleted account cache.
class _GuardedClassicSource implements ClassicHtmlSource {
  _GuardedClassicSource(this._delegate, this._stillCurrent);

  final ClassicHtmlSource _delegate;
  final Future<bool> Function() _stillCurrent;

  Future<T> _guard<T>(Future<T> Function() operation) async {
    if (!await _stillCurrent()) throw const ClassicNeedsRelinkException();
    final result = await operation();
    if (!await _stillCurrent()) throw const ClassicNeedsRelinkException();
    return result;
  }

  @override
  Future<String> get(String path) => _guard(() => _delegate.get(path));

  @override
  Future<Uint8List> getBytes(Uri url) => _guard(() => _delegate.getBytes(url));

  @override
  Future<String> post(Uri action, Map<String, String> fields) =>
      _guard(() => _delegate.post(action, fields));

  @override
  Future<String> postFields(
    Uri action,
    List<MapEntry<String, String>> fields,
  ) => _guard(() => _delegate.postFields(action, fields));

  @override
  Future<Uint8List> postBytes(Uri action, Map<String, String> fields) =>
      _guard(() => _delegate.postBytes(action, fields));

  @override
  Future<String> postMultipart(
    Uri action,
    Map<String, String> fields, {
    required String fileField,
    required String fileName,
    required Uint8List fileBytes,
  }) => _guard(
    () => _delegate.postMultipart(
      action,
      fields,
      fileField: fileField,
      fileName: fileName,
      fileBytes: fileBytes,
    ),
  );

  @override
  void invalidateCache(String path) => _delegate.invalidateCache(path);
}

/// Pref key counting transient background failures within one periodic cycle.
@visibleForTesting
const String classicCacheBackgroundAttemptsKey = 'classic_cache_bg_attempts';

/// Maximum background attempts per periodic cycle before waiting for the next
/// periodic run (exponential backoff applies between attempts).
@visibleForTesting
const int maxClassicCacheBackgroundAttempts = 3;

/// Runs one classic-cache background refresh using the stored session/link
/// markers, secure classic credentials, and either [sourceFactory] (tests) or
/// the headless WebView transport. Returns whether the worker should be
/// considered successful for WorkManager retry/backoff purposes.
Future<bool> runClassicCacheBackgroundSync({
  ClassicAcademicCache? cache,
  ClassicCredentialsStore? credentialsStore,
  ClassicBackgroundSourceFactory? sourceFactory,
  Future<Directory> Function()? supportDirectory,
  Uri? origin,
  ClassicCacheNotificationClient? notificationClient,
}) async {
  ClassicHtmlSource? source;
  ClassicCacheNotificationReporter? reporter;
  try {
    installPinnedRootTlsPolicy();
    final linkState = await SessionRecordStore.exclusive((prefs) async {
      if (prefs.getBool(classicLinkedPreferenceKey) != true) return null;
      // Revalidate owner-bound authorization before touching credentials or
      // creating any transport. The link flag alone (or credentials alone)
      // must never authorize unattended scraping for a different account.
      final owner = classicLinkOwnerFor(prefs);
      if (owner == null) return null;
      final raw = prefs.getString(sessionRecordKey);
      if (raw == null || parseSessionRecord(raw) == null) return null;
      if (sessionAccountForRecord(prefs, raw) != owner) return null;
      return (session: raw, owner: owner);
    });
    if (linkState == null) return true;
    final expectedSession = linkState.session;

    final credentials = await (credentialsStore ?? ClassicCredentialsStore()).read();
    if (credentials == null) return true;
    // The explicitly linked owner must be the account whose credentials are
    // stored; otherwise no unattended work runs for this session.
    if (linkState.owner != credentials.username) return true;
    final scope = classicCacheAccountScope(credentials.username);

    final effectiveCache =
        cache ??
        ClassicAcademicCache(
          rootDirectory: Directory(
            '${(await (supportDirectory ?? getApplicationSupportDirectory)()).path}'
            '/spigaa_classic_cache/v1',
          ),
          excludePathsFromBackup: classicCacheBackupExcluder(),
        );
    final sync = ClassicAcademicSyncService(cache: effectiveCache);

    Future<bool> stillCurrent() async {
      try {
        return await SessionRecordStore.exclusive((prefs) async {
          return prefs.getBool(classicLinkedPreferenceKey) == true &&
              classicLinkOwnerFor(prefs) == credentials.username &&
              prefs.getString(sessionRecordKey) == expectedSession &&
              parseSessionRecord(expectedSession) != null &&
              sessionAccountForRecord(prefs, expectedSession) == credentials.username;
        });
      } catch (_) {
        return false;
      }
    }

    final resolvedOrigin = origin ?? HeadlessClassicHtmlSource.defaultOrigin;
    source = sourceFactory != null
        ? sourceFactory(credentials, resolvedOrigin)
        : HeadlessClassicHtmlSource(
            credentials: credentials,
            origin: resolvedOrigin,
          );
    final api = ClassicApi(_GuardedClassicSource(source, stillCurrent));
    final l10n = await loadAppLocalizations();
    reporter = ClassicCacheNotificationReporter(
      client:
          notificationClient ??
          const MethodChannelClassicCacheNotificationClient(),
      title: l10n.classicCacheBackgroundNotificationTitle,
      channelName: l10n.classicCacheBackgroundNotificationChannelName,
      formatText: l10n.classicSyncProgressMessage,
    );
    await reporter.start();
    final result = await sync.refreshClassicCore(
      scope: scope,
      api: api,
      isCurrent: stillCurrent,
      waitForOperationLock: false,
      onProgress: reporter.report,
    );
    // Auth-required / skipped wait for the next periodic cycle instead of
    // hammering WorkManager retries. Successful complete refresh resets the
    // retry budget. Transient partial/failed results retry with exponential
    // backoff up to [maxClassicCacheBackgroundAttempts].
    final settled =
        result.skipped ||
        result.status.phase == ClassicSyncPhase.success ||
        result.status.phase == ClassicSyncPhase.authRequired;
    if (settled) {
      await _resetBackgroundAttempts();
      return true;
    }
    return await _recordTransientFailure();
  } catch (error) {
    appLog('cache: background sync failed (${error.runtimeType})');
    return await _recordTransientFailure();
  } finally {
    await reporter?.finish();
    final created = source;
    if (created is HeadlessClassicHtmlSource) {
      await created.close();
    }
  }
}

Future<void> _resetBackgroundAttempts() async {
  try {
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getInt(classicCacheBackgroundAttemptsKey) != 0) {
      await prefs.remove(classicCacheBackgroundAttemptsKey);
    }
  } catch (_) {
    // Retry budget bookkeeping is best-effort.
  }
}

Future<bool> _recordTransientFailure() async {
  try {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    final attempts = (prefs.getInt(classicCacheBackgroundAttemptsKey) ?? 0) + 1;
    if (attempts >= maxClassicCacheBackgroundAttempts) {
      await prefs.remove(classicCacheBackgroundAttemptsKey);
      return true;
    }
    final persisted = await prefs.setInt(
      classicCacheBackgroundAttemptsKey,
      attempts,
    );
    if (!persisted) {
      // A false setter result (not only a thrown exception) means the attempt
      // count did not advance: retrying now would recompute the same count and
      // loop unbounded. Defer to the next periodic cycle instead.
      return true;
    }
    return false;
  } catch (_) {
    // The attempt counter could not be persisted, so the 3-attempt budget
    // cannot advance: returning false would make WorkManager retry unbounded
    // (every retry recomputes the same unpersisted count). Defer to the next
    // periodic cycle instead, which restarts with a fresh budget.
    return true;
  }
}

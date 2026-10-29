/// JavaScript snippets and helpers for the classic SIGAA login page
/// (`/sigaa/verTelaLogin.do`).
///
/// Pure Dart on purpose: the snippets are plain strings, so they can be
/// unit-tested without a WebView (see `test/classic_login_js_test.dart`).
library;

import 'dart:convert';

/// Fills `user.login`/`user.senha` on the login form.
///
/// Credentials are embedded with [jsonEncode], so quotes, backslashes or
/// newlines in the password cannot break out of the JS string literals.
String fillCredentialsJs(String username, String password) {
  final user = jsonEncode(username);
  final pass = jsonEncode(password);
  return '''
(function() {
  var l = document.getElementsByName('user.login')[0];
  var s = document.getElementsByName('user.senha')[0];
  if (!l || !s) return 'missing';
  l.value = $user;
  l.dispatchEvent(new Event('input', {bubbles: true}));
  s.value = $pass;
  s.dispatchEvent(new Event('input', {bubbles: true}));
  return 'ok';
})()
''';
}

/// True once the Turnstile widget resolved a token — the page only enables
/// its submit button (`#btSubmit`) then, so this doubles as the page's own
/// "token attached" signal.
const String submitReadyJs = '''
(function() {
  var b = document.getElementById('btSubmit');
  return !!b && !b.disabled;
})()
''';

/// Clicks the enabled submit button, firing the real `submit` event so the
/// page's own listeners run. Never bypasses the token check: calling
/// `form.submit()` directly would POST without `cf-turnstile-response`.
const String clickSubmitJs = '''
(function() {
  var b = document.getElementById('btSubmit');
  if (!b) return 'missing';
  if (b.disabled) return 'not-ready';
  b.click();
  return 'clicked';
})()
''';

/// The portal `<img>` with the photo id+key (`verFoto?fileId=…&key=…`),
/// or '' when the page has none.
const String photoUrlJs = '''
(function() {
  var img = document.querySelector('img[src*="verFoto"]');
  return img ? img.src : '';
})()
''';

/// The authenticated student portal — reaching it means the login worked.
bool isClassicPortalUrl(String url) => url.contains('/portais/discente/');

/// The classic login form (initial page or a post-submit answer).
bool isClassicLoginUrl(String url) =>
    url.contains('verTelaLogin.do') || url.contains('logar.do');

/// Normalizes a `runJavaScriptReturningResult` value to a string, peeling
/// the JSON quoting some WebView platforms add to string results.
String decodeJsString(Object? value) {
  final s = value?.toString() ?? '';
  if (s.length >= 2 && s.startsWith('"') && s.endsWith('"')) {
    try {
      final decoded = jsonDecode(s);
      if (decoded is String) return decoded;
    } catch (_) {
      // Fall through to manual trimming below.
    }
    return s.substring(1, s.length - 1);
  }
  return s;
}

/// Normalizes a JS boolean result (`true`, `true` quoted, or `1`).
bool decodeJsBool(Object? value) => decodeJsString(value) == 'true';

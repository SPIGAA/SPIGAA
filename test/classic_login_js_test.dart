// The classic-login JS snippets are the contract with the real SIGAA login
// page (verTelaLogin.do) — they must embed credentials safely, guard the
// Turnstile-gated submit button, and normalize WebView result quirks.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import 'package:student_portal/features/classic/classic_login_js.dart';

void main() {
  test('fillCredentialsJs embeds hostile credentials without breaking out', () {
    const username = r'we"ird\user';
    const password = "p'ass\nwor}d;alert(1)";

    final js = fillCredentialsJs(username, password);

    // jsonEncode output must appear verbatim inside the assignments.
    expect(js, contains('l.value = ${jsonEncode(username)};'));
    expect(js, contains('s.value = ${jsonEncode(password)};'));
    // The unescaped payload must not leak into the script.
    expect(js, isNot(contains('wor}d;alert(1);')));
  });

  test('fillCredentialsJs targets the real field names', () {
    final js = fillCredentialsJs('u', 'p');
    expect(js, contains("getElementsByName('user.login')"));
    expect(js, contains("getElementsByName('user.senha')"));
  });

  test('submit readiness mirrors the page button state', () {
    expect(submitReadyJs, contains("getElementById('btSubmit')"));
    expect(submitReadyJs, contains('!b.disabled'));
  });

  test('click snippet refuses a disabled (token-less) button', () {
    expect(clickSubmitJs, contains('if (b.disabled)'));
    expect(clickSubmitJs, contains('b.click()'));
    // Never bypasses the token by submitting the form directly.
    expect(clickSubmitJs, isNot(contains('form.submit')));
  });

  test('portal/login URL classification', () {
    expect(
      isClassicPortalUrl(
        'https://sigaa.ifsc.edu.br/sigaa/portais/discente/discente.jsf',
      ),
      isTrue,
    );
    expect(
      isClassicPortalUrl('https://sigaa.ifsc.edu.br/sigaa/verTelaLogin.do'),
      isFalse,
    );
    expect(
      isClassicLoginUrl('https://sigaa.ifsc.edu.br/sigaa/verTelaLogin.do'),
      isTrue,
    );
    expect(
      isClassicLoginUrl(
        'https://sigaa.ifsc.edu.br/sigaa/logar.do?dispatch=logOn',
      ),
      isTrue,
    );
    expect(
      isClassicLoginUrl('https://sigaa.ifsc.edu.br/sigaa/expirada.jsp'),
      isFalse,
    );
  });

  test('decodeJsString normalizes platform result quirks', () {
    expect(
      decodeJsString('"https://sigaa.ifsc.edu.br/verFoto?id=1"'),
      'https://sigaa.ifsc.edu.br/verFoto?id=1',
    );
    expect(
      decodeJsString('https://sigaa.ifsc.edu.br/verFoto?id=1'),
      'https://sigaa.ifsc.edu.br/verFoto?id=1',
    );
    expect(decodeJsString(''), '');
    expect(decodeJsString(null), '');
    expect(decodeJsString(r'"un\"balanced'), r'"un\"balanced');
  });

  test('decodeJsBool accepts bare and quoted booleans', () {
    expect(decodeJsBool(true), isTrue);
    expect(decodeJsBool('"true"'), isTrue);
    expect(decodeJsBool('false'), isFalse);
    expect(decodeJsBool(null), isFalse);
  });

  test('photo snippet looks at the verFoto img', () {
    expect(photoUrlJs, contains('img[src*="verFoto"]'));
  });
}

/// Provider-approved OAuth client values and service endpoints.
///
/// These values ship in the app and are therefore public; the client secret
/// must not be treated as confidential.
library;

class AppConfig {
  static const clientId =
      'de83467983dc5984bcac790e67900f0d2bc04b3a.dtic.ifsc.edu.br';
  static const clientSecret = 'UsjtQeNjysG4myP6';
  static const redirectUri =
      'meuIFSC://br.edu.ifsc.dtic.de83467983dc5984bcac790e67900f0d2bc04b3a';
  static const scope = 'meuifsc';
  static const oAuthState = 'IFSC';

  static const authBase = 'https://autenticador.ifsc.edu.br';
  static const apiBase = 'https://sigaaws.ifsc.edu.br';

  static Uri authorizeUri() => Uri.parse('$authBase/oauth/authorize').replace(
    queryParameters: {
      'client_id': clientId,
      'redirect_uri': redirectUri,
      'response_type': 'code',
      'scope': scope,
      'state': oAuthState,
    },
  );
}

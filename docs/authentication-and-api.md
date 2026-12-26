# Authentication and meu IFSC API

## Login flow

`AuthService` performs the IFSC OAuth flow with `package:http`; login does not use a WebView.

1. `GET /oauth/authorize` receives the login redirect and session cookie.
2. `GET /login` retrieves the CSRF token.
3. `POST /login` sends the credentials and CSRF token.
4. `GET /oauth/authorize` follows the authenticated session to the registered `meuIFSC://` callback.
5. `POST /oauth/token` exchanges the authorization code for access and refresh tokens.
6. `GET /user` loads the profile.

Redirects and cookies are handled explicitly so the callback and replacement session cookie are not
lost. A 401 triggers one token refresh and one retry.

When the refresh token is rejected, `ApiClient` asks `AppState` to reauthenticate once with the
saved account credentials and retries the failed request. Reauthentication is single-flight and
requires a durable `session_account_binding` matching the persisted session record and the saved
credential username, so stale credentials from an interrupted logout or account switch can never
silently sign in another account. Rejected credentials stop automatic attempts; transient
network/server failures keep the session and remain retryable. A credential-store read failure
(for example a temporary Keychain/Keystore error) is distinct from successfully confirming that no
credentials are stored: it is reported as a retryable failure, never as an expired session, and
does not clear the session, credentials, link ownership, or pending cache-deletion obligations.
Logout clears the binding and saved credentials, disabling automatic reauthentication.

The provider-approved OAuth client values are embedded in the app. They are public in a distributed
mobile binary and must not be treated as confidential.

## meu IFSC API endpoints used

Host: `sigaaws.ifsc.edu.br`; requests use a bearer token and JSON responses.

| Endpoint | Purpose | Data shape |
|---|---|---|
| `GET /user` on the auth host | Profile | JSON object |
| `GET /v1/matriculas` | Enrollments | JSON array with `matricula`, `idDiscente`, `curso`, `ano`, `periodo` |
| `GET /v1/horarios/{idDiscente}` | Schedule | JSON array of days and class sessions |
| `GET /v1/notas/{idDiscente}` | Grades | JSON array with periods, nullable averages, units, and evaluations |

The three `/v1` endpoints return bare JSON arrays. Schedule weekdays are numbered from Sunday (`1`)
through Saturday (`7`). Grade averages and unit grades may be null, and units may be empty.

The app currently uses the first enrollment returned by the meu IFSC API. SIGAA supplies the grade
reports displayed by the app because the meu IFSC API grade response may omit values available in
SIGAA.

## TLS

All service requests use HTTPS and normal certificate validation. The Android app includes the
GlobalSign Root R46 certificate for compatibility with older trust stores; it does not use a
trust-all certificate callback or fall back to HTTP.

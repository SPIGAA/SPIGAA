# Architecture

## Data flow

- `AuthService` handles OAuth login and token refresh; `ApiClient` loads profile, enrollment, and
  schedule data from the meu IFSC API.
- `AppState` owns the active session and data and feeds the Flutter screens.
- `ClassicDataController` hosts a hidden WebView for SIGAA pages. `ClassicApi` and the
  parsers turn those pages into models. `ClassicHtmlSource` lets tests use an in-memory fake instead
  of a real WebView or network connection.
- Pure logic lives in `lib/domain/`; reusable UI lives in `lib/widgets/`; feature screens and their
  private components live under `lib/features/`.
- UI strings are in `lib/l10n/*.arb` and generated with Flutter `gen-l10n`.

## Navigation and features

The main shell has Home, Schedule, Grades, Attendance, and Classes destinations. Profile is opened
from the toolbar. The Attendance destination summarizes attendance for every current class on one
screen and opens a class's own attendance tab on tap. Course details use tabs for lessons,
participants, news, attendance, tasks, and quizzes.
Quiz answering is optional and user-driven: starting a counted attempt requires accepting a risk notice, and sending answers requires a separate confirmation dialog. Task delivery likewise requires an explicit user action.

Launcher widgets receive a local schedule snapshot. Android and iOS each provide native “Today” and
“Next class” widgets; Android also refreshes its schedule in the background. Android App Functions
are platform-specific.

## Local persistence

- OAuth access and refresh tokens use `shared_preferences` for session restoration.
- SIGAA credentials use `flutter_secure_storage` so the app can relink SIGAA.
- Theme, locale, SIGAA link metadata, and a photo URL are stored locally. Widget snapshots also
  contain schedule data, and may contain the user's name.
- Logout removes the saved OAuth session, clears WebView cookies before removing SIGAA link
  preferences and credentials, and replaces the widget snapshot with a logged-out state. See [PRIVACY.md](../PRIVACY.md).

The app has no developer-operated backend. Service data is requested directly from the meu IFSC API
and SIGAA; see [Authentication and meu IFSC API](authentication-and-api.md).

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
  contain schedule data, and may contain the user's name. The weekly schedule and enrollment
  identity used to load it are also stored as parsed snapshots, including for accounts that have
  not linked the separate SIGAA WebView.
- Parsed SIGAA data (classes, portal news, activities, academic summary, grades, attendance, and
  per-class tab snapshots) is persisted as versioned JSON in the app support directory. Each active
  account gets a separate SHA-256-derived storage scope based on the linked SIGAA username or the
  Meu IFSC profile username when SIGAA is not linked; the username itself, passwords, cookies, raw HTML, JSF forms, and
  `javax.faces.ViewState` are not written to this cache. The codecs only serialize data needed to
  render the app offline.
- Cache freshness is resource-specific: classes/news/activities use 5 minutes, attendance uses
  10 minutes, and grades/academic summary use 15 minutes. A stale snapshot is rendered immediately
  while one revalidation runs; repeated `ensure` calls join that work or reuse the fresh snapshot.
  Explicit refresh actions still force a new request. Failed refreshes leave the last successful
  snapshot visible.
- Partial grade batches and per-subject attendance retries remain readable offline but do not mark
  the whole resource fresh. Grade batches that contain failed subjects preserve the last known rows
  and wait for an explicit retry or the next app launch before another automatic batch attempt.
- Successful snapshots are compared with the previous snapshot. Added or changed grades, news,
  activities, classes, and attendance rows are kept in a small local change history and surfaced on
  Overview until marked as seen. The first snapshot for each resource establishes a baseline and
  does not produce a burst of false notifications.
- Android cloud/device-transfer backup rules and iOS's backup exclusion flag omit the SIGAA cache
  directory because it can be reconstructed from SIGAA. Other app data keeps its existing backup
  behavior. Desktop backup behavior is controlled by the operating system and the user's settings.
- Logout removes the active account's academic cache before deleting SIGAA credentials, removes
  session-related preferences, attempts to clear WebView cookies, and replaces the widget snapshot
  with a logged-out state. See [PRIVACY.md](../PRIVACY.md).
- Per-course read-only data is cached separately by class section after each tab is visited online:
  lesson content and attachment labels, participant lists, class-news lists and opened articles,
  attendance, and task/quiz listings. JSF openers, attachment download commands, task delivery
  controls, quiz answer forms, submission details, and other action/navigation state are intentionally
  not persisted. Those actions still require a live SIGAA session.

The app has no developer-operated backend. Service data is requested directly from the meu IFSC API
and SIGAA; see [Authentication and meu IFSC API](authentication-and-api.md).

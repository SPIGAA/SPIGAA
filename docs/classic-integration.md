# Classic SIGAA integration

The classic portal uses JSF navigation and provider-side browser checks, so the app reads it through
one hidden WebView rather than plain HTTP. `ClassicDataController` keeps the WebView session warm
and performs same-origin GETs, JSF POSTs, and byte downloads. `ClassicApi` orchestrates those
requests; pure-Dart parsers under `lib/data/classic/` produce the models consumed by the UI.

## Current features

- Course list and detail tabs for lessons, participants, course news, and attendance
- Portal news and activity cards
- Grade reports from each current course's **Ver Notas** page
- Lesson attachment downloads and existing task-submission file viewing
- Task and quiz lists; quiz answering is not supported
- Task delivery only after the user explicitly selects and submits a file

The app does not automatically answer quizzes or submit tasks. Tests use synthetic HTML fixtures and
`FakeClassicSource`; they do not contact the portal.

## Session and data handling

Classic-site credentials are kept in platform secure storage for relinking. Logout clears those
credentials and attempts to clear the WebView cookie store. GET responses are cached in memory for
up to 60 seconds; raw HTML is not persisted as an app cache. Attachment downloads are saved to the
user-facing Downloads location and an app-private copy used to open the file.

See [PRIVACY.md](../PRIVACY.md) for local storage and deletion behavior. Notifications and background
classic-site polling are not implemented.

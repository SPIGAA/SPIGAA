# Classic SIGAA integration

The classic portal uses JSF navigation and provider-side browser checks, so the app reads it through
one hidden WebView rather than plain HTTP. `ClassicDataController` keeps the WebView session warm
and performs same-origin GETs, JSF POSTs, and byte downloads. `ClassicApi` orchestrates those
requests; pure-Dart parsers under `lib/data/classic/` produce the models consumed by the UI.

## Current features

- Course list and detail tabs for lessons, participants, course news, and attendance
- App-wide attendance summary with absence totals and limits for every current class
- Portal news and activity cards
- Grade reports from each current course's **Ver Notas** page
- Lesson attachment downloads and existing task-submission file viewing
- Task and quiz lists include already-answered/delivered items; the answer/deliver action disappears
  once every attempt/submission is exhausted, while the read-only result stays available
- Quiz answering with resume of an active attempt; an answered quiz with attempts left opens the
  answering flow on tap
- Read-only summary for a submitted quiz (score, general feedback, sent time) as a secondary action
  when another attempt remains, or the row action when no attempts remain
- Quiz attempts start only after a risk notice is accepted; answers are sent only after a final
  confirmation dialog, and unanswered questions block sending
- Task delivery only after the user explicitly selects and submits a file

The app never answers or sends anything automatically. Tests use synthetic HTML fixtures and
`FakeClassicSource`; they do not contact the portal.

## Session and data handling

Classic-site credentials are kept in platform secure storage for relinking. Logout clears those
credentials and attempts to clear the WebView cookie store. GET responses are cached in memory for
up to 60 seconds; raw HTML is not persisted as an app cache. Attachment downloads are saved to the
user-facing Downloads location and an app-private copy used to open the file.

See [PRIVACY.md](../PRIVACY.md) for local storage and deletion behavior. Notifications and background
classic-site polling are not implemented.

# SIGAA integration

SIGAA uses JSF navigation and provider-side browser checks, so the app reads it through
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
`FakeClassicSource`; they do not contact SIGAA.

## Session and data handling

SIGAA credentials are kept in platform secure storage for relinking. Logout clears the WebView
cookie store before removing SIGAA link preferences and credentials. If cookie cleanup fails,
logout reports incomplete cleanup and can be retried. GET responses are cached in memory for
up to 60 seconds; raw HTML is not persisted as an app cache. Attachment downloads are saved to the
user-facing Downloads location and an app-private copy used to open the file.

After a validated Meu IFSC sign-in or restore, a new automatic link requires a successful
SIGAA sign-in with matching saved credentials in a shared WebView session. An existing browser
session alone cannot authorize a new link. Unattended cache sync also requires the durable
session account binding and `classic_link_owner` to match. Expired SIGAA sessions recover automatically through the
existing recovery flow and headless WebView login; Turnstile or other human verification still
requires the foreground fallback and is never bypassed. Logout or an account switch clears the
owner-bound authorization.

See [PRIVACY.md](../PRIVACY.md) for local storage and deletion behavior.

On Android, background classic cache sync runs hourly as a WorkManager `dataSync` foreground service with
a low-importance ongoing notification (`spigaa_classic_cache_sync`, ID `0x5350`) that reports the
shared typed sync stages (determinate only for known grade counts). An optional battery-optimization
exemption is available only through an explicit user action in the SIGAA profile card; the app
never prompts automatically at login, restore, or scheduling. Declining never blocks scheduling or
sync, and the card reflects the current system state. Freshness is 30 minutes. Denying `POST_NOTIFICATIONS`
or dismissing/hiding the notification never cancels or fails sync. See
[CLASSIC_CACHE_BACKGROUND_SYNC_REPORT.md](CLASSIC_CACHE_BACKGROUND_SYNC_REPORT.md) for the
notification architecture, permission semantics, and Android restrictions.

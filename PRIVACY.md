# Privacy notice

**Last updated: October 28, 2026**

This notice describes the current SPIGAA app. The app is an independent, unofficial client
and is not affiliated with or endorsed by IFSC or SIGAA. IFSC's own privacy notices and terms also
apply to information sent to its services. Review this notice before relying on it for a public or
store release.

## Information the app handles

When you sign in or use the app, it may handle:

- Your SIGAA username and password, for authentication and SIGAA linking
- OAuth access and refresh tokens
- Profile details and enrollment/student identifiers returned by IFSC
- Class schedules, grades, attendance, class news, activities, assignments, quizzes, and attachment
  metadata returned by SIGAA
- A SIGAA profile-photo URL, which can contain a provider-issued capability value

The specific information available depends on your account and IFSC's responses.

## Where information goes

The app sends login requests and meu IFSC API/SIGAA requests directly from your device to IFSC
authentication, meu IFSC API, and SIGAA services. It does not use a developer-operated server. The project currently contains
no analytics or advertising integration. IFSC controls its own processing and retention after it
receives requests; consult IFSC's policies for those practices.

## Storage on your device

- The app stores the OAuth session in app preferences so it can restore your session. These tokens
  are not stored through the app's secure-storage plugin.
- After a successful sign-in, the app stores the username and password for SIGAA linking in
  the platform secure-storage facility (such as Android Keystore or iOS Keychain).
- The SIGAA WebView maintains provider session cookies while linked. Logging out attempts to
  clear WebView cookies as well as app-stored credentials and session data.
- The app stores the linked photo URL locally and caches schedule data for its launcher widgets. A
  widget may show your name and schedule on the device's home screen.
- Parsed SIGAA information (classes, grades, attendance, portal news, activities, academic summary,
  and the read-only data shown in visited class tabs) is stored as JSON in the app's private support
  directory so it remains available offline and repeated screen visits do not need to scrape SIGAA
  again. The weekly class schedule and enrollment identifiers returned by Meu IFSC are also saved
  in the active account cache, including when SIGAA has not been linked. The cache is scoped to a
  SHA-256 hash derived from the linked SIGAA username or, when using only Meu IFSC, the profile
  username; the username, password, cookies, raw HTML, JSF forms, and `javax.faces.ViewState` are not
  stored in it. The cache directory is excluded from Android cloud/device-transfer backups and iOS
  backups. Desktop backup behavior depends on the operating system and the device owner's settings.
- Class lesson text, participant display names, class-news lists and articles opened at least once,
  attendance, and task/quiz lists are cached per class after they have been visited. Navigation forms,
  task-delivery controls, quiz-answering controls, and attachment download commands are not saved.
  Those actions still require an online SIGAA session; offline views are read-only. A class tab that
  has never been opened online has no snapshot to display yet. Quiz attempts, task submissions,
  submission files, and other pages that perform or expose account-specific actions are not cached.
- Downloaded attachments are saved to the location selected by the app or user and are not removed
  by logout; delete those files separately if desired.

Theme and language preferences are also stored locally.

## Retention and deletion

Logging out removes the app's OAuth session, SIGAA username/password, linked-account academic
cache, and link/photo information. It also attempts to clear WebView cookies and replace widget
schedule data with a logged-out snapshot. Cookie/widget cleanup is best-effort; if the platform does not complete it, a
provider session or stale widget content may remain temporarily. Uninstalling or clearing app data is
controlled by the operating system and may affect local data and backups. The app cannot delete
records held by IFSC.

## Contact

For questions or privacy concerns about this project, open an issue at
[github.com/Sligaa/sigaa_flutter/issues](https://github.com/Sligaa/sigaa_flutter/issues). Do not
include passwords, tokens, student IDs, grades, or screenshots containing account information in an
issue.

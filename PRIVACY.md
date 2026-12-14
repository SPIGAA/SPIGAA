# Privacy notice

**Last updated: December 12, 2026**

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
- The app keeps an offline cache of core data (profile, enrollments, schedule, enrolled classes,
  portal news, activities, academic summary, attendance, and grades) in an app-private directory,
  separate for each signed-in account. The cache is not encrypted, contains no passwords, tokens,
  or SIGAA session/form data. On iOS the cache directory is excluded from iCloud and device
  backups; the app only stores new cached values while the operating system confirms that
  exclusion, and stops caching (while keeping existing values readable) if it does not. On
  platforms with no backup switch the directory is not copied into a backup. Older cached values
  are shown as stale or unverified rather than deleted; only logout, account switch, explicit
  eviction, or corruption removes them.
- Downloaded attachments are saved to the location selected by the app or user and are not removed
  by logout; delete those files separately if desired.

Theme and language preferences are also stored locally.

## Retention and deletion

Logging out removes the app's OAuth session, SIGAA username/password, and link/photo
information. It also attempts to clear WebView cookies and replace widget schedule data with a
logged-out snapshot. Cookie/widget cleanup is best-effort; if the platform does not complete it, a
provider session or stale widget content may remain temporarily. Uninstalling or clearing app data is
controlled by the operating system and may affect local data and backups. The app cannot delete
records held by IFSC.

## Contact

For questions or privacy concerns about this project, open an issue at
[github.com/Sligaa/sigaa_flutter/issues](https://github.com/Sligaa/sigaa_flutter/issues). Do not
include passwords, tokens, student IDs, grades, or screenshots containing account information in an
issue.

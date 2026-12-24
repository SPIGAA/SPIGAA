# Privacy notice

**Last updated: December 17, 2026**

This notice describes the current SPIGAA app. The app is an independent, unofficial client and is
not affiliated with or endorsed by IFSC or SIGAA. IFSC's own privacy notices and terms also apply
to information sent to its services.

## Information the app handles

When you sign in or use the app, it may handle:

- Your SIGAA username and password, for authentication and SIGAA linking
- OAuth access and refresh tokens
- Profile details and enrollment/student identifiers returned by IFSC
- Class schedules, grades, attendance, class news, activities, assignments, quizzes, and attachment
  metadata returned by SIGAA
- SIGAA profile and participant photo URLs, which can contain provider-issued capability values
- Files, photos, videos, and comments you choose for task delivery, and answers you enter for
  quizzes; these are sent to SIGAA only when you explicitly submit them

The specific information available depends on your account and IFSC's responses.

## Where information goes

The app sends OAuth, profile, enrollment, schedule, and SIGAA page requests directly from your
device to IFSC authentication (`autenticador.ifsc.edu.br`), the Meu IFSC API
(`sigaaws.ifsc.edu.br`), and SIGAA (`sigaa.ifsc.edu.br`) through a hidden WebView. It does not use a
developer-operated server.

While a session is stored on Android, a background job may call the same IFSC profile, enrollment,
and schedule endpoints about every 30 minutes to refresh launcher widgets; it may also refresh and
save the OAuth session. On Android 16 or later, an operating-system App Function can make similar
IFSC requests when invoked to provide your weekly schedule. The App Function is read-only: it uses
the currently stored session and does not refresh tokens or change app data.

On Android, the app also contacts GitHub Releases for update metadata and APK downloads. GitHub
receives normal network request metadata such as IP address, user agent, and timing; the app does
not send account data to GitHub.

Links you open from news, quizzes, or attachments are handed to an external browser or app, whose
provider controls subsequent processing. The project contains no analytics or advertising
integration. IFSC controls its own processing and retention after it receives requests; consult
IFSC's policies for those practices.

## Storage on your device

- The app stores the OAuth session in app preferences (`session_json`) so it can restore your
  session. These access and refresh tokens are not stored through the app's secure-storage plugin.
- After a successful sign-in, the app stores the username and password for SIGAA linking in the
  platform secure-storage facility (Android Keystore or iOS Keychain). On iOS, newly saved
  credentials use a this-device-only Keychain accessibility class; credentials saved by older
  builds may keep their earlier accessibility setting until they are saved or removed again.
  If that secure storage cannot be read temporarily, the app treats it as a retryable error and
  keeps the stored session, credentials, link ownership, and pending deletion state unchanged.
- App preferences also hold the SIGAA link flag and photo URL, theme and language settings, widget
  owner metadata (hashes derived from the session record), update metadata (last check time, ETag,
  cached manifest, and skipped version), and launcher-widget schedule snapshots. On iOS, widget
  snapshots are stored in App Group `group.spigaa.spigaa`. On Android, the App Function can read the
  stored session from app preferences, and launcher-widget providers read the widget stores.
- A widget may show your name, class names, times, and locations on the home screen. If a
  background refresh fails, the cached schedule can remain marked as offline instead of being
  deleted.
- The SIGAA WebView maintains provider session cookies while linked. Logout explicitly attempts to
  clear those cookies and detaches the WebView; the app does not separately clear WebView HTTP cache
  or local storage. Cached pages containing SIGAA view state are not persisted, and the in-memory
  page cache is cleared on logout.
- Downloaded attachments are cached app-privately and, on Android, are also published to public
  Downloads; on iOS they are stored in the app's Documents folder, which is exposed through
  Files/File Sharing. Logout does not delete these files.
- Files you select for task delivery are read locally. On iOS, selected HEIC/MOV media may be
  converted to a temporary PNG/MP4 file in the app's temporary directory. Oversized conversions are
  deleted; successful conversions are not explicitly removed by the app.
- Update APKs are downloaded to the app's temporary/cache directory (`updates/`); older cached APKs
  are cleaned up when possible, and the operating system may clear that directory.

## Retention and deletion

Logging out removes the stored OAuth session and widget-owner metadata, attempts to replace widget
snapshots with a signed-out state, and clears WebView cookies before deleting the SIGAA link/photo
preferences and saved SIGAA credentials. If the saved session cannot be removed, the app reports
an error instead of a completed logout. If WebView cookies, link/photo preferences, or saved SIGAA
credentials cannot be deleted, the app does not report a completed logout and shows a retryable
cleanup error. Widget cleanup failures remain visible and can also be retried from the sign-in
screen.
Downloaded attachments are not removed by logout; delete them separately if desired.

On Android, cloud backups are disabled in the manifest, and the backup/data-extraction rules also
exclude app preferences, widget data, secure-storage preferences, and app-private downloads from
cloud backups and from device-to-device transfers. Cross-platform transfer to iOS is not separately
configured by the app.

On iOS, standard app preferences and App Group widget snapshots can be included in device/iCloud
backups because the platform does not provide a per-key backup exclusion for those stores.
Downloaded attachments in the File Sharing-enabled Documents folder can also be included in
device/iCloud backups. Temporary task media and update-cache files are not backed up. The classic
academic cache under Application Support is excluded from device/iCloud backups: its root and
account directories, lock files, snapshots, backups, and temporary/replacement files are marked
with the platform backup-exclusion resource value whenever cache storage is touched. A backup
taken before logout or uninstall may retain an older copy until the platform replaces or deletes it;
the app cannot delete platform backups. On iOS, Keychain items can persist after uninstall, and
items saved by older builds may also be restored from a backup.

Uninstalling or clearing app data is otherwise controlled by the operating system. Android public
Downloads files survive app uninstall, and the app cannot delete records held by IFSC.

## Contact

For questions or privacy concerns about this project, open an issue at
[github.com/SPIGAA/SPIGAA/issues](https://github.com/SPIGAA/SPIGAA/issues). Do not include
passwords, tokens, student IDs, grades, or screenshots containing account information in an issue.

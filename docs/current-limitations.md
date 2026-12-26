# Current limitations

- The app uses the first enrollment returned by the meu IFSC API; it does not provide an enrollment picker.
- The regular test suite is offline and uses synthetic fixtures. Live diagnostics under `tool/` are
  optional and require local `SIGAA_USERNAME` and `SIGAA_PASSWORD` environment variables.
- The SIGAA link depends on the provider's WebView session and network availability. Logout
  reports incomplete cleanup if it cannot clear the WebView cookies.
- The app-wide attendance summary opens each current class in sequence, so it can take longer on a
  slow connection; attendance is not cached for offline use.
- Android is the most complete target. Native launcher widgets are implemented on Android and iOS;
  Android App Functions and background widget refresh are not available on every Flutter target.
- The Android application ID and release signing configuration are development placeholders. The
  current project is not ready to produce a store-signed release.
- The privacy notice describes the current app; platform limits still apply, notably iOS backups of
  app preferences, App Group widget snapshots, and Keychain items, which the app cannot exclude. The
  classic academic cache directory is explicitly excluded from iOS device/iCloud backups.
- Push notifications are not implemented.

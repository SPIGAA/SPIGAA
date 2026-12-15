# Current limitations

- The app uses the first enrollment returned by the meu IFSC API; it does not provide an enrollment picker.
- The regular test suite is offline and uses synthetic fixtures. Live diagnostics under `tool/` are
  optional and require local `SIGAA_USERNAME` and `SIGAA_PASSWORD` environment variables.
- The SIGAA link depends on the provider's WebView session and network availability. Logout
  attempts to clear its cookies; platform cookie cleanup is best-effort.
- The app-wide attendance summary opens each current class in sequence, so it can take longer on a
  slow connection. A completed summary and each visited class attendance page are cached for offline
  reading; a class tab that has never been opened online has no local snapshot yet.
- Android is the most complete target. Native launcher widgets are implemented on Android and iOS;
  Android App Functions and background widget refresh are not available on every Flutter target.
- The Android application ID and release signing configuration are development placeholders. The
  current project is not ready to produce a store-signed release.
- The privacy notice is a project draft and should be reviewed before public distribution.
- Push notifications are not implemented.

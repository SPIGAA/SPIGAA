# Current limitations

- The app uses the first enrollment returned by the API; it does not provide an enrollment picker.
- The regular test suite is offline and uses synthetic fixtures. Live diagnostics under `tool/` are
  optional and require local `SIGAA_USERNAME` and `SIGAA_PASSWORD` environment variables.
- The classic-site link depends on the provider's WebView session and network availability. Logout
  attempts to clear its cookies; platform cookie cleanup is best-effort.
- Android is the most complete target. Android launcher widgets and App Functions are not available
  on every Flutter target; verify other targets before promising support.
- The Android application ID and release signing configuration are development placeholders. The
  current project is not ready to produce a store-signed release.
- The privacy notice is a project draft and should be reviewed before public distribution.
- Push notifications are not implemented.

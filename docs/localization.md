# Localization

The app currently supports Brazilian Portuguese (`pt`) and English (`en`). Portuguese is the ARB
template in `lib/l10n/app_pt.arb`; English strings are in `lib/l10n/app_en.arb`.

`l10n.yaml` configures Flutter's `gen-l10n`. Generated files in
`lib/l10n/generated/` are build output—edit the ARB files, not the generated Dart files.

To add or change strings:

1. Update the keys and placeholders in both ARB files.
2. Run `flutter gen-l10n`.
3. Run `flutter test` to check localization behavior and parity.

Widgets access strings through `context.l10n` (`lib/app/l10n.dart`). The launcher-widget snapshot
builder receives localized text as parameters because it has no `BuildContext`.

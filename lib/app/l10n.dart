import 'package:flutter/widgets.dart';
import 'package:material_ui/material_ui.dart' show GlobalMaterialLocalizations;

import 'package:spigaa/l10n/generated/app_localizations.dart';

export '../l10n/generated/app_localizations.dart';

/// Localization delegates for the app's `MaterialApp`.
///
/// The generated [AppLocalizations.localizationsDelegates] still wires the
/// legacy `flutter_localizations` Material and Cupertino delegates. Those only
/// provide the in-framework design-localization types, while the app builds
/// against `package:material_ui`, whose widgets look up the standalone
/// `MaterialLocalizations` and `CupertinoLocalizations` types.
///
/// [GlobalMaterialLocalizations.delegates] bundles the Material, Cupertino, and
/// Widgets delegates from the standalone packages.
const List<LocalizationsDelegate<dynamic>> appLocalizationsDelegates =
    <LocalizationsDelegate<dynamic>>[
      AppLocalizations.delegate,
      ...GlobalMaterialLocalizations.delegates,
    ];

/// Convenience accessor for the localizations of the current locale.
extension AppL10n on BuildContext {
  AppLocalizations get l10n => AppLocalizations.of(this);
}

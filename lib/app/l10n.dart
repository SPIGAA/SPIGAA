import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/widgets.dart';
import 'package:material_ui/material_ui.dart' show GlobalMaterialLocalizations;

import 'package:spigaa/domain/classic_sync_progress.dart';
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

/// Loads localizations for the device locale outside a widget tree (for
/// example in a background worker formatting notification text).
Future<AppLocalizations> loadAppLocalizations({List<Locale>? preferredLocales}) {
  final locale = basicLocaleListResolution(
    preferredLocales ?? PlatformDispatcher.instance.locales,
    AppLocalizations.supportedLocales,
  );
  return AppLocalizations.delegate.load(locale);
}

/// User-visible progress text shared by the Flutter UI and the Android
/// foreground notification. Never includes course names or student data.
extension ClassicSyncProgressL10n on AppLocalizations {
  String classicSyncProgressMessage(ClassicSyncProgress progress) {
    switch (progress.stage) {
      case ClassicSyncProgressStage.preparing:
        return classicSyncProgressPreparing;
      case ClassicSyncProgressStage.loadingCourses:
        return classicSyncProgressCourses;
      case ClassicSyncProgressStage.loadingGrades:
        if (progress.isDeterminate) {
          return classicSyncProgressGrades(
            progress.completed!,
            progress.total!,
          );
        }
        return classicSyncProgressGradesUnknown;
      case ClassicSyncProgressStage.loadingSummary:
        return classicSyncProgressSummary;
      case ClassicSyncProgressStage.loadingNews:
        return classicSyncProgressNews;
      case ClassicSyncProgressStage.loadingActivities:
        return classicSyncProgressActivities;
      case ClassicSyncProgressStage.finalizing:
        return classicSyncProgressFinalizing;
    }
  }
}

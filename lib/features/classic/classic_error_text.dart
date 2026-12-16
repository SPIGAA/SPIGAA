/// Maps SIGAA failures to localized user-facing text.
///
/// Pure-Dart helper (takes the localization object as an argument, no
/// BuildContext), so widget tests can assert wording in both locales.
library;

import 'package:spigaa/data/classic/classic_errors.dart';
import 'package:spigaa/l10n/generated/app_localizations.dart';

/// One wording per failure class:
/// - expired session → prompt to link again;
/// - everything else (timeout, unexpected markup, network) → generic retry.
String classicErrorText(Object error, AppLocalizations l10n) {
  if (error is ClassicNeedsRelinkException) return l10n.classicRelinkNeeded;
  return l10n.classicFetchError;
}

/// Whether the failure needs the link flow instead of a plain retry.
bool classicNeedsRelink(Object error) => error is ClassicNeedsRelinkException;

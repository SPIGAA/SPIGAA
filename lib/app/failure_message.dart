import 'package:spigaa/data/services.dart';
import 'package:spigaa/app/l10n.dart';

/// Maps a structured [AuthFailure] to a localized, user-facing message.
///
/// The date layer reports a machine-readable [AuthFailure]; the wording lives
/// here so it follows the active locale instead of being baked into `services`.
extension AuthFailureL10n on AppLocalizations {
  String messageFor(AuthFailure kind) => switch (kind) {
    AuthFailure.network => authNetwork,
    AuthFailure.unreachable => authUnreachable,
    AuthFailure.timeout => authTimeout,
    AuthFailure.tls => authTls,
    AuthFailure.badCredentials => authBadCredentials,
    AuthFailure.session => authSession,
    AuthFailure.oauth => authOauth,
    AuthFailure.server => authServer,
    AuthFailure.api => authApi,
    AuthFailure.sessionExpired => authSessionExpired,
    AuthFailure.unknown => authUnknown,
  };
}

/// Failures raised while fetching or parsing SIGAA pages.
///
/// Pure Dart (no Flutter imports) so parsers and orchestration can be unit
/// tested without a WebView.
library;

/// Base class: anything that went wrong talking to SIGAA.
class ClassicException implements Exception {
  const ClassicException(this.message);

  final String message;

  @override
  String toString() => 'ClassicException: $message';
}

/// The HTML didn't match what the parsers expect (site changed, wrong page).
class ClassicFormatException extends ClassicException {
  const ClassicFormatException(super.message);
}

/// SIGAA answered a JSF command with a different class's page. Retrying the
/// class open and submenu once is safe; accepting that response would mix up
/// subjects and grades.
class ClassicWrongCourseException extends ClassicFormatException {
  const ClassicWrongCourseException(super.message);
}

/// The side menu has no entry for that label — some courseSections simply don't
/// show a section (e.g. no "Tarefas" menu yet). Callers treat it as an
/// empty result, never as a failure.
class ClassicSubmenuAbsentException extends ClassicFormatException {
  const ClassicSubmenuAbsentException(super.message);
}

/// The session is gone (`expirada.jsp`, login page) — run the link flow
/// again with the stored credentials.
class ClassicNeedsRelinkException extends ClassicException {
  const ClassicNeedsRelinkException() : super('SIGAA session expired');
}

/// A resource has no local snapshot and the app is intentionally running
/// without its SIGAA transport. It is distinct from an expired session: the
/// user can retry after reconnecting, without being asked to relink.
class ClassicOfflineCacheMissException extends ClassicException {
  const ClassicOfflineCacheMissException()
    : super('No saved SIGAA data is available for this section while offline');
}

/// A request or the WebView warm-up didn't complete in time.
class ClassicTimeoutException extends ClassicException {
  const ClassicTimeoutException() : super('SIGAA request timed out');
}

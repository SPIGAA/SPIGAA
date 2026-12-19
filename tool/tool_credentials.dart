import 'dart:io';

import 'package:spigaa/data/services.dart';

/// Live diagnostic tools require credentials to be supplied locally, never
/// embedded in source or checked into the repository.
///
/// Match LoginScreen: trim the username, but preserve the password verbatim.
Future<Session> loginUsingEnvironmentCredentials(AuthService auth) {
  final username = Platform.environment['SIGAA_USERNAME']?.trim();
  final password = Platform.environment['SIGAA_PASSWORD'];
  if (username == null ||
      username.isEmpty ||
      password == null ||
      password.isEmpty) {
    throw StateError(
      'Set SIGAA_USERNAME and SIGAA_PASSWORD in the local environment to run '
      'this live diagnostic.',
    );
  }
  return auth.login(username, password);
}

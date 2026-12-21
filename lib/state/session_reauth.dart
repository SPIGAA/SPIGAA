/// Automatic reauthentication of the primary meu IFSC session using saved
/// account credentials.
///
/// This is shared by the foreground session coordinator and background
/// workers. It never switches accounts: the current persisted session record
/// must be bound to the same username as the saved credentials, and the write
/// only replaces that exact record under [SessionRecordStore.exclusive].
library;

import 'package:http/http.dart' as http;
import 'package:spigaa/data/auth_failures.dart';
import 'package:spigaa/data/auth_service.dart';
import 'package:spigaa/data/session.dart';
import 'package:spigaa/data/session_record_store.dart';
import 'package:spigaa/state/classic_credentials.dart';

/// Logs in again with saved credentials and replaces [expectedRecord] with the
/// renewed session.
///
/// Throws [AuthException] with:
/// - [AuthFailure.badCredentials] when the saved password is rejected;
/// - [AuthFailure.sessionExpired] when the saved credentials are missing or no
///   longer belong to [expectedRecord] (logout, account switch, stale binding);
/// - the underlying transient failure kind for network/server errors.
///
/// A transient failure leaves the persisted session and credentials untouched.
Future<Session> reauthenticateSavedSession({
  required String expectedRecord,
  AuthService? auth,
  http.Client? client,
  ClassicCredentialsStore? credentialsStore,
  bool Function()? isCurrent,
}) async {
  void requireCurrent(String cause) {
    if (isCurrent != null && !isCurrent()) {
      throw AuthException(
        friendlyMessage(AuthFailure.sessionExpired),
        kind: AuthFailure.sessionExpired,
        hop: 'reauth binding',
        cause: cause,
      );
    }
  }

  requireCurrent('session superseded before reauthentication');
  // Detect a concurrent logout/account switch/refresh and require a durable
  // session-account binding before touching secure storage, so a superseded
  // restore can follow the newer session record and stale credentials left by
  // an interrupted logout never look authorized.
  final boundUsername = await SessionRecordStore.exclusive((prefs) async {
    final current = prefs.getString(sessionRecordKey);
    if (current != expectedRecord || parseSessionRecord(current) == null) {
      return null;
    }
    return sessionAccountForRecord(prefs, current);
  });
  if (boundUsername == null) {
    throw AuthException(
      friendlyMessage(AuthFailure.sessionExpired),
      kind: AuthFailure.sessionExpired,
      hop: 'reauth binding',
      cause: 'session changed or account binding missing',
    );
  }

  ClassicCredentials? credentials;
  try {
    credentials = await (credentialsStore ?? ClassicCredentialsStore()).read();
  } catch (error) {
    throw AuthException(
      'Saved credentials are temporarily unavailable.',
      kind: AuthFailure.unknown,
      hop: 'reauth credentials',
      cause: error.runtimeType.toString(),
    );
  }
  if (credentials == null) {
    throw AuthException(
      friendlyMessage(AuthFailure.sessionExpired),
      kind: AuthFailure.sessionExpired,
      hop: 'reauth credentials',
      cause: 'missing saved credentials',
    );
  }

  final username = credentials.username;
  final password = credentials.password;
  if (username != boundUsername) {
    throw AuthException(
      friendlyMessage(AuthFailure.sessionExpired),
      kind: AuthFailure.sessionExpired,
      hop: 'reauth binding',
      cause: 'saved credentials do not match session account',
    );
  }

  requireCurrent('session superseded while reading credentials');
  // Network login stays outside the file lock so logout, restore, and widget
  // publication are not blocked behind a slow auth request.
  final renewed = await (auth ?? AuthService(client: client)).login(username, password);
  requireCurrent('session superseded during login');
  final nextRecord = sessionRecordFor(renewed);

  return SessionRecordStore.exclusive((prefs) async {
    requireCurrent('session superseded before commit');
    final current = prefs.getString(sessionRecordKey);
    if (current == null ||
        current != expectedRecord ||
        parseSessionRecord(current) == null ||
        sessionAccountForRecord(prefs, current) != username) {
      throw AuthException(
        friendlyMessage(AuthFailure.sessionExpired),
        kind: AuthFailure.sessionExpired,
        hop: 'reauth commit',
        cause: 'session changed during login',
      );
    }
    final previousRecord = current;

    await repairSessionOwnerTransfer(prefs, storedRecord: previousRecord);
    // Bind the next record before publishing it. If the process dies between
    // these writes, the old record no longer matches the binding and automatic
    // reauthentication fails closed instead of authorizing a stale session.
    final bindingWrote = await writeSessionAccountBinding(
      prefs,
      nextRecord,
      username,
    );
    if (!bindingWrote) {
      throw StateError('The session account binding could not be saved.');
    }
    try {
      await prepareSessionOwnerTransfer(
        prefs,
        previousRecord: previousRecord,
        nextRecord: nextRecord,
      );
      final wrote = await prefs.setString(sessionRecordKey, nextRecord);
      if (!wrote) {
        await prefs.reload();
        if (prefs.getString(sessionRecordKey) != nextRecord) {
          throw StateError('The reauthenticated session could not be saved.');
        }
      }
    } catch (_) {
      // If the old record is still published, restore its binding so a later
      // attempt can retry without requiring a fresh manual sign-in.
      if (prefs.getString(sessionRecordKey) == previousRecord) {
        await writeSessionAccountBinding(prefs, previousRecord, username);
      }
      rethrow;
    }
    await repairSessionOwnerTransfer(prefs, storedRecord: nextRecord);
    if (prefs.getString(sessionRecordKey) != nextRecord) {
      throw StateError('The session record changed while it was saved.');
    }
    return renewed;
  });
}

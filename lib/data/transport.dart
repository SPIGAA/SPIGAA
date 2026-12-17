/// Transport wrapper: logs the hop, applies a timeout and classifies failures.
///
/// Pure Dart on purpose: no Flutter import, so `tool/` scripts can reuse it.
library;

import 'dart:async';

import 'package:http/http.dart' as http;

import 'package:spigaa/data/auth_failures.dart';
import 'package:spigaa/data/logging.dart';

/// Sends [run], tagging it with [hop] for logcat and translating any transport
/// exception into an [AuthException] carrying the classified [AuthFailure].
Future<http.Response> timedSend(
  Future<http.Response> Function() run, {
  required String hop,
  Duration timeout = const Duration(seconds: 20),
}) async {
  final stopwatch = Stopwatch()..start();
  try {
    final response = await run().timeout(timeout);
    authLog(
      '$hop -> HTTP ${response.statusCode} (${stopwatch.elapsedMilliseconds} ms)',
    );
    return response;
  } on AuthException {
    rethrow;
  } catch (e) {
    final kind = classifyTransport(e);
    final errorType = e.runtimeType.toString();
    authLog('$hop -> FAILED [${kind.name}] ($errorType)');
    throw AuthException(
      friendlyMessage(kind, hop: hop),
      kind: kind,
      hop: hop,
      cause: errorType,
    );
  }
}

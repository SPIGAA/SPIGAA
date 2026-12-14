// A SharedPreferences platform store that can reject one write and records
// which keys reached the durable backend.
//
// Used to exercise the real `SharedPreferences.setString() == false` path in
// AccountStore.save() and to observe whether a flow writes a specific key.

import 'dart:async';

// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/types.dart';

/// Wraps [delegate] and can fail a single string write.
class InspectablePreferencesStore extends SharedPreferencesStorePlatform {
  /// Creates a wrapper around [delegate].
  InspectablePreferencesStore(this.delegate);

  /// The store that receives every accepted operation.
  final SharedPreferencesStorePlatform delegate;

  /// When true, the next `setValue('String', ...)` returns false without
  /// reaching [delegate], mirroring a platform persistence failure.
  bool failNextStringWrite = false;

  /// When set, the next `setValue('String', ...)` waits for this gate before
  /// reaching [delegate]. Used to hold a save in flight while another
  /// mutation runs.
  Completer<void>? blockNextStringWrite;

  /// Completes when a held string write is about to wait on its gate.
  Completer<void>? stringWriteStarted;

  /// When true, the held string write returns false after its gate opens.
  bool failBlockedStringWrite = false;

  /// Keys that reached [delegate] through [setValue], in order.
  final List<String> writtenKeys = <String>[];

  @override
  Future<bool> setValue(String valueType, String key, Object value) async {
    if (valueType == 'String') {
      final gate = blockNextStringWrite;
      if (gate != null) {
        blockNextStringWrite = null;
        final started = stringWriteStarted;
        if (started != null && !started.isCompleted) started.complete();
        await gate.future;
        if (failBlockedStringWrite) {
          failBlockedStringWrite = false;
          return false;
        }
      }
      if (failNextStringWrite) {
        failNextStringWrite = false;
        return false;
      }
    }
    writtenKeys.add(key);
    return delegate.setValue(valueType, key, value);
  }

  @override
  Future<bool> remove(String key) => delegate.remove(key);

  @override
  Future<bool> clear() => delegate.clear();

  @override
  Future<bool> clearWithParameters(ClearParameters parameters) =>
      delegate.clearWithParameters(parameters);

  @override
  Future<Map<String, Object>> getAll() => delegate.getAll();

  @override
  Future<Map<String, Object>> getAllWithParameters(
    GetAllParameters parameters,
  ) => delegate.getAllWithParameters(parameters);
}

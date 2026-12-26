/// Android battery-optimization exemption bridge.
///
/// Requesting the exemption is strictly opt-in: the user initiates it from the
/// SIGAA profile card. Login, restore, and background scheduling never open
/// the system prompt; normal WorkManager scheduling works without the
/// exemption, and declining leaves it untouched.
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Method channel handled by `MainActivity`.
const String backgroundExecutionChannelName = 'spigaa/background_execution';

/// Native battery-optimization exemption operations.
abstract interface class BackgroundExecutionPermissionClient {
  /// `null` when the platform cannot answer (for example a test host).
  Future<bool?> isIgnoringBatteryOptimizations();

  /// Whether the Android prompt/settings screen was opened.
  Future<bool> requestIgnoreBatteryOptimizations();
}

class MethodChannelBackgroundExecutionPermissionClient
    implements BackgroundExecutionPermissionClient {
  const MethodChannelBackgroundExecutionPermissionClient([
    this.channel = const MethodChannel(backgroundExecutionChannelName),
  ]);

  final MethodChannel channel;

  @override
  Future<bool?> isIgnoringBatteryOptimizations() async {
    try {
      return await channel.invokeMethod<bool>('isIgnoringBatteryOptimizations');
    } catch (error) {
      _log('isIgnoringBatteryOptimizations', error);
      return null;
    }
  }

  @override
  Future<bool> requestIgnoreBatteryOptimizations() async {
    try {
      return await channel.invokeMethod<bool>(
            'requestIgnoreBatteryOptimizations',
          ) ??
          false;
    } catch (error) {
      _log('requestIgnoreBatteryOptimizations', error);
      return false;
    }
  }

  void _log(String method, Object error) {
    if (kDebugMode) {
      debugPrint('[spigaa/background] $method failed: ${error.runtimeType}');
    }
  }
}

/// Whether Android currently lets the app run background work unrestricted.
///
/// `null` means the platform could not answer (non-Android or a missing
/// bridge); callers must not prompt in that case.
Future<bool?> isBackgroundExecutionAllowed({
  BackgroundExecutionPermissionClient? client,
  TargetPlatform? platform,
}) async {
  final target = platform ?? defaultTargetPlatform;
  if (target != TargetPlatform.android) return null;
  return (client ?? const MethodChannelBackgroundExecutionPermissionClient())
      .isIgnoringBatteryOptimizations();
}

/// Opens Android's battery-optimization exemption request.
///
/// Call only from an explicit user action. Best-effort: a missing bridge, a
/// denied permission, or the user closing the dialog all report `false`
/// without throwing.
Future<bool> requestBackgroundExecutionPermission({
  BackgroundExecutionPermissionClient? client,
  TargetPlatform? platform,
}) async {
  final target = platform ?? defaultTargetPlatform;
  if (target != TargetPlatform.android) return false;
  return (client ?? const MethodChannelBackgroundExecutionPermissionClient())
      .requestIgnoreBatteryOptimizations();
}

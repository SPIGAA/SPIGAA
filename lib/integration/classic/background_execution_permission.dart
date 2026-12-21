/// Android "run in the background at all times" bridge.
///
/// Smartwatch-style companion apps ask Android to exempt them from battery
/// optimization so periodic background work keeps running. The classic cache
/// scheduler asks once automatically, while the SIGAA profile card keeps a
/// manual entry point for users who declined the first prompt.
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Method channel handled by `MainActivity`.
const String backgroundExecutionChannelName = 'spigaa/background_execution';

/// Records that the one-time system prompt was already shown on this install.
const String backgroundExecutionPromptedKey = 'background_execution_prompted';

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
/// Best-effort: a missing bridge, a denied permission, or the user closing the
/// dialog all report `false` without throwing.
Future<bool> requestBackgroundExecutionPermission({
  BackgroundExecutionPermissionClient? client,
  TargetPlatform? platform,
}) async {
  final target = platform ?? defaultTargetPlatform;
  if (target != TargetPlatform.android) return false;
  return (client ?? const MethodChannelBackgroundExecutionPermissionClient())
      .requestIgnoreBatteryOptimizations();
}

/// Asks Android for the battery-optimization exemption at most once per
/// install, and only while the app is not exempt yet.
///
/// Returns `true` when the app is already exempt or the request was opened.
Future<bool> promptBackgroundExecutionOnce({
  BackgroundExecutionPermissionClient? client,
  TargetPlatform? platform,
}) async {
  final allowed = await isBackgroundExecutionAllowed(
    client: client,
    platform: platform,
  );
  if (allowed == null || allowed) return allowed ?? false;
  try {
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getBool(backgroundExecutionPromptedKey) == true) return false;
    // Mark before opening the system dialog so an early return or a crash
    // cannot make the next app start prompt again.
    if (!await prefs.setBool(backgroundExecutionPromptedKey, true)) {
      return false;
    }
  } catch (error) {
    if (kDebugMode) {
      debugPrint(
        '[spigaa/background] prompt bookkeeping failed: '
        '${error.runtimeType}',
      );
    }
    return false;
  }
  return requestBackgroundExecutionPermission(client: client, platform: platform);
}

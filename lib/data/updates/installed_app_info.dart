import 'package:flutter/services.dart';

class InstalledAppInfo {
  const InstalledAppInfo({
    required this.packageName,
    required this.versionName,
    required this.versionCode,
  });

  final String packageName;
  final String versionName;
  final int versionCode;

  static const _channel = MethodChannel('spigaa/apk_installer');

  static Future<InstalledAppInfo> current() async {
    final result = await _channel.invokeMapMethod<String, Object?>(
      'getInstalledInfo',
    );
    if (result == null) {
      throw PlatformException(
        code: 'NO_INFO',
        message: 'No installed app info.',
      );
    }
    return InstalledAppInfo(
      packageName: (result['packageName'] as String?) ?? '',
      versionName: (result['versionName'] as String?) ?? '',
      versionCode: (result['versionCode'] as num?)?.toInt() ?? 0,
    );
  }

  /// ABI names supported by the device, most preferred first.
  static Future<List<String>> supportedAbis() async {
    final result = await _channel.invokeListMethod<String>('getSupportedAbis');
    return result ?? const [];
  }
}

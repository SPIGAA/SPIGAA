import 'package:flutter/services.dart';

class ApkInstaller {
  const ApkInstaller({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('spigaa/apk_installer');

  final MethodChannel _channel;

  Future<bool> canInstallPackages() async {
    final result = await _channel.invokeMethod<bool>('canInstallPackages');
    return result ?? false;
  }

  Future<void> openInstallSettings() async {
    await _channel.invokeMethod<void>('openInstallSettings');
  }

  Future<void> install(String path) async {
    await _channel.invokeMethod<void>('install', {'path': path});
  }
}

class ApkInstallException implements Exception {
  const ApkInstallException(this.code, [this.message]);

  final String code;
  final String? message;

  @override
  String toString() => message == null ? code : '$code: $message';
}

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

import 'package:spigaa/data/logging.dart';

import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:spigaa/core/update_config.dart';
import 'package:spigaa/data/updates/apk_installer.dart';
import 'package:spigaa/data/updates/github_release_client.dart';
import 'package:spigaa/data/updates/installed_app_info.dart';
import 'package:spigaa/data/updates/update_manifest.dart';

enum UpdateServiceError {
  network,
  invalidManifest,
  unsupported,
  checksum,
  storage,
  installPermission,
  installFailed,
  unknown,
}

class UpdateServiceException implements Exception {
  const UpdateServiceException(this.error, [this.detail]);

  final UpdateServiceError error;
  final String? detail;

  @override
  String toString() => detail == null ? error.name : '${error.name}: $detail';
}

class UpdateCheckOutcome {
  const UpdateCheckOutcome._({
    required this.manifest,
    required this.upToDate,
    required this.skipped,
    required this.apk,
  });

  const UpdateCheckOutcome.upToDate()
    : this._(manifest: null, upToDate: true, skipped: false, apk: null);
  const UpdateCheckOutcome.skipped(UpdateManifest manifest, UpdateApk apk)
    : this._(manifest: manifest, upToDate: false, skipped: true, apk: apk);
  const UpdateCheckOutcome.available(UpdateManifest manifest, UpdateApk apk)
    : this._(manifest: manifest, upToDate: false, skipped: false, apk: apk);

  final UpdateManifest? manifest;
  final bool upToDate;
  final bool skipped;

  /// The APK selected for this device's ABI, when an update exists.
  final UpdateApk? apk;
}

typedef UpdateProgressCallback = void Function(int received, int total);

class UpdateService {
  UpdateService({
    Uri? manifestUrl,
    http.Client? client,
    http.Client Function()? downloadClientFactory,
    GithubReleaseClient? releaseClient,
    ApkInstaller? installer,
    Future<InstalledAppInfo> Function()? installedAppInfo,
    Future<List<String>> Function()? supportedAbis,
    Future<Directory> Function()? cacheDirectory,
    Future<SharedPreferences> Function()? prefs,
    DateTime Function()? now,
  }) : _releaseClient =
           releaseClient ??
           GithubReleaseClient(
             manifestUrl:
                 manifestUrl ?? Uri.parse(UpdateConfig.effectiveManifestUrl),
             client: client,
           ),
       _downloadClientFactory =
           downloadClientFactory ??
           (client != null ? () => client : http.Client.new),
       _installer = installer ?? const ApkInstaller(),
       _installedAppInfo = installedAppInfo ?? InstalledAppInfo.current,
       _supportedAbis = supportedAbis ?? InstalledAppInfo.supportedAbis,
       _cacheDirectory = cacheDirectory ?? getTemporaryDirectory,
       _prefs = prefs ?? SharedPreferences.getInstance,
       _now = now ?? DateTime.now;

  final GithubReleaseClient _releaseClient;
  final http.Client Function() _downloadClientFactory;
  final ApkInstaller _installer;
  final Future<InstalledAppInfo> Function() _installedAppInfo;
  final Future<List<String>> Function() _supportedAbis;
  final Future<Directory> Function() _cacheDirectory;
  final Future<SharedPreferences> Function() _prefs;
  final DateTime Function() _now;

  /// Preference order used when the platform cannot report supported ABIs.
  static const defaultAbis = ['arm64-v8a', 'armeabi-v7a', 'x86_64'];

  static const lastCheckAtKey = 'update.lastCheckAt';
  static const skippedVersionCodeKey = 'update.skippedVersionCode';
  static const etagKey = 'update.etag';
  static const cachedManifestKey = 'update.cachedManifest';

  Future<bool> shouldCheck({bool manual = false}) async {
    if (!UpdateConfig.supported) return false;
    if (manual) return true;
    try {
      final prefs = await _prefs();
      final last = prefs.getInt(lastCheckAtKey);
      if (last == null) return true;
      final lastAt = DateTime.fromMillisecondsSinceEpoch(last);
      return _now().difference(lastAt) >= UpdateConfig.checkInterval;
    } catch (_) {
      return false;
    }
  }

  Future<UpdateCheckOutcome> checkForUpdate({bool manual = false}) async {
    appLog(
      'UpdateService.checkForUpdate: manual=$manual, supported=${UpdateConfig.supported}',
    );
    if (!UpdateConfig.supported) {
      throw const UpdateServiceException(UpdateServiceError.unsupported);
    }

    // Reject an unexpected manifest host/channel before any network request.
    try {
      UpdateConfig.validateManifestUri(_releaseClient.manifestUrl);
    } on StateError catch (e) {
      throw UpdateServiceException(
        UpdateServiceError.invalidManifest,
        e.message,
      );
    }

    final prefs = await _prefs();
    final current = await _installedAppInfo();
    final etag = prefs.getString(etagKey);

    UpdateManifest manifest;
    try {
      final result = await _releaseClient.fetchManifest(etag: etag);
      if (result.notModified) {
        final cached = prefs.getString(cachedManifestKey);
        if (cached == null) {
          return const UpdateCheckOutcome.upToDate();
        }
        manifest = UpdateManifest.fromJson(
          (jsonDecode(cached) as Map).cast<String, Object?>(),
        );
      } else {
        manifest = result.manifest!;
        await _storeManifest(prefs, manifest, result.etag);
      }
      await prefs.setInt(lastCheckAtKey, _now().millisecondsSinceEpoch);
    } on FormatException catch (e) {
      throw UpdateServiceException(UpdateServiceError.invalidManifest, '$e');
    } on UpdateCheckException catch (e) {
      throw UpdateServiceException(UpdateServiceError.network, '$e');
    } on TimeoutException catch (e) {
      throw UpdateServiceException(UpdateServiceError.network, '$e');
    } on SocketException catch (e) {
      throw UpdateServiceException(UpdateServiceError.network, '$e');
    } on http.ClientException catch (e) {
      throw UpdateServiceException(UpdateServiceError.network, '$e');
    }

    if (manifest.applicationId != current.packageName) {
      throw const UpdateServiceException(
        UpdateServiceError.invalidManifest,
        'Manifest applicationId does not match installed app.',
      );
    }

    // Select the APK for this device's ABI and compare its versionCode.
    final abis = await _deviceAbis();
    final selectedApk = manifest.apkForAbiOrNull(abis);
    if (selectedApk == null) {
      throw UpdateServiceException(
        UpdateServiceError.invalidManifest,
        'Manifest has no APK compatible with this device (${abis.join(', ')}).',
      );
    }
    if (selectedApk.versionCode <= current.versionCode) {
      return const UpdateCheckOutcome.upToDate();
    }

    final skipped = prefs.getInt(skippedVersionCodeKey);
    if (!manual && skipped == selectedApk.versionCode) {
      return UpdateCheckOutcome.skipped(manifest, selectedApk);
    }
    return UpdateCheckOutcome.available(manifest, selectedApk);
  }

  Future<void> _storeManifest(
    SharedPreferences prefs,
    UpdateManifest manifest,
    String? etag,
  ) async {
    await prefs.setString(
      cachedManifestKey,
      jsonEncode({
        'schemaVersion': manifest.schemaVersion,
        'applicationId': manifest.applicationId,
        'versionName': manifest.versionName,
        'versionCode': manifest.versionCode,
        'minSdk': manifest.minSdk,
        'apks': manifest.apks
            .map(
              (a) => {
                'abi': a.abi,
                'name': a.name,
                'url': a.url.toString(),
                'size': a.size,
                'sha256': a.sha256,
                'versionCode': a.versionCode,
              },
            )
            .toList(),
        'releaseUrl': manifest.releaseUrl,
        'notes': manifest.notes,
        'sourceCommit': manifest.sourceCommit,
      }),
    );
    if (etag != null) {
      await prefs.setString(etagKey, etag);
    }
  }

  Future<void> skipVersion(int versionCode) async {
    final prefs = await _prefs();
    await prefs.setInt(skippedVersionCodeKey, versionCode);
  }

  Future<void> clearSkippedVersion() async {
    final prefs = await _prefs();
    await prefs.remove(skippedVersionCodeKey);
  }

  Future<File> downloadUpdate(
    UpdateManifest manifest, {
    UpdateProgressCallback? onProgress,
    bool Function()? isCancelled,
    List<String>? supportedAbis,
  }) async {
    final abis = supportedAbis ?? await _deviceAbis();
    final apk = manifest.apkForAbiOrNull(abis);
    if (apk == null) {
      throw UpdateServiceException(
        UpdateServiceError.invalidManifest,
        'Manifest has no APK compatible with this device (${abis.join(', ')}).',
      );
    }
    appLog(
      'UpdateService.downloadUpdate: selected ABI=${apk.abi}, size=${apk.size}, versionCode=${apk.versionCode}',
    );
    try {
      return await _downloadApk(apk, onProgress, isCancelled);
    } on UpdateServiceException catch (e) {
      // Fixed APK names can be replaced before the new manifest is published.
      // If the bytes no longer match the manifest we already have, refresh the
      // manifest once and retry only when it points at different bytes. A
      // persistent mismatch still fails and is never installed.
      if (isCancelled?.call() == true || !_isTransitionError(e)) rethrow;
      appLog(
        'UpdateService.downloadUpdate: transition error (${e.error}, ${e.detail}); refreshing manifest',
      );
      final refreshed = await _refreshManifestForDownload(abis, apk);
      if (refreshed == null) rethrow;
      appLog(
        'UpdateService.downloadUpdate: retrying with refreshed ABI=${refreshed.abi}, '
        'versionCode=${refreshed.versionCode}',
      );
      return await _downloadApk(refreshed, onProgress, isCancelled);
    }
  }

  /// Downloads and verifies one specific manifest APK.
  Future<File> _downloadApk(
    UpdateApk apk,
    UpdateProgressCallback? onProgress,
    bool Function()? isCancelled,
  ) async {
    if (apk.size > UpdateConfig.maxDownloadBytes) {
      throw const UpdateServiceException(
        UpdateServiceError.invalidManifest,
        'APK exceeds maximum allowed size.',
      );
    }

    final dir = Directory('${(await _cacheDirectory()).path}/updates');
    await dir.create(recursive: true);
    // Use the per-ABI versionCode for the cache filename to avoid conflicts
    final part = File('${dir.path}/${apk.versionCode}.apk.part');
    final target = File('${dir.path}/spigaa-${apk.versionCode}.apk');
    if (target.existsSync()) target.deleteSync();
    if (part.existsSync()) part.deleteSync();

    final client = _downloadClientFactory();
    try {
      final request = http.Request('GET', apk.url);
      request.headers['User-Agent'] = 'SPIGAA-Updater';
      final response = await client
          .send(request)
          .timeout(const Duration(seconds: 30));
      if (response.statusCode != 200) {
        throw UpdateServiceException(
          UpdateServiceError.network,
          'Download failed: ${response.statusCode}',
        );
      }

      final contentLength = response.contentLength ?? apk.size;
      final sink = part.openWrite();
      var received = 0;
      final digestOutput = AccumulatorSink<Digest>();
      final digestInput = sha256.startChunkedConversion(digestOutput);
      try {
        await for (final chunk in response.stream) {
          if (isCancelled?.call() == true) {
            throw const UpdateServiceException(
              UpdateServiceError.unknown,
              'cancelled',
            );
          }
          received += chunk.length;
          if (received > UpdateConfig.maxDownloadBytes) {
            throw const UpdateServiceException(
              UpdateServiceError.invalidManifest,
              'APK exceeds maximum allowed size.',
            );
          }
          sink.add(chunk);
          digestInput.add(chunk);
          onProgress?.call(received, contentLength);
        }
      } finally {
        digestInput.close();
        await sink.close();
      }

      if (apk.size > 0 && received != apk.size) {
        await _safeDelete(part);
        throw const UpdateServiceException(
          UpdateServiceError.checksum,
          'Downloaded size does not match manifest.',
        );
      }
      final digest = digestOutput.events.single.toString();
      if (digest != apk.sha256.toLowerCase()) {
        await _safeDelete(part);
        throw const UpdateServiceException(
          UpdateServiceError.checksum,
          'SHA-256 verification failed.',
        );
      }

      await part.rename(target.path);
      return target;
    } on UpdateServiceException {
      await _safeDelete(part);
      rethrow;
    } on TimeoutException catch (e) {
      await _safeDelete(part);
      throw UpdateServiceException(UpdateServiceError.network, '$e');
    } on SocketException catch (e) {
      await _safeDelete(part);
      throw UpdateServiceException(UpdateServiceError.network, '$e');
    } on http.ClientException catch (e) {
      await _safeDelete(part);
      throw UpdateServiceException(UpdateServiceError.network, '$e');
    } on FileSystemException catch (e) {
      await _safeDelete(part);
      throw UpdateServiceException(UpdateServiceError.storage, '$e');
    } finally {
      client.close();
    }
  }

  bool _isTransitionError(UpdateServiceException e) {
    if (e.error == UpdateServiceError.checksum) return true;
    return e.error == UpdateServiceError.network &&
        (e.detail?.contains('404') ?? false);
  }

  /// Re-fetches the manifest without an ETag and returns a different APK for
  /// the same ABI. Returns null when the manifest is unchanged or unusable.
  Future<UpdateApk?> _refreshManifestForDownload(
    List<String> abis,
    UpdateApk previous,
  ) async {
    try {
      final result = await _releaseClient.fetchManifest();
      final refreshedManifest = result.manifest;
      if (result.notModified || refreshedManifest == null) return null;
      final refreshed = refreshedManifest.apkForAbiOrNull(abis);
      if (refreshed == null) return null;
      final unchanged =
          refreshed.url == previous.url &&
          refreshed.size == previous.size &&
          refreshed.sha256 == previous.sha256 &&
          refreshed.versionCode == previous.versionCode;
      if (unchanged) return null;

      final prefs = await _prefs();
      await _storeManifest(prefs, refreshedManifest, result.etag);
      return refreshed;
    } catch (e) {
      appLog('UpdateService.downloadUpdate: manifest refresh failed: $e');
      return null;
    }
  }

  Future<bool> canInstallPackages() async {
    return await _installer.canInstallPackages();
  }

  Future<void> openInstallSettings() async {
    await _installer.openInstallSettings();
  }

  Future<void> installDownloadedUpdate(File apk) async {
    try {
      final canInstall = await _installer.canInstallPackages();
      if (!canInstall) {
        throw const UpdateServiceException(
          UpdateServiceError.installPermission,
        );
      }
      appLog('UpdateService.installDownloadedUpdate: calling native installer');
      await _installer.install(apk.path);
      appLog(
        'UpdateService.installDownloadedUpdate: native installer returned',
      );
    } on UpdateServiceException {
      rethrow;
    } on PlatformException catch (e) {
      final code = e.code.toUpperCase();
      appLog(
        'UpdateService.installDownloadedUpdate: native error code=${e.code} '
        'message=${e.message}',
      );
      if (code.contains('PERMISSION')) {
        throw UpdateServiceException(
          UpdateServiceError.installPermission,
          e.message,
        );
      }
      throw UpdateServiceException(
        UpdateServiceError.installFailed,
        e.message ?? e.code,
      );
    } catch (e) {
      throw UpdateServiceException(UpdateServiceError.installFailed, '$e');
    }
  }

  /// Deletes cached APKs for versions at or below the installed version.
  /// Called once on startup after the app is initialized.
  Future<void> cleanupOldApks(int installedVersionCode) async {
    try {
      final dir = Directory('${(await _cacheDirectory()).path}/updates');
      if (!dir.existsSync()) return;

      final files = dir.listSync();
      for (final entity in files) {
        if (entity is! File) continue;
        final name = entity.path.split('/').last;
        // Expected pattern: spigaa-<versionCode>.apk
        final match = RegExp(r'^spigaa-(\d+)\.apk$').firstMatch(name);
        if (match == null) continue;
        final code = int.tryParse(match.group(1)!);
        if (code != null && code <= installedVersionCode) {
          try {
            await entity.delete();
            appLog('UpdateService.cleanupOldApks: deleted $name');
          } catch (e) {
            appLog('UpdateService.cleanupOldApks: failed to delete $name: $e');
          }
        }
      }
    } catch (e) {
      // Non-fatal; the OS will eventually evict the cache.
      appLog('UpdateService.cleanupOldApks: error $e');
    }
  }

  static Future<void> _safeDelete(File file) async {
    try {
      if (file.existsSync()) await file.delete();
    } catch (_) {}
  }

  Future<List<String>> _deviceAbis() async {
    try {
      final abis = await _supportedAbis();
      if (abis.isNotEmpty) return abis;
    } catch (_) {
      // Fall through to Flutter's supported split ABIs.
    }
    return defaultAbis;
  }
}

// Minimal accumulator used by crypto's chunked conversion.
class AccumulatorSink<T> implements Sink<T> {
  final List<T> events = <T>[];
  @override
  void add(T data) => events.add(data);
  @override
  void close() {}
}

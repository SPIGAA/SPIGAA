import 'dart:io';

import 'package:flutter/foundation.dart';

import 'package:spigaa/core/update_config.dart';
import 'package:spigaa/data/updates/installed_app_info.dart';
import 'package:spigaa/data/updates/update_manifest.dart';
import 'package:spigaa/data/updates/update_service.dart';
import 'package:spigaa/data/logging.dart';

enum UpdateStatus {
  unsupported,
  idle,
  checking,
  upToDate,
  available,
  downloading,
  downloaded,
  installing,
  installPermissionRequired,
  error,
}

/// Why the user still cannot install after returning from Android settings.
enum InstallPermissionIssue { denied, settingsUnavailable }

class UpdateController extends ChangeNotifier {
  UpdateController({
    UpdateService? service,
    Future<InstalledAppInfo> Function()? installedAppInfo,
  }) : _service = service ?? UpdateService(),
       _installedAppInfo = installedAppInfo ?? InstalledAppInfo.current;

  final UpdateService _service;
  final Future<InstalledAppInfo> Function() _installedAppInfo;

  UpdateStatus status = UpdateConfig.supported
      ? UpdateStatus.idle
      : UpdateStatus.unsupported;
  UpdateManifest? manifest;
  UpdateApk? selectedApk;
  InstalledAppInfo? installed;
  double? downloadProgress;
  UpdateServiceError? error;
  String? errorDetail;
  File? downloadedFile;
  bool _cancelRequested = false;
  bool _awaitingInstallPermission = false;
  bool _permissionCheckInFlight = false;
  InstallPermissionIssue? _permissionIssue;

  bool get supported => UpdateConfig.supported;
  bool get busy =>
      status == UpdateStatus.checking ||
      status == UpdateStatus.downloading ||
      status == UpdateStatus.installing;

  /// True while the app is waiting for the user to grant unknown-sources
  /// installation access in Android settings.
  bool get awaitingInstallPermission => _awaitingInstallPermission;

  /// Set when returning from settings still lacks authorization, or when the
  /// settings screen could not be opened. The UI consumes it once.
  InstallPermissionIssue? get permissionIssue => _permissionIssue;

  void clearPermissionIssue() {
    _permissionIssue = null;
  }

  Future<void> loadInstalledInfo() async {
    if (!supported) return;
    try {
      installed = await _installedAppInfo();
      notifyListeners();
    } catch (_) {}
  }

  /// Called on startup after the app is initialized to clean up old cached APKs.
  Future<void> cleanupOldApks() async {
    if (!supported || installed == null) return;
    try {
      await _service.cleanupOldApks(installed!.versionCode);
    } catch (_) {}
  }

  Future<void> check({bool manual = false, bool force = false}) async {
    if (!supported || busy) return;
    appLog(
      'UpdateController.check: manual=$manual, force=$force, supported=$supported, busy=$busy',
    );
    try {
      final should = await _service.shouldCheck();
      appLog('UpdateController.check: shouldCheck=$should');
      if (!manual && !force && !should) return;
    } catch (e) {
      appLog('UpdateController.check: shouldCheck error=$e');
      return;
    }

    status = UpdateStatus.checking;
    error = null;
    errorDetail = null;
    if (manual) {
      manifest = null;
      selectedApk = null;
      downloadedFile = null;
      downloadProgress = null;
    }
    notifyListeners();

    try {
      installed ??= await _installedAppInfo();
      appLog('UpdateController.check: calling checkForUpdate');
      final outcome = await _service.checkForUpdate(manual: manual);
      appLog(
        'UpdateController.check: outcome upToDate=${outcome.upToDate}, skipped=${outcome.skipped}, manifest=${outcome.manifest?.versionCode}',
      );
      if (outcome.upToDate) {
        manifest = null;
        selectedApk = null;
        status = UpdateStatus.upToDate;
      } else if (outcome.skipped) {
        manifest = outcome.manifest;
        selectedApk = outcome.apk;
        status = UpdateStatus.idle;
      } else {
        manifest = outcome.manifest;
        selectedApk = outcome.apk;
        status = UpdateStatus.available;
      }
      appLog('UpdateController.check: status set to $status');
    } on UpdateServiceException catch (e) {
      if (!manual && _isSilentCheckError(e.error)) {
        status = UpdateStatus.idle;
      } else {
        error = e.error;
        errorDetail = e.detail;
        status = UpdateStatus.error;
      }
    } catch (e) {
      if (!manual) {
        status = UpdateStatus.idle;
      } else {
        error = UpdateServiceError.unknown;
        errorDetail = '$e';
        status = UpdateStatus.error;
      }
    }
    notifyListeners();
  }

  Future<bool> canInstallPackages() async {
    try {
      final result = await _service.canInstallPackages();
      appLog('UpdateController.canInstallPackages: $result');
      return result;
    } catch (e) {
      appLog('UpdateController.canInstallPackages: error=$e');
      return false;
    }
  }

  Future<void> openInstallSettings() async {
    appLog('UpdateController.openInstallSettings');
    await _service.openInstallSettings();
  }

  /// Starts the install flow, requesting unknown-sources authorization first
  /// when needed.
  ///
  /// If authorization is missing, opens the per-application Android settings
  /// page and keeps the intent to continue. [handleAppResumed] completes the
  /// flow once the user returns and the permission is granted. Repeated taps
  /// while waiting are ignored so downloads and installs are not duplicated.
  Future<void> requestInstall() async {
    final m = manifest;
    if (!supported || (m == null && downloadedFile == null)) return;
    if (busy || _permissionCheckInFlight || _awaitingInstallPermission) {
      appLog('UpdateController.requestInstall: ignored (flow already active)');
      return;
    }

    _permissionCheckInFlight = true;
    _permissionIssue = null;
    final granted = await canInstallPackages();
    _permissionCheckInFlight = false;

    if (granted) {
      await _continueInstall();
      return;
    }

    _awaitingInstallPermission = true;
    status = UpdateStatus.installPermissionRequired;
    error = null;
    errorDetail = null;
    notifyListeners();
    appLog('UpdateController.requestInstall: opening install settings');
    try {
      await openInstallSettings();
    } catch (e) {
      appLog('UpdateController.requestInstall: settings failed $e');
      _awaitingInstallPermission = false;
      _permissionIssue = InstallPermissionIssue.settingsUnavailable;
      status = UpdateStatus.installPermissionRequired;
      errorDetail = '$e';
      notifyListeners();
    }
  }

  /// Called on [AppLifecycleState.resumed]. Only acts when an install is
  /// waiting for unknown-sources authorization.
  Future<void> handleAppResumed() async {
    if (!_awaitingInstallPermission) return;
    if (_permissionCheckInFlight || busy) return;

    _permissionCheckInFlight = true;
    final granted = await canInstallPackages();
    _permissionCheckInFlight = false;
    _awaitingInstallPermission = false;

    if (!granted) {
      appLog('UpdateController.handleAppResumed: permission still denied');
      _permissionIssue = InstallPermissionIssue.denied;
      status = UpdateStatus.installPermissionRequired;
      notifyListeners();
      return;
    }

    appLog('UpdateController.handleAppResumed: permission granted, resuming');
    _permissionIssue = null;
    await _continueInstall();
  }

  Future<void> _continueInstall() async {
    if (downloadedFile != null) {
      await install();
    } else {
      await downloadAndInstall();
    }
  }

  Future<void> downloadAndInstall() async {
    final m = manifest;
    if (!supported || m == null || busy) return;
    _cancelRequested = false;
    status = UpdateStatus.downloading;
    downloadProgress = 0;
    error = null;
    errorDetail = null;
    notifyListeners();

    try {
      final file = await _service.downloadUpdate(
        m,
        onProgress: (received, total) {
          downloadProgress = total <= 0 ? null : received / total;
          notifyListeners();
        },
        isCancelled: () => _cancelRequested,
      );
      if (_cancelRequested) {
        status = UpdateStatus.available;
        downloadProgress = null;
        notifyListeners();
        return;
      }
      downloadedFile = file;
      status = UpdateStatus.downloaded;
      notifyListeners();
      appLog(
        'UpdateController.downloadAndInstall: download complete, calling install',
      );
      await install();
    } on UpdateServiceException catch (e) {
      if (e.detail == 'cancelled') {
        status = UpdateStatus.available;
        downloadProgress = null;
      } else {
        error = e.error;
        errorDetail = e.detail;
        status = UpdateStatus.error;
      }
      notifyListeners();
    } catch (e) {
      error = UpdateServiceError.unknown;
      errorDetail = '$e';
      status = UpdateStatus.error;
      notifyListeners();
    }
  }

  Future<void> install() async {
    final file = downloadedFile;
    if (!supported || file == null || status == UpdateStatus.installing) return;
    status = UpdateStatus.installing;
    error = null;
    errorDetail = null;
    notifyListeners();
    try {
      await _service.installDownloadedUpdate(file);
      status = UpdateStatus.downloaded;
    } on UpdateServiceException catch (e) {
      if (e.error == UpdateServiceError.installPermission) {
        status = UpdateStatus.installPermissionRequired;
      } else {
        error = e.error;
        errorDetail = e.detail;
        status = UpdateStatus.error;
      }
    } catch (e) {
      error = UpdateServiceError.unknown;
      errorDetail = '$e';
      status = UpdateStatus.error;
    }
    notifyListeners();
  }

  Future<void> skipCurrentVersion() async {
    final m = manifest;
    if (m == null) return;
    // Skip the exact per-ABI APK that was offered; the manifest's top-level
    // versionCode is only the shared base.
    await _service.skipVersion(selectedApk?.versionCode ?? m.versionCode);
    status = UpdateStatus.idle;
    notifyListeners();
  }

  void cancelDownload() {
    _cancelRequested = true;
  }

  bool _isSilentCheckError(UpdateServiceError err) {
    return err == UpdateServiceError.network;
  }
}

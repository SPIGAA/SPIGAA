import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:student_portal/data/updates/installed_app_info.dart';
import 'package:student_portal/data/updates/update_manifest.dart';
import 'package:student_portal/data/updates/update_service.dart';
import 'package:student_portal/state/update_controller.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
  });

  late _FakeUpdateService service;
  late UpdateController controller;

  UpdateManifest manifest() => UpdateManifest(
    schemaVersion: 1,
    applicationId: 'com.SPIGAA.SPIGAA',
    versionName: '1.0.1',
    versionCode: 2,
    minSdk: 24,
    apks: [
      UpdateApk(
        abi: 'arm64-v8a',
        name: 'spigaa-android-arm64-v8a.apk',
        url: Uri.parse(
          'https://github.com/SPIGAA/SPIGAA/releases/download/v1.0.1/x.apk',
        ),
        size: 3,
        sha256:
            'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
        versionCode: 2002, // base 2 + 1000*2 for arm64-v8a
      ),
    ],
    releaseUrl: 'https://github.com/SPIGAA/SPIGAA/releases/tag/v1.0.1',
  );

  setUp(() {
    service = _FakeUpdateService();
    controller = UpdateController(service: service);
    controller.manifest = manifest();
    addTearDown(controller.dispose);
  });

  test('granted permission starts download and install', () async {
    service.canInstall = true;
    service.downloadResult = _tempApk();

    await controller.requestInstall();

    expect(service.downloadCalls, 1);
    expect(service.installCalls, 1);
    expect(service.openSettingsCalls, 0);
    expect(controller.awaitingInstallPermission, isFalse);
  });

  test('denied permission opens settings and waits', () async {
    service.canInstall = false;

    await controller.requestInstall();

    expect(service.openSettingsCalls, 1);
    expect(service.downloadCalls, 0);
    expect(service.installCalls, 0);
    expect(controller.status, UpdateStatus.installPermissionRequired);
    expect(controller.awaitingInstallPermission, isTrue);
  });

  test(
    'duplicate taps while waiting do not open settings or download again',
    () async {
      service.canInstall = false;

      await Future.wait([
        controller.requestInstall(),
        controller.requestInstall(),
        controller.requestInstall(),
      ]);

      expect(service.openSettingsCalls, 1);
      expect(service.downloadCalls, 0);
    },
  );

  test(
    'returning without authorization reports denied and does not install',
    () async {
      service.canInstall = false;
      await controller.requestInstall();

      await controller.handleAppResumed();

      expect(controller.permissionIssue, InstallPermissionIssue.denied);
      expect(controller.status, UpdateStatus.installPermissionRequired);
      expect(controller.awaitingInstallPermission, isFalse);
      expect(service.downloadCalls, 0);
      expect(service.installCalls, 0);
    },
  );

  test(
    'returning with authorization resumes the same flow automatically',
    () async {
      service.canInstall = false;
      await controller.requestInstall();
      service.canInstall = true;
      service.downloadResult = _tempApk();

      await controller.handleAppResumed();

      expect(controller.permissionIssue, isNull);
      expect(service.downloadCalls, 1);
      expect(service.installCalls, 1);
      expect(controller.awaitingInstallPermission, isFalse);
    },
  );

  test(
    'resume after a completed download installs without downloading again',
    () async {
      service.canInstall = false;
      controller.downloadedFile = _tempApk();
      await controller.requestInstall();
      service.canInstall = true;

      await controller.handleAppResumed();

      expect(service.downloadCalls, 0);
      expect(service.installCalls, 1);
    },
  );

  test('resume is ignored when no authorization request is pending', () async {
    service.canInstall = true;

    await controller.handleAppResumed();

    expect(service.openSettingsCalls, 0);
    expect(service.downloadCalls, 0);
    expect(service.installCalls, 0);
    expect(controller.permissionIssue, isNull);
  });

  test('failure opening settings is surfaced and allows retry', () async {
    service.canInstall = false;
    service.throwOnOpenSettings = true;

    await controller.requestInstall();

    expect(
      controller.permissionIssue,
      InstallPermissionIssue.settingsUnavailable,
    );
    expect(controller.awaitingInstallPermission, isFalse);
    expect(controller.status, UpdateStatus.installPermissionRequired);

    controller.clearPermissionIssue();
    service.throwOnOpenSettings = false;
    await controller.requestInstall();

    expect(service.openSettingsCalls, 2);
    expect(controller.awaitingInstallPermission, isTrue);
  });

  test('retry after denial opens settings again', () async {
    service.canInstall = false;
    await controller.requestInstall();
    await controller.handleAppResumed();
    controller.clearPermissionIssue();

    await controller.requestInstall();

    expect(service.openSettingsCalls, 2);
    expect(controller.awaitingInstallPermission, isTrue);
  });
}

File _tempApk() {
  final dir = Directory.systemTemp.createTempSync('upd_controller');
  final file = File('${dir.path}/update.apk')..writeAsBytesSync([1, 2, 3]);
  addTearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });
  return file;
}

class _FakeUpdateService extends UpdateService {
  _FakeUpdateService()
    : super(
        installedAppInfo: () async => const InstalledAppInfo(
          packageName: 'com.SPIGAA.SPIGAA',
          versionName: '1.0.0',
          versionCode: 1,
        ),
      );

  bool canInstall = false;
  bool throwOnOpenSettings = false;
  int canInstallCalls = 0;
  int openSettingsCalls = 0;
  int downloadCalls = 0;
  int installCalls = 0;
  File? downloadResult;

  @override
  Future<bool> canInstallPackages() async {
    canInstallCalls++;
    return canInstall;
  }

  @override
  Future<void> openInstallSettings() async {
    openSettingsCalls++;
    if (throwOnOpenSettings) {
      throw PlatformException(code: 'SETTINGS_UNAVAILABLE');
    }
  }

  @override
  Future<File> downloadUpdate(
    UpdateManifest manifest, {
    UpdateProgressCallback? onProgress,
    bool Function()? isCancelled,
    List<String>? supportedAbis,
  }) async {
    downloadCalls++;
    onProgress?.call(1, 1);
    return downloadResult!;
  }

  @override
  Future<void> installDownloadedUpdate(File apk) async {
    installCalls++;
  }
}

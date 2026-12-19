import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:spigaa/data/updates/installed_app_info.dart';
import 'package:spigaa/data/updates/update_manifest.dart';
import 'package:spigaa/data/updates/update_service.dart';
import 'package:spigaa/features/profile/profile_screen.dart';
import 'package:spigaa/state/app_state.dart';
import 'package:spigaa/state/update_controller.dart';

import '../localized_app.dart';

void main() {
  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('profile update journey opens the dialog and reaches install', (
    tester,
  ) async {
    final manifest = _manifest();
    final service = _FakeUpdateService(manifest);
    final controller = UpdateController(
      service: service,
      installedAppInfo: _installedInfo,
    );

    await controller.check(manual: true);
    expect(controller.status, UpdateStatus.available);
    expect(controller.selectedApk?.abi, 'arm64-v8a');

    final state = AppState(updateController: controller);
    addTearDown(state.dispose);

    await pumpLocalized(tester, ProfileScreen(state: state));

    // The update card is reachable through the normal profile screen.
    await tester.scrollUntilVisible(find.text('Ver atualização'), 300);
    await tester.ensureVisible(find.text('Ver atualização'));
    await tester.pumpAndSettle();
    expect(find.text('Atualizações'), findsOneWidget);
    expect(find.textContaining('1.0.1'), findsWidgets);

    await tester.tap(find.text('Ver atualização'));
    await tester.pumpAndSettle();

    // The dialog is visible and shows the per-ABI build number.
    expect(find.text('Atualização disponível'), findsOneWidget);
    expect(find.textContaining('2002'), findsWidgets);

    await tester.tap(find.text('Instalar agora'));
    await tester.pumpAndSettle();

    expect(service.downloadCalls, 1);
    expect(service.installCalls, 1);
    expect(controller.status, UpdateStatus.downloaded);

    // The user can dismiss the dialog after the hand-off.
    await tester.tap(find.text('Depois'));
    await tester.pumpAndSettle();
    expect(find.text('Atualização disponível'), findsNothing);

    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('an up-to-date app does not show an install action', (
    tester,
  ) async {
    final service = _FakeUpdateService(_manifest(), available: false);
    final controller = UpdateController(
      service: service,
      installedAppInfo: _installedInfo,
    );

    await controller.check(manual: true);
    expect(controller.status, UpdateStatus.upToDate);

    final state = AppState(updateController: controller);
    addTearDown(state.dispose);

    await pumpLocalized(tester, ProfileScreen(state: state));
    await tester.scrollUntilVisible(find.text('Verificar atualizações'), 300);

    expect(find.text('Ver atualização'), findsNothing);

    debugDefaultTargetPlatformOverride = null;
  });
}

Future<InstalledAppInfo> _installedInfo() async => const InstalledAppInfo(
  packageName: 'com.SPIGAA.SPIGAA',
  versionName: '1.0.0',
  versionCode: 1,
);

UpdateManifest _manifest() => UpdateManifest(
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
        'https://github.com/SPIGAA/SPIGAA/releases/download/v1.0.1/spigaa-android-arm64-v8a.apk',
      ),
      size: 3,
      sha256: 'a' * 64,
      versionCode: 2002,
    ),
  ],
  releaseUrl: 'https://github.com/SPIGAA/SPIGAA/releases/tag/v1.0.1',
);

class _FakeUpdateService extends UpdateService {
  _FakeUpdateService(this.updateManifest, {this.available = true})
    : super(
        installedAppInfo: () async => const InstalledAppInfo(
          packageName: 'com.SPIGAA.SPIGAA',
          versionName: '1.0.0',
          versionCode: 1,
        ),
        supportedAbis: () async => ['arm64-v8a'],
      );

  final UpdateManifest updateManifest;
  final bool available;
  int downloadCalls = 0;
  int installCalls = 0;

  @override
  Future<bool> shouldCheck({bool manual = false}) async => true;

  @override
  Future<UpdateCheckOutcome> checkForUpdate({bool manual = false}) async {
    if (!available) return const UpdateCheckOutcome.upToDate();
    return UpdateCheckOutcome.available(
      updateManifest,
      updateManifest.apkForAbiOrNull(['arm64-v8a'])!,
    );
  }

  @override
  Future<bool> canInstallPackages() async => true;

  @override
  Future<File> downloadUpdate(
    UpdateManifest manifest, {
    UpdateProgressCallback? onProgress,
    bool Function()? isCancelled,
    List<String>? supportedAbis,
  }) async {
    downloadCalls++;
    onProgress?.call(1, 1);
    final dir = Directory.systemTemp.createTempSync('update_flow');
    addTearDown(() => dir.deleteSync(recursive: true));
    return File('${dir.path}/spigaa-2002.apk')..writeAsBytesSync([1, 2, 3]);
  }

  @override
  Future<void> installDownloadedUpdate(File apk) async {
    installCalls++;
  }
}

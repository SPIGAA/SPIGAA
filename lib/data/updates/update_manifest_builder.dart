import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import 'package:spigaa/data/updates/update_manifest.dart';

/// One APK to reference from a generated update manifest.
class ManifestApkInput {
  const ManifestApkInput({
    required this.abi,
    required this.path,
    required this.versionCode,
  });

  final String abi;
  final String path;
  final int versionCode;
}

/// Builds the JSON object published as `update-android.json`.
///
/// Everything that the app later trusts (size, SHA-256, per-ABI versionCode,
/// asset URLs) is derived here from the real inputs, not hand-written YAML.
Map<String, Object?> buildUpdateManifest({
  required String applicationId,
  required String versionName,
  required int baseVersionCode,
  required List<ManifestApkInput> apks,
  required String baseAssetUrl,
  required String releaseUrl,
  required int minSdk,
  String? notes,
  String? sourceCommit,
}) {
  if (applicationId.trim().isEmpty) {
    throw ArgumentError.value(
      applicationId,
      'applicationId',
      'must not be empty',
    );
  }
  if (versionName.trim().isEmpty) {
    throw ArgumentError.value(versionName, 'versionName', 'must not be empty');
  }
  if (baseVersionCode <= 0) {
    throw ArgumentError.value(
      baseVersionCode,
      'baseVersionCode',
      'must be positive',
    );
  }
  if (minSdk < 0) {
    throw ArgumentError.value(minSdk, 'minSdk', 'must not be negative');
  }
  if (sourceCommit != null &&
      !RegExp(r'^[0-9a-f]{40}$').hasMatch(sourceCommit)) {
    throw ArgumentError.value(
      sourceCommit,
      'sourceCommit',
      'must be a 40-character lowercase git SHA',
    );
  }
  final releaseUri = Uri.tryParse(releaseUrl);
  if (releaseUri == null || !releaseUri.isScheme('https')) {
    throw ArgumentError.value(releaseUrl, 'releaseUrl', 'must be HTTPS');
  }
  final assetBaseUri = Uri.tryParse(baseAssetUrl);
  if (assetBaseUri == null || !assetBaseUri.isScheme('https')) {
    throw ArgumentError.value(baseAssetUrl, 'baseAssetUrl', 'must be HTTPS');
  }
  if (!baseAssetUrl.endsWith('/')) {
    throw ArgumentError.value(baseAssetUrl, 'baseAssetUrl', 'must end with /');
  }

  final expectedAbis = UpdateManifest.abiVersionOffsets.keys.toSet();
  final seen = <String>{};
  final entries = <Map<String, Object?>>[];

  for (final apk in apks) {
    final offset = UpdateManifest.abiVersionOffsets[apk.abi];
    if (offset == null) {
      throw ArgumentError.value(apk.abi, 'abi', 'is not a supported ABI');
    }
    if (!seen.add(apk.abi)) {
      throw ArgumentError.value(apk.abi, 'abi', 'is duplicated');
    }
    final expectedCode = baseVersionCode + offset;
    if (apk.versionCode != expectedCode) {
      throw ArgumentError(
        'APK ${apk.abi} versionCode ${apk.versionCode} does not match '
        'base $baseVersionCode + offset $offset (expected $expectedCode)',
      );
    }
    final file = File(apk.path);
    if (!file.existsSync()) {
      throw ArgumentError.value(apk.path, 'apk', 'does not exist');
    }
    final bytes = file.readAsBytesSync();
    if (bytes.isEmpty) {
      throw ArgumentError.value(apk.path, 'apk', 'is empty');
    }
    final name = Uri.file(apk.path).pathSegments.last;
    entries.add({
      'abi': apk.abi,
      'name': name,
      'url': assetBaseUri.resolve(name).toString(),
      'size': bytes.length,
      'sha256': sha256.convert(bytes).toString(),
      'versionCode': apk.versionCode,
    });
  }

  if (seen.length != expectedAbis.length || !seen.containsAll(expectedAbis)) {
    throw ArgumentError(
      'Manifest must include exactly these ABIs: ${expectedAbis.join(', ')}',
    );
  }

  // Stable order makes manifests diff-friendly.
  entries.sort(
    (a, b) => expectedAbis
        .toList()
        .indexOf(a['abi']! as String)
        .compareTo(expectedAbis.toList().indexOf(b['abi']! as String)),
  );

  return {
    'schemaVersion': 1,
    'applicationId': applicationId,
    'versionName': versionName,
    'versionCode': baseVersionCode,
    'minSdk': minSdk,
    'apks': entries,
    'releaseUrl': releaseUrl,
    'notes': ?notes,
    'sourceCommit': ?sourceCommit,
  };
}

String encodeUpdateManifest(Map<String, Object?> manifest) =>
    '${const JsonEncoder.withIndent('  ').convert(manifest)}\n';

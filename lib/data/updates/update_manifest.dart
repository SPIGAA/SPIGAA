class UpdateManifest {
  /// Flutter's `--split-per-abi` versionCode offset for each supported ABI
  /// (ABI_VERSION * 1000).
  static const abiVersionOffsets = <String, int>{
    'armeabi-v7a': 1000,
    'arm64-v8a': 2000,
    'x86_64': 4000,
  };

  const UpdateManifest({
    required this.schemaVersion,
    required this.applicationId,
    required this.versionName,
    required this.versionCode,
    required this.minSdk,
    required this.apks,
    required this.releaseUrl,
    this.notes,
    this.sourceCommit,
  });

  final int schemaVersion;
  final String applicationId;
  final String versionName;

  /// Top-level versionCode (for backwards compatibility and display).
  /// The actual per-ABI versionCode is in each [UpdateApk].
  final int versionCode;
  final int minSdk;
  final List<UpdateApk> apks;
  final String releaseUrl;
  final String? notes;

  /// Git commit SHA this build was created from (for Experimental provenance).
  final String? sourceCommit;

  factory UpdateManifest.fromJson(Map<String, Object?> json) {
    final schemaVersion = _readInt(json, 'schemaVersion');
    final applicationId = _readString(json, 'applicationId');
    final versionName = _readString(json, 'versionName');
    final versionCode = _readInt(json, 'versionCode');
    final minSdk = _readInt(json, 'minSdk');
    final releaseUrl = _readString(json, 'releaseUrl');
    final notes = json['notes'];
    final sourceCommitRaw = json['sourceCommit'];
    final apksJson = json['apks'];

    if (schemaVersion != 1) {
      throw const FormatException('Unsupported update manifest schema.');
    }
    if (applicationId.isEmpty || versionName.isEmpty || releaseUrl.isEmpty) {
      throw const FormatException(
        'Update manifest is missing required fields.',
      );
    }
    if (versionCode < 0 || minSdk < 0) {
      throw const FormatException(
        'Update manifest has invalid version fields.',
      );
    }
    if (notes != null && notes is! String) {
      throw const FormatException('Update manifest notes must be a string.');
    }
    if (sourceCommitRaw != null && sourceCommitRaw is! String) {
      throw const FormatException(
        'Update manifest sourceCommit must be a string.',
      );
    }
    if (apksJson is! List) {
      throw const FormatException('Update manifest apks must be an array.');
    }
    if (apksJson.isEmpty) {
      throw const FormatException(
        'Update manifest must contain at least one APK.',
      );
    }

    final uri = Uri.tryParse(releaseUrl);
    final host = uri?.host.toLowerCase() ?? '';
    final isLocalTestHost =
        host == 'localhost' || host == '127.0.0.1' || host == '10.0.2.2';
    final allowHttpTesting = const bool.fromEnvironment(
      'ALLOW_HTTP_UPDATE_URLS',
      defaultValue: false,
    );
    if (uri == null ||
        !(uri.isScheme('https') ||
            ((isLocalTestHost || allowHttpTesting) && uri.isScheme('http')))) {
      throw const FormatException(
        'Update manifest release URL must use HTTPS.',
      );
    }
    if (!isLocalTestHost &&
        !allowHttpTesting &&
        host != 'github.com' &&
        !host.endsWith('.github.com')) {
      throw const FormatException(
        'Update manifest release URL host is not allowed.',
      );
    }

    final apks = apksJson
        .map((e) => UpdateApk.fromJson((e as Map).cast<String, Object?>()))
        .toList();

    final seenAbis = <String>{};
    for (final apk in apks) {
      if (apk.versionCode < 0) {
        throw const FormatException(
          'Update APK versionCode must be non-negative.',
        );
      }
      if (!abiVersionOffsets.containsKey(apk.abi)) {
        throw FormatException('Update APK has an unsupported ABI: ${apk.abi}');
      }
      if (!seenAbis.add(apk.abi)) {
        throw FormatException(
          'Update manifest contains duplicate ABI: ${apk.abi}',
        );
      }
      // Each split APK's versionCode must be the manifest's base versionCode
      // plus the ABI offset Flutter applies. A mismatch means the manifest and
      // the uploaded artifacts disagree, which would break upgrade decisions.
      final expected = versionCode + abiVersionOffsets[apk.abi]!;
      if (apk.versionCode != expected) {
        throw FormatException(
          'Update APK ${apk.abi} versionCode ${apk.versionCode} does not '
          'match base $versionCode + ABI offset (expected $expected).',
        );
      }
    }

    return UpdateManifest(
      schemaVersion: schemaVersion,
      applicationId: applicationId,
      versionName: versionName,
      versionCode: versionCode,
      minSdk: minSdk,
      apks: apks,
      releaseUrl: releaseUrl,
      notes: notes as String?,
      sourceCommit: sourceCommitRaw as String?,
    );
  }

  /// Returns the APK matching the device's ABI, or the first one as fallback.
  ///
  /// UI code uses this to show the likely download. The update service must use
  /// [apkForAbiOrNull] so an incompatible manifest is rejected rather than
  /// silently offering an APK the device cannot install.
  UpdateApk apkForAbi(List<String> supportedAbis) {
    final exact = apkForAbiOrNull(supportedAbis);
    if (exact != null) return exact;
    // Fallback: prefer arm64, then arm, then x86_64
    const preference = ['arm64-v8a', 'armeabi-v7a', 'x86_64'];
    for (final pref in preference) {
      for (final apk in apks) {
        if (apk.abi == pref) return apk;
      }
    }
    return apks.first;
  }

  /// Returns the APK whose ABI is directly supported by the device.
  ///
  /// Unlike [apkForAbi], this never falls back to a different architecture:
  /// installing an APK for an unsupported ABI would fail.
  UpdateApk? apkForAbiOrNull(List<String> supportedAbis) {
    for (final abi in supportedAbis) {
      for (final apk in apks) {
        if (apk.abi == abi) return apk;
      }
    }
    return null;
  }

  static int _readInt(Map<String, Object?> json, String key) {
    final value = json[key];
    if (value is int) return value;
    throw FormatException('Update manifest field "$key" must be an integer.');
  }

  static String _readString(Map<String, Object?> json, String key) {
    final value = json[key];
    if (value is String) return value;
    throw FormatException('Update manifest field "$key" must be a string.');
  }
}

class UpdateApk {
  const UpdateApk({
    required this.abi,
    required this.name,
    required this.url,
    required this.size,
    required this.sha256,
    required this.versionCode,
  });

  final String abi;
  final String name;
  final Uri url;
  final int size;
  final String sha256;

  /// Per-ABI versionCode (e.g., base + 1000 for arm64-v8a).
  /// This is the actual versionCode of the APK file.
  final int versionCode;

  factory UpdateApk.fromJson(Map<String, Object?> json) {
    final abi = json['abi'];
    final name = json['name'];
    final url = json['url'];
    final size = json['size'];
    final sha256 = json['sha256'];
    final versionCode = json['versionCode'];

    if (abi is! String || abi.isEmpty) {
      throw const FormatException('Update APK abi is missing.');
    }
    if (name is! String || name.isEmpty) {
      throw const FormatException('Update APK name is missing.');
    }
    if (url is! String || url.isEmpty) {
      throw const FormatException('Update APK URL is missing.');
    }
    if (size is! int || size < 0) {
      throw const FormatException('Update APK size is invalid.');
    }
    if (sha256 is! String || !RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(sha256)) {
      throw const FormatException('Update APK SHA-256 is invalid.');
    }
    if (versionCode is! int || versionCode < 0) {
      throw const FormatException(
        'Update APK versionCode is missing or invalid.',
      );
    }

    final uri = Uri.tryParse(url);
    final host = uri?.host.toLowerCase() ?? '';
    final isLocalTestHost =
        host == 'localhost' || host == '10.0.2.2' || host == '127.0.0.1';
    final allowHttpTesting = const bool.fromEnvironment(
      'ALLOW_HTTP_UPDATE_URLS',
      defaultValue: false,
    );
    if (uri == null ||
        !(uri.isScheme('https') ||
            ((isLocalTestHost || allowHttpTesting) && uri.isScheme('http')))) {
      throw const FormatException('Update APK URL must use HTTPS.');
    }
    if (!(isLocalTestHost || allowHttpTesting) &&
        host != 'github.com' &&
        host != 'objects.githubusercontent.com' &&
        host != 'github-releases.githubusercontent.com' &&
        !host.endsWith('.githubusercontent.com')) {
      throw const FormatException('Update APK URL host is not allowed.');
    }

    return UpdateApk(
      abi: abi,
      name: name,
      url: uri,
      size: size,
      sha256: sha256.toLowerCase(),
      versionCode: versionCode,
    );
  }
}

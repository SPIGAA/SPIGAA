import 'dart:io';

import 'package:student_portal/data/updates/update_manifest_builder.dart';

/// Generates `update-android.json` from the real release APKs.
///
/// Usage:
///   dart run tool/generate_update_manifest.dart \
///     --application-id com.SPIGAA.SPIGAA \
///     --version-name 1.2.3 \
///     --base-version-code 42 \
///     --min-sdk 24 \
///     --base-asset-url https://github.com/SPIGAA/SPIGAA/releases/download/v1.2.3/ \
///     --release-url https://github.com/SPIGAA/SPIGAA/releases/tag/v1.2.3 \
///     --apk armeabi-v7a=path.apk \
///     --apk arm64-v8a=path.apk \
///     --apk x86_64=path.apk \
///     --apk-version-code armeabi-v7a=10042 \
///     --apk-version-code arm64-v8a=20042 \
///     --apk-version-code x86_64=40042 \
///     [--notes text] [--source-commit sha] [--output update-android.json]
void main(List<String> arguments) {
  final apks = <String, String>{};
  final codes = <String, int>{};
  final options = <String, String>{};

  String? valueAt(int index, String name) {
    if (index + 1 >= arguments.length) {
      stderr.writeln('Missing value for $name');
      exit(64);
    }
    return arguments[index + 1];
  }

  for (var i = 0; i < arguments.length; i++) {
    final arg = arguments[i];
    if (!arg.startsWith('--')) {
      stderr.writeln('Unexpected argument: $arg');
      exit(64);
    }
    final name = arg.substring(2);
    final value = valueAt(i, arg)!;
    i++;

    if (name == 'apk') {
      final parts = value.split('=');
      if (parts.length != 2 || parts[0].isEmpty || parts[1].isEmpty) {
        stderr.writeln('--apk expects <abi>=<path>, got: $value');
        exit(64);
      }
      apks[parts[0]] = parts[1];
    } else if (name == 'apk-version-code') {
      final parts = value.split('=');
      final code = parts.length == 2 ? int.tryParse(parts[1]) : null;
      if (parts.length != 2 || parts[0].isEmpty || code == null) {
        stderr.writeln('--apk-version-code expects <abi>=<code>, got: $value');
        exit(64);
      }
      codes[parts[0]] = code;
    } else {
      options[name] = value;
    }
  }

  String required(String name) {
    final value = options[name];
    if (value == null || value.trim().isEmpty) {
      stderr.writeln('Missing required option --$name');
      exit(64);
    }
    return value;
  }

  final baseVersionCode = int.tryParse(required('base-version-code'));
  final minSdk = int.tryParse(required('min-sdk'));
  if (baseVersionCode == null || minSdk == null) {
    stderr.writeln('--base-version-code and --min-sdk must be integers');
    exit(64);
  }

  try {
    final manifest = buildUpdateManifest(
      applicationId: required('application-id'),
      versionName: required('version-name'),
      baseVersionCode: baseVersionCode,
      minSdk: minSdk,
      apks: [
        for (final entry in apks.entries)
          ManifestApkInput(
            abi: entry.key,
            path: entry.value,
            versionCode:
                codes[entry.key] ??
                (throw ArgumentError('Missing version code for ${entry.key}')),
          ),
      ],
      baseAssetUrl: required('base-asset-url'),
      releaseUrl: required('release-url'),
      notes: options['notes'],
      sourceCommit: options['source-commit'],
    );

    final encoded = encodeUpdateManifest(manifest);
    final output = options['output'];
    if (output == null || output.isEmpty) {
      stdout.write(encoded);
    } else {
      File(output).writeAsStringSync(encoded);
      stdout.writeln('Wrote $output');
    }
  } on ArgumentError catch (e) {
    stderr.writeln('Manifest generation failed: ${e.message}');
    exit(65);
  }
}

/// Asks the host to keep the cache directory out of platform backups.
library;

import 'dart:io';

import 'package:flutter/services.dart';

import '../logging.dart';

/// Asks the iOS host to mark the cache directory as excluded from iCloud and
/// device backups (`NSURLIsExcludedFromBackupKey`).
///
/// No-op on platforms whose host does not register the channel: a
/// [MissingPluginException] is swallowed, because backup exclusion must never
/// block cache startup. A [PlatformException] is logged by code only.
class CacheBackupExclusion {
  /// Creates the exclusion helper.
  ///
  /// [channel] defaults to the `student_portal/cache_backup` channel
  /// implemented by the iOS host.
  const CacheBackupExclusion({
    this.channel = const MethodChannel('student_portal/cache_backup'),
  });

  /// Channel used to reach the native backup-exclusion code.
  final MethodChannel channel;

  /// Asks the host to exclude [root] from backups.
  ///
  /// Never throws: a missing host implementation and a platform error are
  /// both handled here. Neither the path nor the exception message is logged,
  /// because either may contain a filesystem path (plan §10.1).
  Future<void> exclude(Directory root) async {
    try {
      await channel.invokeMethod<bool>('excludeFromBackup', <String, Object?>{
        'path': root.path,
      });
    } on MissingPluginException {
      // Host does not implement backup exclusion; nothing to do.
    } on PlatformException catch (error) {
      appLog('cache: backup exclusion failed (${error.code})');
    }
  }
}

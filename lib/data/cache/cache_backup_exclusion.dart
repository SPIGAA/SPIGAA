/// Asks the host to keep the cache directory out of platform backups.
library;

import 'dart:io';

import 'package:flutter/services.dart';

import '../logging.dart';

/// Thrown when the host could not mark the cache directory as excluded from
/// platform backups.
///
/// The exclusion is a privacy guarantee: academic data that lands in a
/// directory the platform copies into a backup leaves the device. A failure
/// must therefore never be silent, and the caller must decide what to do with
/// it.
class CacheBackupExclusionException implements Exception {
  /// Creates the exception with a short, path-free [reason].
  const CacheBackupExclusionException(this.reason);

  /// Why the exclusion could not be established.
  ///
  /// Never contains a filesystem path or a host message.
  final String reason;

  @override
  String toString() => 'CacheBackupExclusionException: $reason';
}

/// Asks the iOS host to mark the cache directory as excluded from iCloud and
/// device backups (`NSURLIsExcludedFromBackupKey`).
///
/// The exclusion is a guarantee, not a hint: the caller may only write
/// academic data into the cache directory once the host has confirmed it.
/// A host that does not implement the channel, reports an error or does not
/// confirm the exclusion therefore fails the call instead of silently
/// allowing a backup to take the data away.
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
  /// Throws [CacheBackupExclusionException] when the host does not implement
  /// the channel, reports an error, or does not confirm the exclusion. The
  /// caller decides what to do with that; the failure is never swallowed
  /// here. Neither the path nor the host message is logged, because either
  /// may contain a filesystem path (plan §10.1).
  Future<void> exclude(Directory root) async {
    try {
      final confirmed = await channel.invokeMethod<bool>(
        'excludeFromBackup',
        <String, Object?>{'path': root.path},
      );
      if (confirmed != true) {
        throw const CacheBackupExclusionException(
          'the host did not confirm the exclusion',
        );
      }
    } on MissingPluginException {
      throw const CacheBackupExclusionException(
        'the host does not implement backup exclusion',
      );
    } on PlatformException catch (error) {
      appLog('cache: backup exclusion failed (${error.code})');
      throw const CacheBackupExclusionException('the host reported an error');
    }
  }
}

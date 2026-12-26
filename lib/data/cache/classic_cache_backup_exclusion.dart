/// iOS backup-exclusion bridge for the classic academic cache.
///
/// The cache lives under Application Support, which iOS backs up by default.
/// Native code sets `URLResourceKey.isExcludedFromBackupKey` on the cache
/// root, account directories, lock files, temp files, and snapshots.
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:spigaa/data/cache/classic_academic_cache.dart';

/// Method channel handled by the iOS `AppDelegate`.
const String classicCacheBackupExclusionChannelName = 'spigaa/cache_backup_exclusion';

class IosClassicCacheBackupExcluder {
  const IosClassicCacheBackupExcluder({
    this.channel = const MethodChannel(classicCacheBackupExclusionChannelName),
    this.platform,
  });

  final MethodChannel channel;
  final TargetPlatform? platform;

  Future<void> excludePaths(Iterable<String> paths) async {
    if ((platform ?? defaultTargetPlatform) != TargetPlatform.iOS) return;
    final pathList = paths.toList(growable: false);
    if (pathList.isEmpty) return;
    final excluded = await channel.invokeMethod<bool>('excludeFromBackup', {
      'paths': pathList,
    });
    if (excluded != true) {
      throw StateError('Could not exclude classic cache paths from backup.');
    }
  }
}

/// Returns the iOS backup excluder on iOS, or `null` elsewhere.
ClassicCacheBackupExcluder? classicCacheBackupExcluder({
  TargetPlatform? platform,
  MethodChannel channel = const MethodChannel(classicCacheBackupExclusionChannelName),
}) {
  if ((platform ?? defaultTargetPlatform) != TargetPlatform.iOS) return null;
  final excluder = IosClassicCacheBackupExcluder(channel: channel, platform: platform);
  return excluder.excludePaths;
}

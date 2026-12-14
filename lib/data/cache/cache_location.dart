/// Resolves the directory that holds cached documents for this app.
library;

import 'dart:io';

import 'package:path_provider/path_provider.dart';

import 'cache_backup_exclusion.dart';
import '../logging.dart';

/// Resolves the directory that holds cached documents for this app.
///
/// The cache lives under `<application-support>/cache` on every platform
/// **except Windows**, where it goes to `%LOCALAPPDATA%\SPIGAA\cache` so it
/// can never roam (plan §3.2).
///
/// All platform probes are injectable so tests can exercise every branch on
/// any host. Production callers use the unnamed constructor with no
/// arguments.
class CacheLocation {
  /// Creates a resolver.
  ///
  /// Each parameter overrides the platform default for that probe:
  ///
  /// - [applicationSupportDirectory] defaults to
  ///   `getApplicationSupportDirectory` from `package:path_provider`. It is
  ///   typed nullable so a platform that reports no directory is a modelled
  ///   outcome, not an assumption.
  /// - [environment] defaults to [Platform.environment].
  /// - [isWindows], [isLinux] and [isIOS] default to the matching
  ///   [Platform] getter.
  /// - [excludeFromBackup] defaults to [CacheBackupExclusion.exclude], which
  ///   is a no-op where the host does not register the channel.
  /// - [restrictPermissions] defaults to a best-effort `chmod 700` helper
  ///   used on Linux.
  CacheLocation({
    Future<Directory?> Function()? applicationSupportDirectory,
    Map<String, String>? environment,
    bool Function()? isWindows,
    bool Function()? isLinux,
    bool Function()? isIOS,
    Future<void> Function(Directory root)? excludeFromBackup,
    Future<void> Function(Directory root)? restrictPermissions,
  }) : _applicationSupportDirectory =
           applicationSupportDirectory ?? getApplicationSupportDirectory,
       _environment = environment ?? Platform.environment,
       _isWindows = isWindows ?? _defaultIsWindows,
       _isLinux = isLinux ?? _defaultIsLinux,
       _isIOS = isIOS ?? _defaultIsIOS,
       _excludeFromBackup =
           excludeFromBackup ?? const CacheBackupExclusion().exclude,
       _restrictPermissions = restrictPermissions ?? _chmod700;

  final Future<Directory?> Function() _applicationSupportDirectory;
  final Map<String, String> _environment;
  final bool Function() _isWindows;
  final bool Function() _isLinux;
  final bool Function() _isIOS;
  final Future<void> Function(Directory root) _excludeFromBackup;
  final Future<void> Function(Directory root) _restrictPermissions;

  /// Outcome of the last backup-exclusion attempt, and the root it applies to.
  bool? _backupExcluded;
  String? _backupExcludedPath;

  /// Whether [root] is known to be excluded from platform backups.
  ///
  /// True on the platforms that have no backup switch (their cache is not
  /// copied into a backup), and true on iOS once the host confirmed the
  /// exclusion. It is false when the host could not establish the guarantee:
  /// the caller must then refuse to write new academic data, because the
  /// platform may otherwise copy it into a backup.
  ///
  /// A failed attempt is retried on the next call, so a transient host error
  /// does not disable the cache for the rest of the session.
  Future<bool> isBackupExcluded(Directory root) async {
    if (!_isIOS()) return true;
    if (_backupExcluded == true && _backupExcludedPath == root.path) {
      return true;
    }
    try {
      await _excludeFromBackup(root);
      _backupExcluded = true;
      _backupExcludedPath = root.path;
      return true;
    } catch (e) {
      _backupExcluded = false;
      _backupExcludedPath = root.path;
      // Never fail cache setup because backup exclusion failed. Paths stay
      // out of the log (plan §10.1).
      appLog('cache: backup exclusion not established (${e.runtimeType})');
      return false;
    }
  }

  /// Resolves (creating if needed) the cache root.
  ///
  /// Safe to call repeatedly; the result is not cached here because
  /// `FileCacheStore` already caches it.
  ///
  /// Throws a [StateError] if the platform reports no application-support
  /// directory, because there is nowhere to write the cache.
  Future<Directory> resolveRoot() async {
    final Directory root;

    final localAppData = _environment['LOCALAPPDATA'];
    if (_isWindows() && localAppData != null && localAppData.isNotEmpty) {
      // `dart:io` accepts forward slashes on Windows; using them keeps the
      // path deterministic across hosts and tests.
      root = Directory(
        '${_stripTrailingSeparators(localAppData)}/SPIGAA/cache',
      );
    } else {
      // Declared nullable so the guard below stays reachable if a future
      // `path_provider` release widens the return type.
      final Directory? support = await _applicationSupportDirectory();
      if (support == null) {
        throw StateError(
          'No application-support directory is available for the cache.',
        );
      }
      root = Directory('${support.path}/cache');
    }

    await root.create(recursive: true);

    if (_isLinux()) {
      try {
        await _restrictPermissions(root);
      } catch (e) {
        // Never fail cache setup because hardening failed. Paths stay out of
        // the log (plan §10.1).
        appLog('cache: chmod failed (${e.runtimeType})');
      }
    }

    if (_isIOS()) {
      // The exclusion is established before the root is handed out, so the
      // first write already knows whether the guarantee holds. A failure is
      // not fatal here: the root is still needed to read and to delete the
      // data that is already there.
      await isBackupExcluded(root);
    }

    return root;
  }
}

/// Removes trailing `/` and `\` so joining never produces a doubled
/// separator. A root such as `/` is left untouched.
String _stripTrailingSeparators(String path) {
  var end = path.length;
  while (end > 1 && (path[end - 1] == '/' || path[end - 1] == '\\')) {
    end--;
  }
  return path.substring(0, end);
}

bool _defaultIsWindows() => Platform.isWindows;

bool _defaultIsLinux() => Platform.isLinux;

bool _defaultIsIOS() => Platform.isIOS;

/// Best-effort Unix-only hardening: restricts the cache root to its owner.
///
/// A no-op where `chmod` is absent (for example on a host without a POSIX
/// tool chain) because every failure is swallowed. It never throws.
Future<void> _chmod700(Directory root) async {
  try {
    await Process.run('chmod', <String>['700', root.path]);
  } catch (_) {
    // Best effort only.
  }
}

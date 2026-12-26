/// Dart bridge to the Android foreground-service notification used by the
/// classic cache background worker.
///
/// The notification is owned by WorkManager's foreground service; this bridge
/// only updates that existing notification by stable ID/channel with real sync
/// stages from [ClassicSyncProgress]. Failures (permission denied, dismissed
/// notification, missing platform implementation) are best-effort and never
/// change the background sync result.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:spigaa/domain/classic_sync_progress.dart';
import 'package:spigaa_cache_notification/spigaa_cache_notification.dart';

/// Native notification operations. Implementations must not throw for
/// permission denial or a dismissed notification; they report `false`.
abstract interface class ClassicCacheNotificationClient {
  Future<String?> begin({required String channelName});

  Future<bool> update({
    required String token,
    required String title,
    required String text,
    required String channelName,
    int? completed,
    int? total,
  });

  Future<bool> end(String token);

  Future<bool> clearIfIdle();
}

class MethodChannelClassicCacheNotificationClient implements ClassicCacheNotificationClient {
  const MethodChannelClassicCacheNotificationClient([
    this.channel = const MethodChannel(cacheNotificationChannelName),
  ]);

  final MethodChannel channel;

  Future<T?> _invoke<T>(String method, [Object? arguments]) async {
    try {
      return await channel.invokeMethod<T>(method, arguments);
    } catch (error) {
      if (kDebugMode) {
        debugPrint(
          '[spigaa/cache] notification bridge $method failed: '
          '${error.runtimeType}',
        );
      }
      return null;
    }
  }

  @override
  Future<String?> begin({required String channelName}) =>
      _invoke<String>('begin', {'channelName': channelName});

  @override
  Future<bool> update({
    required String token,
    required String title,
    required String text,
    required String channelName,
    int? completed,
    int? total,
  }) async {
    final updated = await _invoke<bool>('update', {
      'token': token,
      'title': title,
      'text': text,
      'channelName': channelName,
      'completed': completed,
      'total': total,
    });
    return updated ?? false;
  }

  @override
  Future<bool> end(String token) async {
    final ended = await _invoke<bool>('end', {'token': token});
    return ended ?? false;
  }

  @override
  Future<bool> clearIfIdle() async {
    final cleared = await _invoke<bool>('clearIfIdle');
    return cleared ?? false;
  }
}

/// Best-effort cleanup of an orphaned cache notification when no worker owns
/// the foreground service (for example after logout/account switch).
Future<bool> clearClassicCacheBackgroundNotificationIfIdle({
  ClassicCacheNotificationClient? client,
}) async {
  try {
    return await (client ?? const MethodChannelClassicCacheNotificationClient()).clearIfIdle();
  } catch (_) {
    return false;
  }
}

/// Serializes progress updates for one background worker operation and owns
/// its operation token lifecycle (`begin` → ordered `update`s → `end`).
class ClassicCacheNotificationReporter {
  ClassicCacheNotificationReporter({
    required this.client,
    required this.title,
    required this.channelName,
    required this.formatText,
  });

  final ClassicCacheNotificationClient client;
  final String title;
  final String channelName;
  final String Function(ClassicSyncProgress progress) formatText;

  String? _token;
  bool _started = false;
  bool _finished = false;
  bool _disabled = false;
  ClassicSyncProgress? _lastReported;
  Future<void> _queue = Future<void>.value();

  /// Whether updates can still reach an active notification.
  bool get isEnabled => _token != null && !_disabled && !_finished;

  @visibleForTesting
  String? get token => _token;

  Future<void> start() async {
    if (_started) return;
    _started = true;
    try {
      final token = await client.begin(channelName: channelName);
      if (token == null || token.isEmpty) {
        _disabled = true;
        return;
      }
      _token = token;
    } catch (error) {
      if (kDebugMode) {
        debugPrint(
          '[spigaa/cache] notification begin failed: ${error.runtimeType}',
        );
      }
      _disabled = true;
    }
  }

  /// Queues a progress update. Calls after [finish], after a rejected [start],
  /// or without a token are ignored. A native `false` (permission denied,
  /// dismissed notification, or a foreground notification that WorkManager has
  /// not posted yet) does not disable later stage reports: the native side
  /// re-checks that the notification is still active before every update and
  /// never re-posts it, so retrying on a later stage is safe and avoids
  /// losing all progress to the start-up post race.
  void report(ClassicSyncProgress progress) {
    if (_finished || _disabled || _token == null) return;
    if (_lastReported == progress) return;
    _lastReported = progress;
    final token = _token!;
    final text = formatText(progress);
    final completed = progress.isDeterminate ? progress.completed : null;
    final total = progress.isDeterminate ? progress.total : null;
    _enqueue(() async {
      if (_disabled) return;
      try {
        await client.update(
          token: token,
          title: title,
          text: text,
          channelName: channelName,
          completed: completed,
          total: total,
        );
      } catch (error) {
        if (kDebugMode) {
          debugPrint(
            '[spigaa/cache] notification update failed: '
            '${error.runtimeType}',
          );
        }
        _disabled = true;
      }
    });
  }

  /// Ends the operation token and waits for every queued update/end call.
  Future<void> finish() async {
    if (_finished) return _queue;
    _finished = true;
    final token = _token;
    _token = null;
    if (token != null) {
      _enqueue(() async {
        try {
          await client.end(token);
        } catch (_) {
          // Ending notification ownership is best-effort.
        }
      });
    }
    await _queue;
  }

  void _enqueue(Future<void> Function() action) {
    _queue = _queue.then((_) => action()).catchError((Object _) {});
  }
}

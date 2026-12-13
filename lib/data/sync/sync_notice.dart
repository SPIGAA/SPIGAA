/// In-app change notifications (plan §2, §8).
///
/// A [SyncNotice] is a small, disposable description of a synchronization
/// event. It is not a second data source: screens keep rendering the cache and
/// the coordinator's values, and a notice only says what happened. The
/// coordinator owns the feed; presentation is a thin surface.
library;

import 'package:crypto/crypto.dart';

/// What a notice describes.
enum SyncNoticeKind {
  /// A network attempt started (queued or already syncing).
  started,

  /// A fetch completed and was persisted; the digest did not change.
  succeeded,

  /// A fetch completed and the persisted value differs from the previous one.
  changed,

  /// The last attempt failed and there is no usable cached value to fall back
  /// on.
  failed,

  /// The last attempt failed while a usable cached value remains on screen.
  staleOffline,
}

/// One concise synchronization event.
class SyncNotice {
  /// Creates a notice.
  const SyncNotice({
    required this.kind,
    required this.resource,
    required this.at,
    this.scopeTag,
  });

  /// What happened.
  final SyncNoticeKind kind;

  /// Stable resource id (`grades`, `courses`, ...).
  final String resource;

  /// When the event happened (UTC).
  final DateTime at;

  /// Hashed scope identifier, when the resource is scoped. The raw
  /// `courseSectionId` never enters a notice, so it can be logged or shown
  /// safely (plan §10.1).
  final String? scopeTag;

  @override
  String toString() =>
      'SyncNotice(${kind.name}, $resource, ${scopeTag ?? '-'}, $at)';
}

/// Hashes a scope identifier down to a stable, meaningless-outside-install tag.
///
/// Mirrors the plan's `scopeTag = sha256(value)[0..8]` rule.
String scopeTagFor(String? scope) {
  if (scope == null || scope.isEmpty) return '';
  return sha256.convert(scope.codeUnits).toString().substring(0, 8);
}

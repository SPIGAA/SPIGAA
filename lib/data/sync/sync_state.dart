/// The three independent axes that describe a cached resource (plan §6.4).
///
/// Freshness is age-driven, activity describes what is happening right now and
/// outcome describes the last completed attempt. Conflating them is what makes
/// an offline cache either look current or disappear while a refresh runs.
library;

/// Age-driven freshness of the cached value.
enum Freshness {
  /// Nothing usable is stored (or the account is not bound).
  unknown,

  /// Within the resource's soft TTL.
  fresh,

  /// Past the soft TTL: still usable, a refresh is desirable.
  stale,

  /// Past the resource's max trusted age: still usable as a fallback, but the
  /// UI should label it as unverified. Never reached by a failed request.
  unverified,
}

/// What the coordinator is doing right now.
enum SyncActivity { idle, queued, syncing }

/// Outcome of the last completed synchronization attempt.
enum SyncOutcome {
  none,
  success,
  authoritativeEmpty,
  unchanged,
  incomplete,
  offline,
  sessionExpired,
  formatError,
  persistenceError,
  cancelled,
}

/// Immutable snapshot of a resource's freshness, activity and last outcome.
class SyncState {
  /// Creates a state snapshot.
  const SyncState({
    this.freshness = Freshness.unknown,
    this.activity = SyncActivity.idle,
    this.lastOutcome = SyncOutcome.none,
    this.lastSuccessAt,
    this.consecutiveIncomplete = 0,
  });

  /// Age-driven freshness.
  final Freshness freshness;

  /// What is happening right now.
  final SyncActivity activity;

  /// Result of the last completed attempt.
  final SyncOutcome lastOutcome;

  /// When the resource was last validated successfully. A failed attempt never
  /// changes it.
  final DateTime? lastSuccessAt;

  /// How many incomplete results arrived in a row. Three escalate to a visible
  /// error in the status surface (plan §6.3).
  final int consecutiveIncomplete;

  /// Whether the value may be rendered (anything except [Freshness.unknown]).
  bool get hasUsableValue => freshness != Freshness.unknown;

  /// Returns a copy with the supplied axes replaced.
  SyncState copyWith({
    Freshness? freshness,
    SyncActivity? activity,
    SyncOutcome? lastOutcome,
    DateTime? lastSuccessAt,
    bool clearLastSuccessAt = false,
    int? consecutiveIncomplete,
  }) {
    return SyncState(
      freshness: freshness ?? this.freshness,
      activity: activity ?? this.activity,
      lastOutcome: lastOutcome ?? this.lastOutcome,
      lastSuccessAt: clearLastSuccessAt
          ? null
          : (lastSuccessAt ?? this.lastSuccessAt),
      consecutiveIncomplete:
          consecutiveIncomplete ?? this.consecutiveIncomplete,
    );
  }

  @override
  String toString() =>
      'SyncState(freshness: ${freshness.name}, activity: ${activity.name}, '
      'outcome: ${lastOutcome.name}, lastSuccessAt: $lastSuccessAt, '
      'incomplete: $consecutiveIncomplete)';
}

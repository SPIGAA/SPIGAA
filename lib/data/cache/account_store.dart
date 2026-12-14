/// Canonical account identity and its persisted session record.
///
/// The account key is derived from the meu IFSC login name only (plan §4).
/// `studentId` is a verification witness, never an identity source: it
/// confirms that the binding still describes the account the API returns.
///
/// The binding and the session tokens live in ONE `SharedPreferences` value
/// (`account_state_v1`) written with a single `setString`, so they can never
/// diverge. The install salt is a separate, install-scoped value: it must
/// survive logout so a later login maps to the same directory, while a
/// reinstall produces a different key and orphans the old directories.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../logging.dart';

/// Thrown when the persisted account record cannot be decoded.
class AccountStateException implements Exception {
  /// Creates an exception with a human-readable [message].
  const AccountStateException(this.message);

  /// Description of the failure.
  final String message;

  @override
  String toString() => 'AccountStateException: $message';
}

/// One account's persisted binding together with its session tokens.
class CachedAccount {
  /// Creates a record.
  const CachedAccount({
    required this.accountKey,
    required this.usernameHash,
    required this.accessToken,
    required this.refreshToken,
    required this.expiresAt,
    this.studentId,
  });

  /// Directory-safe identity of the account.
  ///
  /// Derived from the normalized login name and the install salt; never the
  /// raw matrícula and never the student id.
  final String accountKey;

  /// `sha256:<hex>` of the normalized login name.
  final String usernameHash;

  /// Verification witness: the student id the provider reported.
  ///
  /// Null until the first successful load.
  final int? studentId;

  /// OAuth access token.
  final String accessToken;

  /// OAuth refresh token; may be empty.
  final String refreshToken;

  /// Moment the access token expires (UTC).
  final DateTime expiresAt;

  /// Converts the record to its on-disk shape.
  Map<String, Object?> toJson() => <String, Object?>{
    'v': 1,
    'accountKey': accountKey,
    'usernameHash': usernameHash,
    'studentId': studentId,
    'access': accessToken,
    'refresh': refreshToken,
    'expiresAt': expiresAt.toUtc().millisecondsSinceEpoch,
  };

  /// Decodes a record.
  ///
  /// Throws [AccountStateException] for every malformed shape; never a raw
  /// [TypeError] or [CastError].
  factory CachedAccount.fromJson(Object? json) {
    if (json is! Map) {
      throw const AccountStateException('Account record is not a map');
    }
    final map = json as Map<Object?, Object?>;
    final version = map['v'];
    if (version is! int || version != 1) {
      throw const AccountStateException('Unsupported account record version');
    }
    final accountKey = map['accountKey'];
    if (accountKey is! String || accountKey.isEmpty) {
      throw const AccountStateException('Missing or empty "accountKey"');
    }
    final usernameHash = map['usernameHash'];
    if (usernameHash is! String || usernameHash.isEmpty) {
      throw const AccountStateException('Missing or empty "usernameHash"');
    }
    final access = map['access'];
    if (access is! String) {
      throw const AccountStateException('Missing "access"');
    }
    final refresh = map['refresh'];
    if (refresh is! String) {
      throw const AccountStateException('Missing "refresh"');
    }
    final expiresAt = map['expiresAt'];
    if (expiresAt is! int) {
      throw const AccountStateException('Missing or non-integer "expiresAt"');
    }
    final studentId = map['studentId'];
    if (studentId != null && studentId is! int) {
      throw const AccountStateException('"studentId" must be an integer');
    }
    return CachedAccount(
      accountKey: accountKey,
      usernameHash: usernameHash,
      studentId: studentId as int?,
      accessToken: access,
      refreshToken: refresh,
      expiresAt: DateTime.fromMillisecondsSinceEpoch(expiresAt, isUtc: true),
    );
  }

  /// Returns a copy with the given fields replaced.
  CachedAccount copyWith({
    int? studentId,
    String? accessToken,
    String? refreshToken,
    DateTime? expiresAt,
  }) => CachedAccount(
    accountKey: accountKey,
    usernameHash: usernameHash,
    studentId: studentId ?? this.studentId,
    accessToken: accessToken ?? this.accessToken,
    refreshToken: refreshToken ?? this.refreshToken,
    expiresAt: expiresAt ?? this.expiresAt,
  );
}

/// Reads and writes the canonical account record.
class AccountStore {
  /// Creates a store.
  ///
  /// [prefs] is injectable for tests; [random] makes the install salt
  /// reproducible in tests; [hasCachedData] reports whether the persistent
  /// cache still holds data for any account.
  AccountStore({
    SharedPreferences? prefs,
    Random? random,
    Future<bool> Function()? hasCachedData,
  }) : this._(prefs, random ?? Random.secure(), hasCachedData);

  AccountStore._(this._prefs, this._random, this._hasCachedData);

  final SharedPreferences? _prefs;
  final Random _random;
  final Future<bool> Function()? _hasCachedData;

  /// Salt creations in flight, keyed by the preferences they write to.
  ///
  /// Two stores over the same preferences (a re-created [AppState], a test
  /// helper) must never generate two different salts: the loser would derive
  /// a different account key and orphan the cache.
  static final Map<SharedPreferences, Future<String>> _saltCreations =
      <SharedPreferences, Future<String>>{};

  /// Mutations in flight, keyed by the preferences they write to.
  ///
  /// `save` reads the previous value and may roll it back after a failed
  /// persistence attempt. A concurrent `clear` must not interleave with that
  /// read/rollback pair, or a failed save could resurrect a record that logout
  /// already deleted. Serializing every canonical mutation on the same
  /// preferences instance also keeps the purge-marker list consistent.
  static final Map<SharedPreferences, Future<void>> _writeChains =
      <SharedPreferences, Future<void>>{};

  /// Runs [operation] after every previously queued mutation on [prefs].
  Future<T> _serializeWrite<T>(
    Future<T> Function(SharedPreferences prefs) operation,
  ) async {
    final prefs = await _preferences;
    final previous = _writeChains[prefs] ?? Future<void>.value();
    final completer = Completer<T>();
    late final Future<void> next;
    next = previous.then((_) async {
      try {
        completer.complete(await operation(prefs));
      } catch (error, stack) {
        completer.completeError(error, stack);
      } finally {
        // Remove the entry only if no newer mutation appended to the chain.
        if (identical(_writeChains[prefs], next)) {
          _writeChains.remove(prefs);
        }
      }
    });
    _writeChains[prefs] = next;
    return completer.future;
  }

  /// Preference key of the atomic account record.
  static const String stateKey = 'account_state_v1';

  /// Preference key of the install-scoped salt.
  static const String installSaltKey = 'cache_install_salt';

  /// Preference key of the account keys whose directory still has to be
  /// deleted.
  ///
  /// A purge that fails must stay retryable: the directory still holds the
  /// previous session's academic records, and a later login with the same
  /// derived key would find them. The marker keeps that obligation alive
  /// across restarts without keeping a credential.
  static const String pendingPurgesKey = 'pending_cache_purges_v1';

  /// Returns the preferences instance to use.
  Future<SharedPreferences> get _preferences async =>
      _prefs ?? await SharedPreferences.getInstance();

  /// Returns the install salt, creating it on first use.
  ///
  /// The salt is stable for the lifetime of the installation. A missing or
  /// malformed salt is only replaced while the cache is empty; otherwise the
  /// replacement would derive a different account key and orphan the data
  /// that is still on disk.
  Future<String> _installSalt() async {
    final prefs = await _preferences;
    final existing = prefs.getString(installSaltKey);
    if (existing != null) {
      if (_isValidSalt(existing)) return existing;
      if (await _cacheHoldsData()) {
        throw const AccountStateException(
          'The install salt is corrupt and cached data still exists',
        );
      }
    } else if (await _cacheHoldsData()) {
      throw const AccountStateException(
        'The install salt is missing and cached data still exists',
      );
    }
    // The creation is shared process-wide per preferences instance, so two
    // concurrent initializations cannot produce two different salts.
    final pending = _saltCreations[prefs];
    if (pending != null) return pending;
    final future = _createSalt(prefs);
    _saltCreations[prefs] = future;
    try {
      return await future;
    } finally {
      if (identical(_saltCreations[prefs], future)) {
        _saltCreations.remove(prefs);
      }
    }
  }

  /// Generates a salt, persists it, and returns the persisted value.
  ///
  /// The persisted value is read back because another writer may have won
  /// the race: the stored salt is the only truth.
  Future<String> _createSalt(SharedPreferences prefs) async {
    final bytes = List<int>.generate(16, (_) => _random.nextInt(256));
    final salt = base64Url.encode(bytes).replaceAll('=', '');
    final written = await prefs.setString(installSaltKey, salt);
    if (!written) {
      throw const AccountStateException(
        'The install salt could not be persisted',
      );
    }
    return prefs.getString(installSaltKey) ?? salt;
  }

  /// Whether the persistent cache still holds data for any account.
  Future<bool> _cacheHoldsData() async {
    final probe = _hasCachedData;
    if (probe == null) return false;
    try {
      return await probe();
    } catch (error) {
      // An unreadable cache counts as "data may exist": replacing the salt
      // would then silently orphan it.
      appLog('account: cache probe failed (${error.runtimeType})');
      return true;
    }
  }

  /// Whether [value] is a well-formed install salt.
  ///
  /// A salt is 16 random bytes encoded as base64url without padding.
  static bool _isValidSalt(String value) {
    if (value.isEmpty) return false;
    try {
      final decoded = base64Url.decode(base64.normalize(value));
      return decoded.length == 16;
    } on FormatException {
      return false;
    }
  }

  /// Returns the canonical account key for [username].
  ///
  /// The same login name always maps to the same key within one install;
  /// different names map to different keys.
  Future<String> accountKeyFor(String username) async {
    final normalized = username.trim().toLowerCase();
    if (normalized.isEmpty) {
      throw ArgumentError('username must not be empty');
    }
    final salt = await _installSalt();
    return _deriveAccountKey(normalized, salt);
  }

  /// Derives the key from an already normalized name and the install salt.
  String _deriveAccountKey(String normalized, String salt) {
    final digest = sha256.convert(utf8.encode('$normalized|$salt')).bytes;
    return _base32Encode(digest).toLowerCase().substring(0, 20);
  }

  /// Reads the persisted record.
  ///
  /// Returns null when nothing is stored. A corrupt record is removed and
  /// reported as null, because a half-readable binding must never be used.
  Future<CachedAccount?> read() async {
    final prefs = await _preferences;
    final raw = prefs.getString(stateKey);
    if (raw == null) return null;
    try {
      return CachedAccount.fromJson(jsonDecode(raw));
    } on AccountStateException catch (e) {
      appLog('account: corrupt record removed (${e.runtimeType})');
      await prefs.remove(stateKey);
      return null;
    } on FormatException catch (e) {
      appLog('account: corrupt record removed (${e.runtimeType})');
      await prefs.remove(stateKey);
      return null;
    }
  }

  /// Writes [account] as the single atomic record.
  Future<void> save(CachedAccount account) async {
    _validateAccountKey(account.accountKey);
    await _serializeWrite((prefs) async {
      final previous = prefs.getString(stateKey);
      try {
        final saved = await prefs.setString(
          stateKey,
          jsonEncode(account.toJson()),
        );
        if (!saved) {
          throw StateError('Could not persist the canonical account record');
        }
      } catch (_) {
        // SharedPreferences updates its process-local cache before asking the
        // platform to persist. Restore the previous cached value on failure so
        // a later read in this process cannot treat the rejected replacement
        // as canonical. The durable old value remains authoritative as well.
        // The write chain guarantees no clear() interleaved between the read
        // above and this rollback.
        try {
          if (previous == null) {
            await prefs.remove(stateKey);
          } else {
            await prefs.setString(stateKey, previous);
          }
        } catch (_) {
          // The original persistence error is the relevant failure.
        }
        rethrow;
      }
    });
  }

  /// Binds [username] to a new record and returns it.
  ///
  /// The record is written with one `setString`; the caller owns purging a
  /// previous account's directory.
  Future<CachedAccount> bind({
    required String username,
    required String accessToken,
    required String refreshToken,
    required DateTime expiresAt,
    int? studentId,
  }) async {
    final normalized = username.trim().toLowerCase();
    if (normalized.isEmpty) {
      throw ArgumentError('username must not be empty');
    }
    final salt = await _installSalt();
    final account = CachedAccount(
      accountKey: _deriveAccountKey(normalized, salt),
      usernameHash: _hashUsername(normalized),
      studentId: studentId,
      accessToken: accessToken,
      refreshToken: refreshToken,
      expiresAt: expiresAt,
    );
    await save(account);
    return account;
  }

  /// Removes the account record.
  ///
  /// The install salt survives: a later login maps to the same directory.
  /// The pending-purge list survives too: it is a deletion obligation, not a
  /// session.
  Future<void> clear() async {
    await _serializeWrite((prefs) async {
      await prefs.remove(stateKey);
    });
  }

  /// The account keys whose cache directory could not be deleted.
  Future<List<String>> pendingPurges() async {
    final prefs = await _preferences;
    final stored = prefs.getStringList(pendingPurgesKey);
    if (stored == null) return const <String>[];
    return stored.where((key) => key.isNotEmpty).toList(growable: false);
  }

  /// Records that [accountKey]'s directory still has to be deleted.
  Future<void> markPurgePending(String accountKey) async {
    if (accountKey.isEmpty) return;
    await _serializeWrite((prefs) async {
      final pending = prefs.getStringList(pendingPurgesKey) ?? <String>[];
      if (pending.contains(accountKey)) return;
      final saved = await prefs.setStringList(pendingPurgesKey, <String>[
        ...pending,
        accountKey,
      ]);
      if (!saved) {
        throw StateError('Could not persist the pending cache purge');
      }
    });
  }

  /// Removes [accountKey] from the pending purges.
  Future<void> clearPurgePending(String accountKey) async {
    await _serializeWrite((prefs) async {
      final pending = prefs.getStringList(pendingPurgesKey);
      if (pending == null) return;
      if (!pending.contains(accountKey)) return;
      final remaining = pending.where((key) => key != accountKey).toList();
      if (remaining.isEmpty) {
        await prefs.remove(pendingPurgesKey);
        return;
      }
      await prefs.setStringList(pendingPurgesKey, remaining);
    });
  }

  /// Hashes a normalized login name for logging and verification.
  String _hashUsername(String normalized) =>
      'sha256:${sha256.convert(utf8.encode(normalized))}';

  /// Rejects a key that could escape its directory.
  void _validateAccountKey(String value) {
    if (value.isEmpty) {
      throw ArgumentError('accountKey must not be empty');
    }
    if (value.startsWith('.')) {
      throw ArgumentError('accountKey must not start with "."');
    }
    if (value.contains('/') || value.contains('\\')) {
      throw ArgumentError('accountKey must not contain path separators');
    }
    if (value.contains('..')) {
      throw ArgumentError('accountKey must not contain ".."');
    }
    if (value.codeUnits.any((c) => c < 32 || c == 127)) {
      throw ArgumentError('accountKey must not contain control characters');
    }
  }
}

/// RFC 4648 base32 alphabet (no padding).
const String _base32Alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567';

/// Encodes [bytes] with RFC 4648 base32, without padding.
String _base32Encode(List<int> bytes) {
  final buffer = StringBuffer();
  var value = 0;
  var bits = 0;
  for (final byte in bytes) {
    value = (value << 8) | byte;
    bits += 8;
    while (bits >= 5) {
      buffer.write(_base32Alphabet[(value >> (bits - 5)) & 31]);
      bits -= 5;
    }
  }
  if (bits > 0) {
    buffer.write(_base32Alphabet[(value << (5 - bits)) & 31]);
  }
  return buffer.toString();
}

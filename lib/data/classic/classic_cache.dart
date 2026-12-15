/// Durable, account-scoped cache for parsed SIGAA data.
///
/// Only plain parsed data is stored. HTML, cookies, credentials, JSF forms and
/// `javax.faces.ViewState` are deliberately outside this cache.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../logging.dart';

const int _cacheSchemaVersion = 1;
const int _maxStoredChanges = 100;

/// Storage boundary so tests can exercise cache semantics without touching
/// platform directories or files.
abstract interface class ClassicCacheStorage {
  Future<Map<String, dynamic>?> read(String accountScope);
  Future<void> write(String accountScope, Map<String, dynamic> value);
  Future<void> delete(String accountScope);
}

/// JSON file storage under the app support directory, outside the user-visible
/// documents/downloads area. Writes use a temporary file and backup rename so
/// a process interruption cannot leave a half-written snapshot.
class FileClassicCacheStorage implements ClassicCacheStorage {
  FileClassicCacheStorage({Directory? rootDirectory})
    : _rootDirectory = rootDirectory;

  Directory? _rootDirectory;
  bool _backupExclusionApplied = false;

  Future<Directory> _directory() async {
    final root = _rootDirectory ?? await getApplicationSupportDirectory();
    _rootDirectory = root;
    final directory = Directory('${root.path}/spigaa/classic-cache');
    await directory.create(recursive: true);
    await _excludeFromBackup(directory);
    return directory;
  }

  Future<void> _excludeFromBackup(Directory directory) async {
    if (!Platform.isIOS || _backupExclusionApplied) return;
    try {
      await const MethodChannel('student_portal/classic_cache')
          .invokeMethod<void>('excludeFromBackup', {'path': directory.path});
      _backupExclusionApplied = true;
    } catch (error) {
      // Cache availability must not depend on a platform backup flag.
      appLog(
        'classicCache: backup exclusion unavailable (${error.runtimeType})',
      );
    }
  }

  Future<File> _file(String accountScope) async {
    final directory = await _directory();
    return File('${directory.path}/$accountScope.json');
  }

  @override
  Future<Map<String, dynamic>?> read(String accountScope) async {
    final file = await _file(accountScope);
    final candidates = [file, File('${file.path}.bak')];
    for (final candidate in candidates) {
      try {
        if (!await candidate.exists()) continue;
        final decoded = jsonDecode(await candidate.readAsString());
        if (decoded is! Map) continue;
        final result = Map<String, dynamic>.from(decoded);
        if (result['version'] != _cacheSchemaVersion ||
            result['resources'] is! Map) {
          continue;
        }
        if (candidate.path != file.path) {
          // Heal a corrupt/missing primary file while the known-good backup
          // is still present. If this copy is interrupted, the backup remains
          // available for the next read.
          try {
            await file.writeAsString(jsonEncode(result), flush: true);
          } catch (error) {
            appLog(
              'classicCache: backup recovery failed (${error.runtimeType})',
            );
          }
        }
        return result;
      } catch (error) {
        appLog('classicCache: read failed (${error.runtimeType})');
      }
    }
    return null;
  }

  @override
  Future<void> write(String accountScope, Map<String, dynamic> value) async {
    final target = await _file(accountScope);
    final temporary = File('${target.path}.tmp');
    final backup = File('${target.path}.bak');
    try {
      await temporary.writeAsString(jsonEncode(value), flush: true);
      // Keep a recovery copy until the new target has been committed. This
      // also covers a previous interrupted write that left only `.bak`.
      if (await target.exists()) {
        if (await backup.exists()) await backup.delete();
        await target.rename(backup.path);
      }
      try {
        await temporary.rename(target.path);
        if (await backup.exists()) await backup.delete();
      } catch (_) {
        if (!await target.exists() && await backup.exists()) {
          await backup.rename(target.path);
        }
        rethrow;
      }
    } catch (error) {
      appLog('classicCache: write failed (${error.runtimeType})');
      try {
        if (await temporary.exists()) await temporary.delete();
      } catch (_) {
        // Best-effort cleanup only.
      }
      rethrow;
    }
  }

  @override
  Future<void> delete(String accountScope) async {
    final file = await _file(accountScope);
    for (final candidate in [
      file,
      File('${file.path}.tmp'),
      File('${file.path}.bak'),
    ]) {
      try {
        if (await candidate.exists()) await candidate.delete();
      } catch (error) {
        appLog('classicCache: delete failed (${error.runtimeType})');
      }
    }
  }
}

/// A user-visible change found by comparing a fresh scrape with the previous
/// successful snapshot.
class ClassicCacheChange {
  const ClassicCacheChange({
    required this.id,
    required this.resource,
    required this.kind,
    required this.itemId,
    required this.title,
    required this.detectedAt,
    this.seen = false,
  });

  final String id;
  final String resource;
  final String kind;
  final String itemId;
  final String title;
  final DateTime detectedAt;
  final bool seen;

  ClassicCacheChange copyWith({bool? seen}) => ClassicCacheChange(
    id: id,
    resource: resource,
    kind: kind,
    itemId: itemId,
    title: title,
    detectedAt: detectedAt,
    seen: seen ?? this.seen,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'resource': resource,
    'kind': kind,
    'itemId': itemId,
    'title': title,
    'detectedAt': detectedAt.toIso8601String(),
    'seen': seen,
  };

  factory ClassicCacheChange.fromJson(Map<String, dynamic> json) =>
      ClassicCacheChange(
        id: json['id'] as String? ?? '',
        resource: json['resource'] as String? ?? '',
        kind: json['kind'] as String? ?? 'updated',
        itemId: json['itemId'] as String? ?? '',
        title: json['title'] as String? ?? '',
        detectedAt:
            DateTime.tryParse(json['detectedAt'] as String? ?? '') ??
            DateTime.fromMillisecondsSinceEpoch(0),
        seen: json['seen'] as bool? ?? false,
      );
}

class _CachedResource {
  const _CachedResource({
    required this.updatedAt,
    required this.data,
    required this.complete,
    required this.hasComparisonBaseline,
  });

  final DateTime updatedAt;
  final Map<String, dynamic> data;
  final bool complete;
  final bool hasComparisonBaseline;

  Map<String, dynamic> toJson() => {
    'updatedAt': updatedAt.toIso8601String(),
    'data': data,
    'complete': complete,
    'hasComparisonBaseline': hasComparisonBaseline,
  };

  factory _CachedResource.fromJson(Map<String, dynamic> json) {
    final data = json['data'];
    if (data is! Map) throw const FormatException('Invalid cache resource');
    return _CachedResource(
      updatedAt:
          DateTime.tryParse(json['updatedAt'] as String? ?? '') ??
          DateTime.fromMillisecondsSinceEpoch(0),
      data: Map<String, dynamic>.from(data),
      complete: json['complete'] as bool? ?? true,
      // Older snapshots treated every complete resource as a baseline.
      hasComparisonBaseline:
          json['hasComparisonBaseline'] as bool? ??
          (json['complete'] as bool? ?? true),
    );
  }
}

/// Owns the active account's snapshot, diff history, freshness metadata and
/// serialized writes. The username is never persisted: it is converted to a
/// SHA-256 scope used only as the cache filename.
class ClassicCacheRepository {
  ClassicCacheRepository({
    ClassicCacheStorage? storage,
    DateTime Function()? clock,
  }) : _storage = storage ?? FileClassicCacheStorage(),
       _clock = clock ?? DateTime.now;

  final ClassicCacheStorage _storage;
  final DateTime Function() _clock;
  final Map<String, _CachedResource> _resources = {};
  final List<ClassicCacheChange> _changes = [];

  String? _accountScope;
  bool _loaded = false;
  int _activationGeneration = 0;
  Future<void> _writeQueue = Future<void>.value();
  int _changeSequence = 0;

  bool get isActive => _accountScope != null && _loaded;

  /// True when at least one parsed resource is available for the active
  /// account. This is intentionally independent of freshness: stale snapshots
  /// are still useful when the device has no network connection.
  bool get hasCachedData => isActive && _resources.isNotEmpty;

  List<String> get cachedResources =>
      isActive ? List<String>.unmodifiable(_resources.keys) : const [];

  List<ClassicCacheChange> get changes =>
      List<ClassicCacheChange>.unmodifiable(_changes.reversed);

  int get unseenChangeCount => _changes.where((change) => !change.seen).length;

  /// Switches to the cache belonging to [username]. An empty username disables
  /// persistence. A different account always gets a clean in-memory view.
  static String scopeHashForUsername(String username) =>
      sha256.convert(utf8.encode(username.trim().toLowerCase())).toString();

  Future<void> activate(String username) async {
    final normalized = username.trim().toLowerCase();
    if (normalized.isEmpty) {
      deactivate();
      return;
    }
    await activateHashedScope(scopeHashForUsername(normalized));
  }

  /// Reactivates a previously derived account scope without keeping the
  /// original username in preferences. Only a SHA-256 hex digest is accepted.
  Future<void> activateHashedScope(String scope) async {
    if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(scope)) {
      deactivate();
      return;
    }
    if (_accountScope == scope && _loaded) return;

    final generation = ++_activationGeneration;
    _accountScope = scope;
    _loaded = false;
    _resources.clear();
    _changes.clear();
    _changeSequence = 0;

    try {
      // Complete writes from the previously active scope before reading this
      // one, so relinking the same username cannot race its last snapshot.
      await _writeQueue;
      final snapshot = await _storage.read(scope);
      if (generation != _activationGeneration) return;
      if (snapshot != null) {
        final resources = snapshot['resources'];
        if (resources is Map) {
          for (final entry in resources.entries) {
            if (entry.key is! String || entry.value is! Map) continue;
            try {
              _resources[entry.key as String] = _CachedResource.fromJson(
                Map<String, dynamic>.from(entry.value as Map),
              );
            } catch (_) {
              // Ignore only the malformed resource; other valid snapshots stay
              // usable and the next successful refresh will replace it.
            }
          }
        }
        final changes = snapshot['changes'];
        if (changes is List) {
          for (final item in changes) {
            if (item is! Map) continue;
            try {
              _changes.add(
                ClassicCacheChange.fromJson(Map<String, dynamic>.from(item)),
              );
            } catch (_) {
              // A malformed history item must not hide academic data.
            }
          }
        }
        _changeSequence = snapshot['changeSequence'] as int? ?? 0;
      }
    } catch (error) {
      appLog('classicCache: activation failed (${error.runtimeType})');
    }
    if (generation == _activationGeneration) _loaded = true;
  }

  void deactivate() {
    _activationGeneration++;
    _accountScope = null;
    _loaded = false;
    _resources.clear();
    _changes.clear();
    _changeSequence = 0;
  }

  Map<String, dynamic>? readResource(String resource) {
    if (!isActive) return null;
    final item = _resources[resource];
    return item == null ? null : Map<String, dynamic>.from(item.data);
  }

  /// Stores parsed data for one SIGAA class and one read-only tab. The class
  /// identifier is encoded into the key so it cannot create path separators or
  /// collide with another resource name.
  Map<String, dynamic>? readCourseResource(String courseSectionId, String tab) =>
      readResource(_courseResourceKey(courseSectionId, tab));

  bool isCourseResourceFresh(
    String courseSectionId,
    String tab,
    Duration ttl,
  ) => isFresh(_courseResourceKey(courseSectionId, tab), ttl);

  Future<void> writeCourseResource(
    String courseSectionId,
    String tab,
    Map<String, dynamic> data, {
    String? itemIdentityKey,
  }) => writeResource(
    _courseResourceKey(courseSectionId, tab),
    data,
    itemIdentityKey: itemIdentityKey,
  );

  bool hasCourseData(String courseSectionId) {
    if (!isActive) return false;
    final prefix = _courseResourcePrefix(courseSectionId);
    return _resources.keys.any((key) => key.startsWith(prefix));
  }

  static String _courseResourcePrefix(String courseSectionId) =>
      'course.${base64Url.encode(utf8.encode(courseSectionId)).replaceAll('=', '')}.';

  static String _courseResourceKey(String courseSectionId, String tab) {
    if (tab.isEmpty || tab.contains('.')) {
      throw ArgumentError.value(tab, 'tab', 'must be a non-empty token');
    }
    return '${_courseResourcePrefix(courseSectionId)}$tab';
  }

  DateTime? updatedAt(String resource) =>
      isActive ? _resources[resource]?.updatedAt : null;

  /// Whether the last snapshot contains a complete successful scrape.
  /// Partial data remains readable offline but never suppresses revalidation.
  bool isComplete(String resource) =>
      isActive && (_resources[resource]?.complete ?? false);

  bool isFresh(String resource, Duration ttl, {DateTime? now}) {
    final item = isActive ? _resources[resource] : null;
    if (item == null || !item.complete) return false;
    final age = (now ?? _clock()).difference(item.updatedAt);
    return age >= Duration.zero && age < ttl;
  }

  /// Commits a parsed snapshot. Incomplete snapshots remain useful offline
  /// but cannot establish the first comparison baseline; after a full baseline
  /// exists, partial writes can still report changes to the rows they contain.
  Future<void> writeResource(
    String resource,
    Map<String, dynamic> data, {
    String? itemIdentityKey,
    bool complete = true,
  }) async {
    if (!isActive) return;
    final previousResource = _resources[resource];
    // A resource first collected partially has no trustworthy comparison
    // baseline. Once a complete baseline exists, partial writes preserve it
    // while still comparing merged, known data (e.g. a single grade retry).
    final previous = previousResource?.hasComparisonBaseline == true
        ? previousResource!.data
        : null;
    final now = _clock();
    if (previous != null) {
      try {
        _recordChanges(
          resource,
          previous,
          data,
          itemIdentityKey: itemIdentityKey,
          detectedAt: now,
        );
      } catch (error) {
        // A malformed old entry must not prevent a fresh response from
        // replacing it or becoming available offline.
        appLog('classicCache: diff ignored (${error.runtimeType})');
      }
    }
    _resources[resource] = _CachedResource(
      updatedAt: now,
      data: _deepCopyMap(data),
      complete: complete,
      hasComparisonBaseline:
          complete || (previousResource?.hasComparisonBaseline ?? false),
    );
    await _persist();
  }

  /// Marks every visible change as seen without deleting its history.
  Future<void> markChangesSeen() async {
    if (!isActive || unseenChangeCount == 0) return;
    for (var i = 0; i < _changes.length; i++) {
      _changes[i] = _changes[i].copyWith(seen: true);
    }
    await _persist();
  }

  /// Deletes the active account's on-disk cache and clears all in-memory data.
  /// Called before credentials are removed during logout.
  Future<void> clearActiveAccount() async {
    final scope = _accountScope;
    _activationGeneration++;
    _accountScope = null;
    _loaded = false;
    _resources.clear();
    _changes.clear();
    _changeSequence = 0;
    if (scope == null) return;
    try {
      await _writeQueue;
      await _storage.delete(scope);
    } catch (error) {
      appLog('classicCache: clear failed (${error.runtimeType})');
    }
  }

  void _recordChanges(
    String resource,
    Map<String, dynamic> previous,
    Map<String, dynamic> current, {
    String? itemIdentityKey,
    required DateTime detectedAt,
  }) {
    final oldItems = previous['items'];
    final newItems = current['items'];
    if (oldItems is! List || newItems is! List) {
      if (_canonical(previous) != _canonical(current)) {
        _addChange(
          resource,
          'updated',
          resource,
          _resourceTitle(resource),
          detectedAt,
        );
      }
      return;
    }

    final identityKey = itemIdentityKey ?? _identityKey(resource);
    if (identityKey == null) return;
    final oldById = <String, Map<String, dynamic>>{};
    for (final value in oldItems) {
      if (value is Map) {
        final item = Map<String, dynamic>.from(value);
        final id = _itemId(resource, item, identityKey);
        if (id.isNotEmpty) oldById[id] = item;
      }
    }

    for (final value in newItems) {
      if (value is! Map) continue;
      final item = Map<String, dynamic>.from(value);
      final id = _itemId(resource, item, identityKey);
      if (id.isEmpty) continue;
      final old = oldById[id];
      final title = _itemTitle(resource, item);
      if (old == null) {
        _addChange(resource, 'added', id, title, detectedAt);
      } else if (_canonical(old) != _canonical(item)) {
        _addChange(resource, 'updated', id, title, detectedAt);
      }
    }
  }

  void _addChange(
    String resource,
    String kind,
    String itemId,
    String title,
    DateTime detectedAt,
  ) {
    _changeSequence++;
    _changes.add(
      ClassicCacheChange(
        id: '$_changeSequence-${detectedAt.microsecondsSinceEpoch}',
        resource: resource,
        kind: kind,
        itemId: itemId,
        title: title,
        detectedAt: detectedAt,
      ),
    );
    if (_changes.length > _maxStoredChanges) {
      _changes.removeRange(0, _changes.length - _maxStoredChanges);
    }
  }

  Future<void> _persist() async {
    final scope = _accountScope;
    if (scope == null || !_loaded) return;
    final snapshot = <String, dynamic>{
      'version': _cacheSchemaVersion,
      'resources': {
        for (final entry in _resources.entries)
          entry.key: entry.value.toJson(),
      },
      'changes': _changes.map((change) => change.toJson()).toList(),
      'changeSequence': _changeSequence,
    };
    final operation = _writeQueue.then((_) => _storage.write(scope, snapshot));
    _writeQueue = operation.catchError((Object error) {
      appLog('classicCache: persistence failed (${error.runtimeType})');
    });
    await _writeQueue;
  }

  static String? _identityKey(String resource) => switch (resource) {
    'courses' => 'courseSectionId',
    'news' => 'id',
    'activities' => 'identity',
    'attendance' => 'courseSectionId',
    'grades' => 'courseSectionId',
    'schedule' => 'weekday',
    // The same student can have more than one enrollment record across
    // academic periods; the enrollment number is the stable row identity.
    'enrollments' => 'enrollmentNumber',
    _ => null,
  };

  static String _itemId(
    String resource,
    Map<String, dynamic> item,
    String identityKey,
  ) {
    if (resource == 'attendance') {
      final course = item['course'];
      return course is Map
          ? (course[identityKey]?.toString() ?? '')
          : '';
    }
    return item[identityKey]?.toString() ?? '';
  }

  static String _itemTitle(String resource, Map<String, dynamic> item) {
    if (resource == 'attendance') {
      final course = item['course'];
      final name = course is Map ? course['name'] : null;
      return name is String ? name : 'Frequência';
    }
    final value = switch (resource) {
      'grades' => item['description'],
      'news' => item['title'],
      'activities' => item['title'],
      'courses' => item['name'],
      'schedule' => item['weekdayLabel'],
      'enrollments' => item['course'],
      _ => item['title'] ?? item['name'],
    };
    if (value is String && value.isNotEmpty) return value;
    return _resourceTitle(resource);
  }

  static String _resourceTitle(String resource) => switch (resource) {
    'academicSummary' => 'Resumo acadêmico',
    'attendance' => 'Frequência',
    'grades' => 'Notas',
    'news' => 'Notícias',
    'activities' => 'Atividades',
    'courses' => 'Disciplinas',
    _ when resource.startsWith('course.') => 'Dados da turma',
    'schedule' => 'Horário de aulas',
    'enrollments' => 'Matrícula',
    _ => 'Dados acadêmicos',
  };

  static String _canonical(Object? value) {
    if (value is Map) {
      final keys = value.keys.map((key) => key.toString()).toList()..sort();
      return '{${keys.map((key) => '${jsonEncode(key)}:${_canonical(value[key])}').join(',')}}';
    }
    if (value is List) return '[${value.map(_canonical).join(',')}]';
    return jsonEncode(value);
  }

  static Map<String, dynamic> _deepCopyMap(Map<String, dynamic> value) =>
      Map<String, dynamic>.from(jsonDecode(jsonEncode(value)) as Map);
}

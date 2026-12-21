// Background classic-cache sync: WorkManager scheduling/routing and the
// worker lifecycle over fake classic transports and a temporary cache.

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:spigaa/core/contracts/classic_source.dart';
import 'package:spigaa/data/cache/academic_cache.dart';
import 'package:spigaa/data/classic/classic.dart';
import 'package:spigaa/data/session_record_store.dart';
import 'package:spigaa/integration/classic/classic_cache_background_sync.dart';
import 'package:spigaa/integration/launcher/today_widget_sync.dart';
import 'package:spigaa/state/classic_credentials.dart';
import 'package:workmanager/workmanager.dart';

import 'classic_fixtures.dart';

class _FakeCredentialsStore extends ClassicCredentialsStore {
  _FakeCredentialsStore(this.credentials);

  ClassicCredentials? credentials;

  @override
  Future<ClassicCredentials?> read() async => credentials;
}

class _ThrowingCredentialsStore extends _FakeCredentialsStore {
  _ThrowingCredentialsStore() : super(null);

  @override
  Future<ClassicCredentials?> read() async => throw StateError('injected credential read failure');
}

/// Transport whose every request fails, for deterministic offline retry
/// tests that never depend on platform WebView availability.
class _FailingClassicSource implements ClassicHtmlSource {
  @override
  Future<String> get(String path) async =>
      throw const ClassicException('injected transport failure');

  @override
  Future<Uint8List> getBytes(Uri url) async =>
      throw const ClassicException('injected transport failure');

  @override
  Future<String> post(Uri action, Map<String, String> fields) async =>
      throw const ClassicException('injected transport failure');

  @override
  Future<String> postFields(
    Uri action,
    List<MapEntry<String, String>> fields,
  ) async => throw const ClassicException('injected transport failure');

  @override
  Future<Uint8List> postBytes(Uri action, Map<String, String> fields) async =>
      throw const ClassicException('injected transport failure');

  @override
  Future<String> postMultipart(
    Uri action,
    Map<String, String> fields, {
    required String fileField,
    required String fileName,
    required Uint8List fileBytes,
  }) async => throw const ClassicException('injected transport failure');

  @override
  void invalidateCache(String path) {}
}

class _SwitchingSource extends FakeClassicSource {
  _SwitchingSource(this.onFirstGet);

  final Future<void> Function() onFirstGet;
  var _switched = false;

  @override
  Future<String> get(String path) async {
    final html = await super.get(path);
    if (!_switched) {
      _switched = true;
      await onFirstGet();
    }
    return html;
  }
}

/// Preferences store that serves [data] for reads but fails every write,
/// modeling a device where retry-bookkeeping persistence is unavailable.
class _ReadOnlyPrefsStore extends SharedPreferencesStorePlatform {
  _ReadOnlyPrefsStore(Map<String, Object> data)
    : _data = {
        for (final entry in data.entries) 'flutter.${entry.key}': entry.value,
      };

  final Map<String, Object> _data;

  /// Keys that actually reached this (durable) store.
  Map<String, Object> get persistedData => Map<String, Object>.of(_data);

  @override
  Future<Map<String, Object>> getAll() async => Map<String, Object>.of(_data);

  @override
  Future<bool> setValue(String valueType, String key, Object value) async =>
      throw StateError('injected prefs write failure');

  @override
  Future<bool> remove(String key) async => throw StateError('injected prefs write failure');

  @override
  Future<bool> clear() async => throw StateError('injected prefs write failure');
}

class _RecordingWorkmanager extends WorkmanagerPlatform {
  final registered = <Map<String, Object?>>[];
  final cancelled = <String>[];

  @override
  Future<void> registerPeriodicTask(
    String uniqueName,
    String taskName, {
    Duration? frequency,
    Duration? flexInterval,
    Map<String, dynamic>? inputData,
    Duration? initialDelay,
    Constraints? constraints,
    ExistingPeriodicWorkPolicy? existingWorkPolicy,
    BackoffPolicy? backoffPolicy,
    Duration? backoffPolicyDelay,
    String? tag,
    ForegroundServiceConfig? foregroundServiceConfig,
  }) async {
    registered.add({
      'uniqueName': uniqueName,
      'taskName': taskName,
      'frequency': frequency,
      'inputData': inputData,
      'constraints': constraints,
      'existingWorkPolicy': existingWorkPolicy,
      'backoffPolicy': backoffPolicy,
      'backoffPolicyDelay': backoffPolicyDelay,
    });
  }

  @override
  Future<void> cancelByUniqueName(String uniqueName) async {
    cancelled.add(uniqueName);
  }
}

String _bindingFor(String record, String username) =>
    jsonEncode({'username': username, 'record': sessionOwnerFor(record)});

String _gradeCourseBase() => fixture('course_base.html').replaceFirst(
  '/sigaa/ensino/turma/consultar_turma.jsf',
  '/sigaa/ava/index.jsf',
);

FakeClassicSource _coreSource() {
  final fake = FakeClassicSource();
  fake.onGet(ClassicApi.portalPath, fixture('portal.html'));
  fake.onGet(ClassicApi.coursesPath, fixture('turmas.html'));
  fake.onPost('/sigaa/portais/discente/turmas.jsf', _gradeCourseBase());
  fake.onPost('/sigaa/ava/index.jsf', fixture('grades.html'));
  return fake;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const session = 'access_a|refresh_a|1900000000000';

  test('routes each WorkManager task and ignores unknown tasks', () async {
    var widgetCalls = 0;
    var cacheCalls = 0;

    expect(
      await routeTodayWidgetBackgroundTask(
        'refreshTodayWidget',
        todayWidgetRefresh: () async {
          widgetCalls++;
          return true;
        },
        classicCacheRefresh: () async {
          cacheCalls++;
          return false;
        },
      ),
      isTrue,
    );
    expect(widgetCalls, 1);
    expect(cacheCalls, 0);

    expect(
      await routeTodayWidgetBackgroundTask(
        classicCacheBackgroundTaskName,
        todayWidgetRefresh: () async {
          widgetCalls++;
          return true;
        },
        classicCacheRefresh: () async {
          cacheCalls++;
          return false;
        },
      ),
      isFalse,
    );
    expect(widgetCalls, 1);
    expect(cacheCalls, 1);

    expect(await routeTodayWidgetBackgroundTask('somethingElse'), isTrue);
    expect(classicCacheBackgroundTaskName, 'syncClassicAcademicCache');
    expect(classicCacheBackgroundUniqueWorkName, 'spigaaPeriodicClassicSync');
  });

  test('schedules a 6h network-constrained task only while linked', () async {
    Workmanager();
    final previous = WorkmanagerPlatform.instance;
    final scheduler = _RecordingWorkmanager();
    WorkmanagerPlatform.instance = scheduler;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() {
      WorkmanagerPlatform.instance = previous;
      debugDefaultTargetPlatformOverride = null;
    });

    final store = _FakeCredentialsStore(
      const ClassicCredentials(username: 'alice', password: 'pw'),
    );
    SharedPreferences.setMockInitialValues({
      sessionRecordKey: session,
      sessionAccountBindingKey: _bindingFor(session, 'alice'),
      classicLinkedPreferenceKey: true,
      classicLinkOwnerPreferenceKey: 'alice',
    });
    await synchronizeClassicCacheBackgroundRefresh(credentialsStore: store);

    expect(scheduler.cancelled, isEmpty);
    expect(scheduler.registered, hasLength(1));
    final task = scheduler.registered.single;
    expect(task['uniqueName'], classicCacheBackgroundUniqueWorkName);
    expect(task['taskName'], classicCacheBackgroundTaskName);
    expect(task['frequency'], const Duration(hours: 6));
    expect(task['inputData'], isNull);
    expect(task['existingWorkPolicy'], ExistingPeriodicWorkPolicy.update);
    expect(task['backoffPolicy'], BackoffPolicy.exponential);
    expect((task['constraints'] as Constraints?)?.networkType, NetworkType.connected);

    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(classicLinkedPreferenceKey, false);
    await synchronizeClassicCacheBackgroundRefresh(credentialsStore: store);
    expect(scheduler.cancelled, [classicCacheBackgroundUniqueWorkName]);
  });

  test('scheduler cancels fail-closed when credentials cannot be read', () async {
    Workmanager();
    final previous = WorkmanagerPlatform.instance;
    final scheduler = _RecordingWorkmanager();
    WorkmanagerPlatform.instance = scheduler;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() {
      WorkmanagerPlatform.instance = previous;
      debugDefaultTargetPlatformOverride = null;
    });

    SharedPreferences.setMockInitialValues({
      sessionRecordKey: session,
      sessionAccountBindingKey: _bindingFor(session, 'alice'),
      classicLinkedPreferenceKey: true,
      classicLinkOwnerPreferenceKey: 'alice',
    });
    await synchronizeClassicCacheBackgroundRefresh(
      credentialsStore: _ThrowingCredentialsStore(),
    );
    expect(scheduler.registered, isEmpty);
    expect(scheduler.cancelled, [classicCacheBackgroundUniqueWorkName]);
  });

  test('skips without touching transport when unlinked or logged out', () async {
    final temp = await Directory.systemTemp.createTemp('spigaa-bg-skip-');
    addTearDown(() => temp.delete(recursive: true));
    final cache = ClassicAcademicCache(rootDirectory: temp);
    var sourceCalls = 0;

    SharedPreferences.setMockInitialValues({
      sessionRecordKey: session,
      classicLinkedPreferenceKey: false,
    });
    expect(
      await runClassicCacheBackgroundSync(
        cache: cache,
        credentialsStore: _FakeCredentialsStore(
          const ClassicCredentials(username: 'alice', password: 'pw'),
        ),
        sourceFactory: (_, _) {
          sourceCalls++;
          return FakeClassicSource();
        },
      ),
      isTrue,
    );
    expect(sourceCalls, 0);

    SharedPreferences.setMockInitialValues({classicLinkedPreferenceKey: true});
    expect(
      await runClassicCacheBackgroundSync(
        cache: cache,
        credentialsStore: _FakeCredentialsStore(
          const ClassicCredentials(username: 'alice', password: 'pw'),
        ),
        sourceFactory: (_, _) {
          sourceCalls++;
          return FakeClassicSource();
        },
      ),
      isTrue,
    );
    expect(sourceCalls, 0);
    expect(await cache.read(classicCacheAccountScope('alice')).then((s) => s.entries), isEmpty);
  });

  test('runs one classic scrape into the account cache', () async {
    final temp = await Directory.systemTemp.createTemp('spigaa-bg-run-');
    addTearDown(() => temp.delete(recursive: true));
    final cache = ClassicAcademicCache(rootDirectory: temp);
    SharedPreferences.setMockInitialValues({
      sessionRecordKey: session,
      sessionAccountBindingKey: _bindingFor(session, 'alice'),
      classicLinkedPreferenceKey: true,
      classicLinkOwnerPreferenceKey: 'alice',
    });

    String? seenUser;
    String? seenPassword;
    final ok = await runClassicCacheBackgroundSync(
      cache: cache,
      credentialsStore: _FakeCredentialsStore(
        const ClassicCredentials(username: 'alice', password: 'secret'),
      ),
      sourceFactory: (credentials, _) {
        seenUser = credentials.username;
        seenPassword = credentials.password;
        return _coreSource();
      },
    );

    expect(ok, isTrue);
    expect(seenUser, 'alice');
    expect(seenPassword, 'secret');
    final snapshot = await cache.read(classicCacheAccountScope('alice'));
    expect(snapshot.entry('courseSections')?.hasData, isTrue);
    expect(snapshot.entry('grades')?.hasData, isTrue);
    expect(decodeGradeEntries(snapshot.dataFor('grades')), isNotEmpty);
    final raw = await cache.snapshotFile(classicCacheAccountScope('alice')).readAsString();
    expect(raw, isNot(contains('secret')));
    expect(raw, isNot(contains('alice')));
  });

  test('headless transport reports failure instead of faking success off-device', () async {
    final temp = await Directory.systemTemp.createTemp('spigaa-bg-headless-');
    addTearDown(() => temp.delete(recursive: true));
    final cache = ClassicAcademicCache(rootDirectory: temp);
    SharedPreferences.setMockInitialValues({
      sessionRecordKey: session,
      sessionAccountBindingKey: _bindingFor(session, 'alice'),
      classicLinkedPreferenceKey: true,
      classicLinkOwnerPreferenceKey: 'alice',
    });

    final ok = await runClassicCacheBackgroundSync(
      cache: cache,
      credentialsStore: _FakeCredentialsStore(
        const ClassicCredentials(username: 'alice', password: 'secret'),
      ),
    );

    expect(ok, isFalse);
    final entries = (await cache.read(
      classicCacheAccountScope('alice'),
    )).entries.values.where((entry) => entry.resourceKey != classicCacheSummaryKey);
    expect(entries.where((entry) => entry.hasData), isEmpty);
  });

  test('bounds transient retries per periodic cycle', () async {
    final temp = await Directory.systemTemp.createTemp('spigaa-bg-retry-');
    addTearDown(() => temp.delete(recursive: true));
    final cache = ClassicAcademicCache(rootDirectory: temp);
    SharedPreferences.setMockInitialValues({
      sessionRecordKey: session,
      sessionAccountBindingKey: _bindingFor(session, 'alice'),
      classicLinkedPreferenceKey: true,
      classicLinkOwnerPreferenceKey: 'alice',
    });
    final store = _FakeCredentialsStore(
      const ClassicCredentials(username: 'alice', password: 'secret'),
    );
    // Injected failing transport: the retry budget must be exercised
    // deterministically and offline, never via platform-specific
    // MissingPluginException behavior of the default headless WebView.
    ClassicHtmlSource sourceFactory(ClassicCredentials _, Uri _) => _FailingClassicSource();

    for (var attempt = 1; attempt <= maxClassicCacheBackgroundAttempts; attempt++) {
      final ok = await runClassicCacheBackgroundSync(
        cache: cache,
        credentialsStore: store,
        sourceFactory: sourceFactory,
      );
      expect(ok, attempt == maxClassicCacheBackgroundAttempts);
    }
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getInt(classicCacheBackgroundAttemptsKey), isNull);
  });

  test('defers to the next cycle when retry bookkeeping cannot persist', () async {
    final temp = await Directory.systemTemp.createTemp('spigaa-bg-book-');
    addTearDown(() => temp.delete(recursive: true));
    final cache = ClassicAcademicCache(rootDirectory: temp);
    final mockValues = <String, Object>{
      sessionRecordKey: session,
      sessionAccountBindingKey: _bindingFor(session, 'alice'),
      classicLinkedPreferenceKey: true,
      classicLinkOwnerPreferenceKey: 'alice',
    };
    SharedPreferences.setMockInitialValues(mockValues);
    // Reads keep working (link/session checks pass); every write fails, so
    // the attempt counter can never advance. (Note: the legacy SharedPreferences
    // cache optimistically records failed writes, so the durable store is the
    // source of truth here.)
    final prefsStore = _ReadOnlyPrefsStore(mockValues);
    SharedPreferencesStorePlatform.instance = prefsStore;
    addTearDown(() => SharedPreferences.setMockInitialValues(mockValues));
    final store = _FakeCredentialsStore(
      const ClassicCredentials(username: 'alice', password: 'secret'),
    );
    ClassicHtmlSource sourceFactory(ClassicCredentials _, Uri _) => _FailingClassicSource();

    for (var run = 1; run <= maxClassicCacheBackgroundAttempts + 1; run++) {
      // Without a persistable counter, returning false would schedule
      // unbounded WorkManager retries: the budget could never advance. The
      // worker defers to the next periodic cycle instead.
      final ok = await runClassicCacheBackgroundSync(
        cache: cache,
        credentialsStore: store,
        sourceFactory: sourceFactory,
      );
      expect(ok, isTrue, reason: 'run $run must defer when bookkeeping fails');
    }
    expect(
      prefsStore.persistedData.keys,
      isNot(contains('flutter.$classicCacheBackgroundAttemptsKey')),
    );
  });

  test('drops writes after the session changes mid-sync', () async {
    final temp = await Directory.systemTemp.createTemp('spigaa-bg-switch-');
    addTearDown(() => temp.delete(recursive: true));
    final cache = ClassicAcademicCache(rootDirectory: temp);
    final scope = classicCacheAccountScope('alice');
    SharedPreferences.setMockInitialValues({
      sessionRecordKey: session,
      sessionAccountBindingKey: _bindingFor(session, 'alice'),
      classicLinkedPreferenceKey: true,
      classicLinkOwnerPreferenceKey: 'alice',
    });

    final source =
        _SwitchingSource(() async {
            final prefs = await SharedPreferences.getInstance();
            await prefs.setString(
              sessionRecordKey,
              'access_b|refresh_b|1900000000000',
            );
          })
          ..onGet(ClassicApi.portalPath, fixture('grades_portal.html'))
          ..onGet(ClassicApi.coursesPath, fixture('turmas.html'));

    final ok = await runClassicCacheBackgroundSync(
      cache: cache,
      credentialsStore: _FakeCredentialsStore(
        const ClassicCredentials(username: 'alice', password: 'pw'),
      ),
      sourceFactory: (_, _) => source,
    );

    expect(ok, isTrue);
    final snapshot = await cache.read(scope);
    expect(snapshot.entries, isEmpty);
    // The changed session aborts before further classic reads.
    expect(source.log.where((entry) => entry.contains('turmas')).length, 0);
  });

  test('cache mutation async precondition rejects writes after logout', () async {
    final temp = await Directory.systemTemp.createTemp('spigaa-bg-pre-');
    addTearDown(() => temp.delete(recursive: true));
    final cache = ClassicAcademicCache(rootDirectory: temp);
    final scope = classicCacheAccountScope('alice');
    await cache.mutate(
      scope,
      (current) => ClassicCacheUpdate(
        entries: {
          ...current.entries,
          'courseSections': ClassicCacheEntry(
            resourceKey: 'courseSections',
            courseSectionId: null,
            source: classicCacheSource,
            lastAttemptAt: DateTime.utc(2026),
            lastSuccessAt: DateTime.utc(2026),
            lastOutcome: ClassicCacheOutcome.empty,
            completeness: ClassicCacheCompleteness.complete,
            refreshRunning: false,
            data: const <String, dynamic>{'sections': <Object?>[]},
          ),
        },
      ),
    );

    var allowed = true;
    final result = await cache.mutate(
      scope,
      (current) => ClassicCacheUpdate(entries: current.entries),
      precondition: (latest) async {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        return allowed;
      },
    );
    expect(result.changed, isTrue);
    allowed = false;
    final rejected = await cache.mutate(
      scope,
      (current) => ClassicCacheUpdate(entries: current.entries),
      precondition: (latest) async => allowed,
    );
    expect(rejected.changed, isFalse);
  });

  test('mismatched session account binding blocks worker scraping', () async {
    final temp = await Directory.systemTemp.createTemp('spigaa-bg-binding-');
    addTearDown(() => temp.delete(recursive: true));
    final cache = ClassicAcademicCache(rootDirectory: temp);
    var sourceCalls = 0;
    SharedPreferences.setMockInitialValues({
      sessionRecordKey: session,
      sessionAccountBindingKey: _bindingFor(session, 'bob'),
      classicLinkedPreferenceKey: true,
      classicLinkOwnerPreferenceKey: 'alice',
    });

    final ok = await runClassicCacheBackgroundSync(
      cache: cache,
      credentialsStore: _FakeCredentialsStore(
        const ClassicCredentials(username: 'alice', password: 'secret'),
      ),
      sourceFactory: (_, _) {
        sourceCalls++;
        return _coreSource();
      },
    );

    expect(ok, isTrue);
    expect(sourceCalls, 0);
    expect(
      (await cache.read(classicCacheAccountScope('alice'))).entries,
      isEmpty,
    );
  });

  test('mismatched link owner blocks worker scraping', () async {
    final temp = await Directory.systemTemp.createTemp('spigaa-bg-owner-');
    addTearDown(() => temp.delete(recursive: true));
    final cache = ClassicAcademicCache(rootDirectory: temp);
    var sourceCalls = 0;
    SharedPreferences.setMockInitialValues({
      sessionRecordKey: session,
      sessionAccountBindingKey: _bindingFor(session, 'alice'),
      classicLinkedPreferenceKey: true,
      classicLinkOwnerPreferenceKey: 'alice',
    });

    final ok = await runClassicCacheBackgroundSync(
      cache: cache,
      credentialsStore: _FakeCredentialsStore(
        const ClassicCredentials(username: 'bob', password: 'secret'),
      ),
      sourceFactory: (_, _) {
        sourceCalls++;
        return _coreSource();
      },
    );

    expect(ok, isTrue);
    expect(sourceCalls, 0);
    expect(
      (await cache.read(classicCacheAccountScope('bob'))).entries,
      isEmpty,
    );
  });

  test('scheduler requires owner-bound authorization for the active account', () async {
    final temp = await Directory.systemTemp.createTemp('spigaa-bg-sched-');
    addTearDown(() => temp.delete(recursive: true));
    final cache = ClassicAcademicCache(rootDirectory: temp);
    Workmanager();
    final previous = WorkmanagerPlatform.instance;
    final scheduler = _RecordingWorkmanager();
    WorkmanagerPlatform.instance = scheduler;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() {
      WorkmanagerPlatform.instance = previous;
      debugDefaultTargetPlatformOverride = null;
    });

    SharedPreferences.setMockInitialValues({
      sessionRecordKey: session,
      sessionAccountBindingKey: _bindingFor(session, 'alice'),
      classicLinkedPreferenceKey: true,
      classicLinkOwnerPreferenceKey: 'alice',
    });

    // Stored credentials for a different account must not authorize work.
    await synchronizeClassicCacheBackgroundRefresh(
      credentialsStore: _FakeCredentialsStore(
        const ClassicCredentials(username: 'bob', password: 'pw'),
      ),
    );
    expect(scheduler.registered, isEmpty);
    expect(scheduler.cancelled, [classicCacheBackgroundUniqueWorkName]);

    // The explicitly linked owner's own credentials authorize the task.
    await synchronizeClassicCacheBackgroundRefresh(
      credentialsStore: _FakeCredentialsStore(
        const ClassicCredentials(username: 'alice', password: 'pw'),
      ),
    );
    expect(scheduler.registered, hasLength(1));
    expect(cache, isNotNull);
  });

  test('logout interruption leaves a stale link flag but no authorization for B', () async {
    final temp = await Directory.systemTemp.createTemp('spigaa-bg-stale-');
    addTearDown(() => temp.delete(recursive: true));
    final cache = ClassicAcademicCache(rootDirectory: temp);
    // Simulate A's interrupted logout: link flag/owner remain, session gone.
    SharedPreferences.setMockInitialValues({
      classicLinkedPreferenceKey: true,
      classicLinkOwnerPreferenceKey: 'alice',
    });
    var sourceCalls = 0;
    final credentials = _FakeCredentialsStore(
      const ClassicCredentials(username: 'bob', password: 'secret'),
    );
    expect(
      await runClassicCacheBackgroundSync(
        cache: cache,
        credentialsStore: credentials,
        sourceFactory: (_, _) {
          sourceCalls++;
          return _coreSource();
        },
      ),
      isTrue,
    );
    expect(sourceCalls, 0);
  });

}

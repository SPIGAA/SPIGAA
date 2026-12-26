// Background classic-cache sync: WorkManager scheduling/routing and the
// worker lifecycle over fake classic transports and a temporary cache.

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:spigaa/core/contracts/classic_source.dart';
import 'package:spigaa/data/cache/academic_cache.dart';
import 'package:spigaa/data/classic/classic.dart';
import 'package:spigaa/data/session_record_store.dart';
import 'package:spigaa/integration/classic/background_execution_permission.dart';
import 'package:spigaa/integration/classic/classic_cache_background_sync.dart';
import 'package:spigaa/integration/classic/classic_cache_notification.dart';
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

/// Preferences store where writes report `false` instead of throwing, as some
/// platform implementations do when a write cannot be persisted.
class _FalseWritePrefsStore extends SharedPreferencesStorePlatform {
  _FalseWritePrefsStore(Map<String, Object> data)
    : _data = {
        for (final entry in data.entries) 'flutter.${entry.key}': entry.value,
      };

  final Map<String, Object> _data;

  Map<String, Object> get persistedData => Map<String, Object>.of(_data);

  @override
  Future<Map<String, Object>> getAll() async => Map<String, Object>.of(_data);

  @override
  Future<bool> setValue(String valueType, String key, Object value) async => false;

  @override
  Future<bool> remove(String key) async => false;

  @override
  Future<bool> clear() async => false;
}

class _FakeNotificationClient implements ClassicCacheNotificationClient {
  _FakeNotificationClient({this.acceptUpdates = true});

  bool acceptUpdates;
  int beginCalls = 0;
  int clearCalls = 0;
  String? activeToken;
  final updates = <Map<String, Object?>>[];
  final events = <String>[];

  int get endedCount => events.where((event) => event.startsWith('end:')).length;

  @override
  Future<String?> begin({required String channelName}) async {
    beginCalls++;
    final token = 'tok-$beginCalls';
    activeToken = token;
    events.add('begin:$token:$channelName');
    return token;
  }

  @override
  Future<bool> update({
    required String token,
    required String title,
    required String text,
    required String channelName,
    int? completed,
    int? total,
  }) async {
    if (!acceptUpdates || token != activeToken) {
      events.add('rejected');
      return false;
    }
    events.add('update:$text');
    updates.add({
      'token': token,
      'title': title,
      'text': text,
      'channelName': channelName,
      'completed': completed,
      'total': total,
    });
    return true;
  }

  @override
  Future<bool> end(String token) async {
    final wasActive = token == activeToken;
    events.add('end:$token');
    if (wasActive) activeToken = null;
    return wasActive;
  }

  @override
  Future<bool> clearIfIdle() async {
    clearCalls++;
    events.add('clearIfIdle');
    return true;
  }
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
      'foregroundServiceConfig': foregroundServiceConfig,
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

  test('schedules a 1h network-constrained task only while linked without prompting for battery exemption', () async {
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
    var batteryPermissionCalls = 0;
    const batteryChannel = MethodChannel(backgroundExecutionChannelName);
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(batteryChannel, (call) async {
      batteryPermissionCalls++;
      return false;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(batteryChannel, null),
    );
    SharedPreferences.setMockInitialValues({
      sessionRecordKey: session,
      sessionAccountBindingKey: _bindingFor(session, 'alice'),
      classicLinkedPreferenceKey: true,
      classicLinkOwnerPreferenceKey: 'alice',
    });
    await synchronizeClassicCacheBackgroundRefresh(credentialsStore: store);

    expect(scheduler.cancelled, isEmpty);
    expect(batteryPermissionCalls, 0);
    expect(scheduler.registered, hasLength(1));
    final task = scheduler.registered.single;
    expect(task['uniqueName'], classicCacheBackgroundUniqueWorkName);
    expect(task['taskName'], classicCacheBackgroundTaskName);
    expect(task['frequency'], const Duration(hours: 1));
    expect(task['inputData'], isNull);
    expect(task['existingWorkPolicy'], ExistingPeriodicWorkPolicy.update);
    expect(task['backoffPolicy'], BackoffPolicy.exponential);
    expect((task['constraints'] as Constraints?)?.networkType, NetworkType.connected);
    final foreground = task['foregroundServiceConfig'] as ForegroundServiceConfig?;
    expect(foreground, isNotNull);
    expect(
      foreground!.notificationTitle,
      'Updating SIGAA cache',
    );
    expect(
      foreground.notificationText,
      'Syncing your academic data in the background.',
    );
    expect(
      foreground.notificationChannelId,
      classicCacheBackgroundNotificationChannelId,
    );
    expect(foreground.notificationId, classicCacheBackgroundNotificationId);
    expect(foreground.foregroundServiceType, ForegroundServiceType.dataSync);

    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(classicLinkedPreferenceKey, false);
    await synchronizeClassicCacheBackgroundRefresh(credentialsStore: store);
    expect(scheduler.cancelled, [classicCacheBackgroundUniqueWorkName]);
    expect(
      batteryPermissionCalls,
      0,
      reason: 'scheduling must never open the battery-optimization prompt',
    );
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
      final prefs = await SharedPreferences.getInstance();
      if (attempt < maxClassicCacheBackgroundAttempts) {
        // Persisted counter drives the next bounded retry.
        expect(prefs.getInt(classicCacheBackgroundAttemptsKey), attempt);
      } else {
        // Reaching the limit clears the counter and settles the cycle.
        expect(prefs.getInt(classicCacheBackgroundAttemptsKey), isNull);
      }
    }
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

  test('a false write result defers retries until a later sync recovers', () async {
    final temp = await Directory.systemTemp.createTemp('spigaa-bg-false-');
    addTearDown(() => temp.delete(recursive: true));
    final cache = ClassicAcademicCache(rootDirectory: temp);
    final mockValues = <String, Object>{
      sessionRecordKey: session,
      sessionAccountBindingKey: _bindingFor(session, 'alice'),
      classicLinkedPreferenceKey: true,
      classicLinkOwnerPreferenceKey: 'alice',
    };
    SharedPreferences.setMockInitialValues(mockValues);
    final falseStore = _FalseWritePrefsStore(mockValues);
    SharedPreferencesStorePlatform.instance = falseStore;
    addTearDown(() => SharedPreferences.setMockInitialValues(mockValues));
    final store = _FakeCredentialsStore(
      const ClassicCredentials(username: 'alice', password: 'secret'),
    );
    ClassicHtmlSource failingSource(ClassicCredentials _, Uri _) => _FailingClassicSource();

    // Repeated failures return `false` from the setter instead of throwing;
    // none of them may request another retry from an unpersisted counter.
    for (var run = 1; run <= maxClassicCacheBackgroundAttempts + 2; run++) {
      final ok = await runClassicCacheBackgroundSync(
        cache: cache,
        credentialsStore: store,
        sourceFactory: failingSource,
      );
      expect(ok, isTrue, reason: 'run $run must terminate the current cycle');
    }
    expect(
      falseStore.persistedData.keys,
      isNot(contains('flutter.$classicCacheBackgroundAttemptsKey')),
    );
    final failedSnapshot = await cache.read(classicCacheAccountScope('alice'));
    expect(
      ClassicAcademicSyncService(
        cache: cache,
      ).statusFromSnapshot(failedSnapshot).phase,
      isNot(ClassicSyncPhase.success),
      reason: 'the synchronization failure status must be preserved',
    );

    // A subsequent independent synchronization with working persistence
    // starts a fresh budget and resumes normal bounded retry behavior.
    SharedPreferences.setMockInitialValues(mockValues);
    final prefs = await SharedPreferences.getInstance();
    final firstRetry = await runClassicCacheBackgroundSync(
      cache: cache,
      credentialsStore: store,
      sourceFactory: failingSource,
    );
    expect(firstRetry, isFalse);
    expect(prefs.getInt(classicCacheBackgroundAttemptsKey), 1);

    final recovered = await runClassicCacheBackgroundSync(
      cache: cache,
      credentialsStore: store,
      sourceFactory: (_, _) => _coreSource(),
    );
    expect(recovered, isTrue);
    expect(prefs.getInt(classicCacheBackgroundAttemptsKey), isNull);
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

  test('successful worker reports real dynamic stages and ends its token', () async {
    final temp = await Directory.systemTemp.createTemp('spigaa-bg-progress-');
    addTearDown(() => temp.delete(recursive: true));
    final cache = ClassicAcademicCache(rootDirectory: temp);
    SharedPreferences.setMockInitialValues({
      sessionRecordKey: session,
      sessionAccountBindingKey: _bindingFor(session, 'alice'),
      classicLinkedPreferenceKey: true,
      classicLinkOwnerPreferenceKey: 'alice',
    });
    final notifications = _FakeNotificationClient();

    final ok = await runClassicCacheBackgroundSync(
      cache: cache,
      credentialsStore: _FakeCredentialsStore(
        const ClassicCredentials(username: 'alice', password: 'secret'),
      ),
      sourceFactory: (_, _) => _coreSource(),
      notificationClient: notifications,
    );

    expect(ok, isTrue);
    expect(notifications.beginCalls, 1);
    expect(notifications.endedCount, 1);
    final texts = notifications.updates.map((u) => u['text']).toList();
    expect(texts.first, 'Preparing sync...');
    expect(texts, contains('Loading courses...'));
    expect(texts, contains('Loading academic summary...'));
    expect(texts, contains('Loading news...'));
    expect(texts, contains('Loading activities...'));
    expect(texts.last, 'Saving cache...');
    expect(
      texts.any((text) => text!.toString().startsWith('Loading grades (')),
      isTrue,
    );
    expect(notifications.updates.every((u) => u['title'] == 'Updating SIGAA cache'), isTrue);
    expect(
      notifications.updates.every((u) => u['channelName'] == 'SIGAA cache sync'),
      isTrue,
    );
    // Determinate grades only; other stages are indeterminate (null args).
    final determinate = notifications.updates
        .where((u) => u['completed'] != null || u['total'] != null)
        .toList();
    expect(determinate, isNotEmpty);
    for (final update in determinate) {
      expect(update['text'].toString(), startsWith('Loading grades ('));
      expect(update['completed'] as int, inInclusiveRange(0, update['total'] as int));
      expect(update['total'] as int, greaterThan(0));
    }
    // No credentials, account identifier, course names, or grades leak.
    final serialized = notifications.updates.map((u) => '${u['title']} ${u['text']}').join('\n');
    expect(serialized, isNot(contains('alice')));
    expect(serialized, isNot(contains('secret')));
    expect(serialized, isNot(contains('Synthetic')));
    expect(serialized, isNot(contains('Math')));
    expect(notifications.events.last, 'end:tok-1');
  });

  test('worker finishes notification ownership on transient failure and retry', () async {
    final temp = await Directory.systemTemp.createTemp('spigaa-bg-notify-fail-');
    addTearDown(() => temp.delete(recursive: true));
    final cache = ClassicAcademicCache(rootDirectory: temp);
    SharedPreferences.setMockInitialValues({
      sessionRecordKey: session,
      sessionAccountBindingKey: _bindingFor(session, 'alice'),
      classicLinkedPreferenceKey: true,
      classicLinkOwnerPreferenceKey: 'alice',
    });
    final notifications = _FakeNotificationClient();

    final ok = await runClassicCacheBackgroundSync(
      cache: cache,
      credentialsStore: _FakeCredentialsStore(
        const ClassicCredentials(username: 'alice', password: 'secret'),
      ),
      sourceFactory: (_, _) => _FailingClassicSource(),
      notificationClient: notifications,
    );

    expect(ok, isFalse);
    expect(notifications.beginCalls, 1);
    expect(notifications.endedCount, 1);
    expect(notifications.updates, isNotEmpty);
    expect(notifications.events.last, 'end:tok-1');
  });

  test('worker skips notification ownership when unlinked or logged out', () async {
    final temp = await Directory.systemTemp.createTemp('spigaa-bg-notify-skip-');
    addTearDown(() => temp.delete(recursive: true));
    final cache = ClassicAcademicCache(rootDirectory: temp);
    SharedPreferences.setMockInitialValues({
      sessionRecordKey: session,
      sessionAccountBindingKey: _bindingFor(session, 'alice'),
      classicLinkedPreferenceKey: false,
    });
    final notifications = _FakeNotificationClient();

    expect(
      await runClassicCacheBackgroundSync(
        cache: cache,
        credentialsStore: _FakeCredentialsStore(
          const ClassicCredentials(username: 'alice', password: 'secret'),
        ),
        sourceFactory: (_, _) => _coreSource(),
        notificationClient: notifications,
      ),
      isTrue,
    );
    expect(notifications.beginCalls, 0);
    expect(notifications.updates, isEmpty);
    expect(notifications.endedCount, 0);
  });

  test('worker ends notification ownership when the session switches mid-sync', () async {
    final temp = await Directory.systemTemp.createTemp('spigaa-bg-notify-switch-');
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
    final notifications = _FakeNotificationClient();

    await runClassicCacheBackgroundSync(
      cache: cache,
      credentialsStore: _FakeCredentialsStore(
        const ClassicCredentials(username: 'alice', password: 'pw'),
      ),
      sourceFactory: (_, _) => source,
      notificationClient: notifications,
    );

    expect(notifications.beginCalls, 1);
    expect(notifications.endedCount, 1);
    expect((await cache.read(scope)).entries, isEmpty);
  });

  test('notification permission denial never changes sync success', () async {
    final temp = await Directory.systemTemp.createTemp('spigaa-bg-notify-denied-');
    addTearDown(() => temp.delete(recursive: true));
    final cache = ClassicAcademicCache(rootDirectory: temp);
    SharedPreferences.setMockInitialValues({
      sessionRecordKey: session,
      sessionAccountBindingKey: _bindingFor(session, 'alice'),
      classicLinkedPreferenceKey: true,
      classicLinkOwnerPreferenceKey: 'alice',
    });
    final notifications = _FakeNotificationClient(acceptUpdates: false);

    final ok = await runClassicCacheBackgroundSync(
      cache: cache,
      credentialsStore: _FakeCredentialsStore(
        const ClassicCredentials(username: 'alice', password: 'secret'),
      ),
      sourceFactory: (_, _) => _coreSource(),
      notificationClient: notifications,
    );

    expect(ok, isTrue);
    expect(notifications.beginCalls, 1);
    expect(notifications.updates, isEmpty);
    expect(notifications.endedCount, 1);
    final snapshot = await cache.read(classicCacheAccountScope('alice'));
    expect(snapshot.entry('courseSections')?.hasData, isTrue);
    expect(decodeGradeEntries(snapshot.dataFor('grades')), isNotEmpty);
  });

  test('scheduler clears orphaned notification when authorization is lost', () async {
    Workmanager();
    final previous = WorkmanagerPlatform.instance;
    final scheduler = _RecordingWorkmanager();
    WorkmanagerPlatform.instance = scheduler;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() {
      WorkmanagerPlatform.instance = previous;
      debugDefaultTargetPlatformOverride = null;
    });
    SharedPreferences.setMockInitialValues({});
    final notifications = _FakeNotificationClient();

    await synchronizeClassicCacheBackgroundRefresh(
      credentialsStore: _FakeCredentialsStore(null),
      notificationClient: notifications,
    );

    expect(scheduler.cancelled, [classicCacheBackgroundUniqueWorkName]);
    expect(notifications.clearCalls, 1);
  });
}

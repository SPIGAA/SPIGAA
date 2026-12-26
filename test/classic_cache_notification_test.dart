// Typed classic-sync progress, the Android notification bridge client, and the
// operation-token reporter. Pure Dart/offline.

import 'dart:async';
import 'dart:ui' show Locale;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:spigaa/app/l10n.dart';
import 'package:spigaa/domain/classic_sync_progress.dart';
import 'package:spigaa/integration/classic/classic_cache_notification.dart';
import 'package:spigaa_cache_notification/spigaa_cache_notification.dart';

class _FakeClient implements ClassicCacheNotificationClient {
  _FakeClient({this.nextToken = 'tok-1'});

  String? nextToken;
  bool acceptUpdates = true;
  bool throwOnUpdate = false;
  Object? throwOnBegin;
  Object? throwOnEnd;
  bool clearResult = true;
  int beginCalls = 0;
  final updates = <Map<String, Object?>>[];
  final ended = <String>[];
  int clearCalls = 0;
  String? activeToken;
  Completer<void>? updateGate;
  final startedUpdates = <String>[];

  @override
  Future<String?> begin({required String channelName}) async {
    beginCalls++;
    final error = throwOnBegin;
    if (error != null) throw error;
    final token = nextToken;
    activeToken = token;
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
    startedUpdates.add(text);
    final gate = updateGate;
    if (gate != null) await gate.future;
    if (throwOnUpdate) throw StateError('injected update failure');
    if (!acceptUpdates || token != activeToken) return false;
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
    final error = throwOnEnd;
    if (error != null) throw error;
    ended.add(token);
    if (token != activeToken) return false;
    activeToken = null;
    return true;
  }

  @override
  Future<bool> clearIfIdle() async {
    clearCalls++;
    return clearResult;
  }
}

ClassicCacheNotificationReporter _reporter(
  ClassicCacheNotificationClient client, {
  String title = 'Updating SIGAA cache',
  String channelName = 'SIGAA cache sync',
}) => ClassicCacheNotificationReporter(
  client: client,
  title: title,
  channelName: channelName,
  formatText: (progress) => 'stage:${progress.stage.name}',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('notification localization tries every preferred locale', () async {
    final portuguese = await loadAppLocalizations(
      preferredLocales: const [Locale('es', 'ES'), Locale('pt', 'BR')],
    );
    final fallback = await loadAppLocalizations(preferredLocales: const [Locale('es', 'ES')]);
    expect(portuguese.localeName, 'pt');
    expect(fallback.localeName, 'en');
  });

  group('ClassicSyncProgress', () {
    test('only positive known totals are determinate', () {
      const unknown = ClassicSyncProgress(
        stage: ClassicSyncProgressStage.loadingGrades,
      );
      expect(unknown.isDeterminate, isFalse);
      expect(unknown.fraction, isNull);
      expect(
        const ClassicSyncProgress(
          stage: ClassicSyncProgressStage.loadingGrades,
          completed: 0,
          total: 0,
        ).isDeterminate,
        isFalse,
      );
      expect(
        const ClassicSyncProgress(
          stage: ClassicSyncProgressStage.loadingGrades,
          completed: null,
          total: 4,
        ).fraction,
        isNull,
      );
      expect(
        const ClassicSyncProgress(
          stage: ClassicSyncProgressStage.loadingGrades,
          completed: 3,
          total: 4,
        ).fraction,
        0.75,
      );
      expect(
        const ClassicSyncProgress(
          stage: ClassicSyncProgressStage.loadingGrades,
          completed: 9,
          total: 4,
        ).fraction,
        1.0,
      );
    });

    test('equality coalesces identical stage reports', () {
      expect(
        const ClassicSyncProgress.stage(ClassicSyncProgressStage.loadingNews),
        const ClassicSyncProgress(
          stage: ClassicSyncProgressStage.loadingNews,
        ),
      );
      expect(
        const ClassicSyncProgress(
          stage: ClassicSyncProgressStage.loadingGrades,
          completed: 1,
          total: 2,
        ),
        isNot(
          const ClassicSyncProgress(
            stage: ClassicSyncProgressStage.loadingGrades,
            completed: 2,
            total: 2,
          ),
        ),
      );
    });
  });

  group('ClassicSyncProgressL10n', () {
    test('formats every stage without course or student data', () {
      final en = lookupAppLocalizations(const Locale('en'));
      final pt = lookupAppLocalizations(const Locale('pt'));

      expect(
        en.classicSyncProgressMessage(const ClassicSyncProgress.preparing()),
        'Preparing sync...',
      );
      expect(
        en.classicSyncProgressMessage(
          const ClassicSyncProgress.stage(
            ClassicSyncProgressStage.loadingGrades,
          ),
        ),
        'Loading grades...',
      );
      expect(
        en.classicSyncProgressMessage(
          const ClassicSyncProgress(
            stage: ClassicSyncProgressStage.loadingGrades,
            completed: 2,
            total: 5,
          ),
        ),
        'Loading grades (2/5)',
      );
      expect(
        en.classicSyncProgressMessage(
          const ClassicSyncProgress.stage(
            ClassicSyncProgressStage.finalizing,
          ),
        ),
        'Saving cache...',
      );
      expect(
        pt.classicSyncProgressMessage(
          const ClassicSyncProgress(
            stage: ClassicSyncProgressStage.loadingGrades,
            completed: 1,
            total: 3,
          ),
        ),
        'Carregando notas (1/3)',
      );
      expect(
        en.classicSyncProgressMessage(
          const ClassicSyncProgress.stage(
            ClassicSyncProgressStage.loadingCourses,
          ),
        ),
        'Loading courses...',
      );
      expect(
        en.classicSyncProgressMessage(
          const ClassicSyncProgress.stage(
            ClassicSyncProgressStage.loadingSummary,
          ),
        ),
        'Loading academic summary...',
      );
      expect(
        en.classicSyncProgressMessage(
          const ClassicSyncProgress.stage(ClassicSyncProgressStage.loadingNews),
        ),
        'Loading news...',
      );
      expect(
        en.classicSyncProgressMessage(
          const ClassicSyncProgress.stage(
            ClassicSyncProgressStage.loadingActivities,
          ),
        ),
        'Loading activities...',
      );
    });
  });

  group('ClassicCacheNotificationReporter', () {
    test('reports ordered determinate/indeterminate updates and ends token', () async {
      final client = _FakeClient();
      final reporter = _reporter(client);
      await reporter.start();
      expect(reporter.isEnabled, isTrue);
      expect(reporter.token, 'tok-1');

      reporter.report(const ClassicSyncProgress.preparing());
      reporter.report(
        const ClassicSyncProgress.stage(
          ClassicSyncProgressStage.loadingGrades,
        ),
      );
      reporter.report(
        const ClassicSyncProgress(
          stage: ClassicSyncProgressStage.loadingGrades,
          completed: 1,
          total: 3,
        ),
      );
      reporter.report(
        const ClassicSyncProgress(
          stage: ClassicSyncProgressStage.loadingGrades,
          completed: 1,
          total: 3,
        ),
      );
      reporter.report(
        const ClassicSyncProgress(
          stage: ClassicSyncProgressStage.loadingGrades,
          completed: 2,
          total: 3,
        ),
      );
      // A late report after finish is ignored.
      await reporter.finish();
      reporter.report(const ClassicSyncProgress.preparing());
      await reporter.finish();

      expect(client.beginCalls, 1);
      expect(client.updates.map((u) => u['text']), [
        'stage:preparing',
        'stage:loadingGrades',
        'stage:loadingGrades',
        'stage:loadingGrades',
      ]);
      expect(client.updates[1]['completed'], isNull);
      expect(client.updates[1]['total'], isNull);
      expect(client.updates[2]['completed'], 1);
      expect(client.updates[2]['total'], 3);
      expect(client.updates[3]['completed'], 2);
      expect(client.updates[3]['total'], 3);
      expect(client.updates.every((u) => u['token'] == 'tok-1'), isTrue);
      expect(client.updates.every((u) => u['title'] == 'Updating SIGAA cache'), isTrue);
      expect(client.updates.every((u) => u['channelName'] == 'SIGAA cache sync'), isTrue);
      expect(client.ended, ['tok-1']);
      expect(reporter.isEnabled, isFalse);
    });

    test('serializes updates behind a slow platform call', () async {
      final client = _FakeClient()..updateGate = Completer<void>();
      final reporter = _reporter(client);
      await reporter.start();
      reporter.report(const ClassicSyncProgress.preparing());
      reporter.report(
        const ClassicSyncProgress.stage(ClassicSyncProgressStage.loadingNews),
      );
      await Future<void>.delayed(Duration.zero);
      expect(client.startedUpdates, ['stage:preparing']);
      client.updateGate!.complete();
      await reporter.finish();
      expect(client.startedUpdates, ['stage:preparing', 'stage:loadingNews']);
      expect(client.ended, ['tok-1']);
    });

    test('native false (denied, dismissed, or not posted yet) never posts but keeps later stages eligible', () async {
      final client = _FakeClient()..acceptUpdates = false;
      final reporter = _reporter(client);
      await reporter.start();
      reporter.report(const ClassicSyncProgress.preparing());
      reporter.report(
        const ClassicSyncProgress.stage(ClassicSyncProgressStage.loadingNews),
      );
      await reporter.finish();

      expect(client.updates, isEmpty);
      expect(client.startedUpdates, ['stage:preparing', 'stage:loadingNews']);
      expect(reporter.isEnabled, isFalse);
      expect(client.ended, ['tok-1']);

      // A notification that only becomes active after the first stage still
      // receives later stage updates.
      final racingClient = _FakeClient()..acceptUpdates = false;
      final racing = _reporter(racingClient);
      await racing.start();
      racing.report(const ClassicSyncProgress.preparing());
      await Future<void>.delayed(Duration.zero);
      expect(racingClient.updates, isEmpty);
      racingClient.acceptUpdates = true;
      racing.report(
        const ClassicSyncProgress.stage(ClassicSyncProgressStage.loadingNews),
      );
      await racing.finish();
      expect(racingClient.updates.single['text'], 'stage:loadingNews');
      expect(racingClient.ended, ['tok-1']);
    });

    test('update or begin exceptions are swallowed and never escape', () async {
      final throwingUpdate = _FakeClient()..throwOnUpdate = true;
      final withUpdateError = _reporter(throwingUpdate);
      await withUpdateError.start();
      withUpdateError.report(const ClassicSyncProgress.preparing());
      await withUpdateError.finish();
      expect(throwingUpdate.ended, ['tok-1']);

      final throwingBegin = _FakeClient()..throwOnBegin = StateError('denied');
      final noPlatform = _reporter(throwingBegin);
      await noPlatform.start();
      noPlatform.report(const ClassicSyncProgress.preparing());
      await noPlatform.finish();
      expect(throwingBegin.updates, isEmpty);
      expect(throwingBegin.ended, isEmpty);
      expect(noPlatform.isEnabled, isFalse);
    });

    test('null begin token disables updates without throwing', () async {
      final client = _FakeClient(nextToken: null);
      final reporter = _reporter(client);
      await reporter.start();
      reporter.report(const ClassicSyncProgress.preparing());
      await reporter.finish();
      expect(client.updates, isEmpty);
      expect(client.ended, isEmpty);
      expect(reporter.isEnabled, isFalse);
    });

    test('superseded operation cannot update or end the newer token', () async {
      // Mirrors the native token store: only the latest token is active.
      final client = _FakeClient(nextToken: 'tok-a');
      final older = _reporter(client);
      await older.start();
      client.nextToken = 'tok-b';
      final newer = _reporter(client);
      await newer.start();

      older.report(const ClassicSyncProgress.preparing());
      newer.report(const ClassicSyncProgress.preparing());
      await Future<void>.delayed(Duration.zero);
      expect(client.updates.single['token'], 'tok-b');

      await older.finish();
      expect(client.activeToken, 'tok-b');
      await newer.finish();
      expect(client.activeToken, isNull);
      expect(client.ended, ['tok-a', 'tok-b']);
    });

    test('clearIfIdle helper delegates and swallows failures', () async {
      final client = _FakeClient();
      expect(
        await clearClassicCacheBackgroundNotificationIfIdle(client: client),
        isTrue,
      );
      expect(client.clearCalls, 1);

      final throwing = _ThrowingClearClient();
      expect(
        await clearClassicCacheBackgroundNotificationIfIdle(client: throwing),
        isFalse,
      );
    });
  });

  test('method channel client maps begin/update/end/clear and failure to no-op', () async {
    const channel = MethodChannel(cacheNotificationChannelName);
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      channel,
      (call) async {
        calls.add(call);
        return switch (call.method) {
          'begin' => 'op-1',
          'update' => true,
          'end' => true,
          'clearIfIdle' => false,
          _ => null,
        };
      },
    );
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null),
    );
    const client = MethodChannelClassicCacheNotificationClient();
    expect(await client.begin(channelName: 'SIGAA cache sync'), 'op-1');
    expect(
      await client.update(
        token: 'op-1',
        title: 'Updating SIGAA cache',
        text: 'Loading grades (1/2)',
        channelName: 'SIGAA cache sync',
        completed: 1,
        total: 2,
      ),
      isTrue,
    );
    expect(await client.end('op-1'), isTrue);
    expect(await client.clearIfIdle(), isFalse);
    expect(calls.map((c) => c.method), [
      'begin',
      'update',
      'end',
      'clearIfIdle',
    ]);
    expect(calls[1].arguments, {
      'token': 'op-1',
      'title': 'Updating SIGAA cache',
      'text': 'Loading grades (1/2)',
      'channelName': 'SIGAA cache sync',
      'completed': 1,
      'total': 2,
    });

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      channel,
      (call) async {
        throw PlatformException(code: 'denied');
      },
    );
    expect(await client.begin(channelName: 'SIGAA cache sync'), isNull);
    expect(await client.end('op-1'), isFalse);
    expect(await client.clearIfIdle(), isFalse);
  });
}

class _ThrowingClearClient implements ClassicCacheNotificationClient {
  @override
  Future<String?> begin({required String channelName}) async => null;

  @override
  Future<bool> clearIfIdle() async => throw StateError('injected');

  @override
  Future<bool> end(String token) async => false;

  @override
  Future<bool> update({
    required String token,
    required String title,
    required String text,
    required String channelName,
    int? completed,
    int? total,
  }) async => false;
}

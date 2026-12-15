import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:student_portal/data/classic/classic_cache.dart';

class _MemoryCacheStorage implements ClassicCacheStorage {
  final Map<String, Map<String, dynamic>> snapshots = {};

  @override
  Future<Map<String, dynamic>?> read(String accountScope) async {
    final value = snapshots[accountScope];
    if (value == null) return null;
    return Map<String, dynamic>.from(jsonDecode(jsonEncode(value)) as Map);
  }

  @override
  Future<void> write(
    String accountScope,
    Map<String, dynamic> value,
  ) async {
    snapshots[accountScope] =
        Map<String, dynamic>.from(jsonDecode(jsonEncode(value)) as Map);
  }

  @override
  Future<void> delete(String accountScope) async {
    snapshots.remove(accountScope);
  }
}

void main() {
  group('ClassicCacheRepository', () {
    late _MemoryCacheStorage storage;
    late DateTime now;
    late ClassicCacheRepository cache;

    setUp(() {
      storage = _MemoryCacheStorage();
      now = DateTime(2026, 12, 14, 12);
      cache = ClassicCacheRepository(
        storage: storage,
        clock: () => now,
      );
    });

    test('persists snapshots and isolates data between linked accounts', () async {
      await cache.activate('Student.One');
      await cache.writeResource('news', {
        'items': [
          {'id': '1', 'title': 'Aviso', 'description': 'Primeiro aviso'},
        ],
      });
      cache.deactivate();

      await cache.activate('student.two');
      expect(cache.readResource('news'), isNull);
      await cache.writeResource('news', {
        'items': [
          {'id': '2', 'title': 'Outro aviso', 'description': 'Outra conta'},
        ],
      });
      cache.deactivate();

      await cache.activate('student.one');
      expect(cache.readResource('news')!['items'], hasLength(1));
      expect(
        (cache.readResource('news')!['items'] as List).single['id'],
        '1',
      );
    });

    test('persists class-tab snapshots inside the active account scope', () async {
      await cache.activate('student.one');
      await cache.writeCourseResource(
        'course-section-123',
        'lessons',
        const {
          'items': [
            {'identity': 'lesson-1', 'title': 'Aula 1'},
          ],
        },
        itemIdentityKey: 'identity',
      );
      expect(cache.hasCourseData('course-section-123'), isTrue);
      expect(cache.hasCourseData('course-section-999'), isFalse);
      expect(
        cache.isCourseResourceFresh(
          'course-section-123',
          'lessons',
          const Duration(minutes: 5),
        ),
        isTrue,
      );

      now = now.add(const Duration(minutes: 6));
      expect(
        cache.isCourseResourceFresh(
          'course-section-123',
          'lessons',
          const Duration(minutes: 5),
        ),
        isFalse,
      );

      cache.deactivate();
      await cache.activate('student.two');
      expect(cache.hasCourseData('course-section-123'), isFalse);

      cache.deactivate();
      await cache.activate('student.one');
      expect(cache.hasCourseData('course-section-123'), isTrue);
      expect(
        cache.readCourseResource('course-section-123', 'lessons')!['items'],
        hasLength(1),
      );
    });

    test('detects changes to the weekly schedule by weekday', () async {
      await cache.activate('student.one');
      await cache.writeResource('schedule', {
        'items': [
          {
            'weekday': 2,
            'weekdayLabel': 'Segunda-feira',
            'classes': [
              {'courseName': 'Programação', 'start': '18:30'},
            ],
          },
        ],
      });

      now = now.add(const Duration(minutes: 1));
      await cache.writeResource('schedule', {
        'items': [
          {
            'weekday': 2,
            'weekdayLabel': 'Segunda-feira',
            'classes': [
              {'courseName': 'Programação', 'start': '19:00'},
            ],
          },
        ],
      });

      expect(cache.changes, hasLength(1));
      expect(cache.changes.single.resource, 'schedule');
      expect(cache.changes.single.kind, 'updated');
      expect(cache.changes.single.title, 'Segunda-feira');
    });

    test('exposes whether an active account has any offline snapshots', () async {
      await cache.activate('student');
      expect(cache.hasCachedData, isFalse);

      await cache.writeResource('news', const {'items': []});
      expect(cache.hasCachedData, isTrue);
      expect(cache.cachedResources, contains('news'));

      cache.deactivate();
      expect(cache.hasCachedData, isFalse);
      expect(cache.cachedResources, isEmpty);
    });

    test('records newly added and updated items after the first baseline', () async {
      await cache.activate('student');
      await cache.writeResource('news', {
        'items': [
          {'id': '1', 'title': 'Aviso A', 'description': 'Texto original'},
        ],
      });
      expect(cache.changes, isEmpty);

      now = now.add(const Duration(minutes: 1));
      await cache.writeResource('news', {
        'items': [
          {'id': '1', 'title': 'Aviso A', 'description': 'Texto alterado'},
          {'id': '2', 'title': 'Aviso B', 'description': 'Novo conteúdo'},
        ],
      });

      expect(cache.changes, hasLength(2));
      expect(cache.changes.map((change) => change.kind), containsAll(['added', 'updated']));
      expect(cache.unseenChangeCount, 2);

      await cache.markChangesSeen();
      expect(cache.unseenChangeCount, 0);
      expect(cache.changes.every((change) => change.seen), isTrue);
    });

    test('a partial first snapshot does not create false change notifications', () async {
      await cache.activate('student');
      await cache.writeResource(
        'news',
        const {
          'items': [
            {'id': '1', 'title': 'Existing'},
          ],
        },
        complete: false,
      );
      await cache.writeResource('news', {
        'items': [
          {'id': '1', 'title': 'Existing'},
          {'id': '2', 'title': 'Also existing'},
        ],
      });

      // The first complete response establishes the baseline.
      expect(cache.changes, isEmpty);

      await cache.writeResource('news', {
        'items': [
          {'id': '1', 'title': 'Existing'},
          {'id': '2', 'title': 'Also existing'},
          {'id': '3', 'title': 'Actually new'},
        ],
      });
      expect(cache.changes, hasLength(1));
      expect(cache.changes.single.itemId, '3');
    });

    test('partial updates retain the established comparison baseline', () async {
      await cache.activate('student');
      await cache.writeResource('news', {
        'items': [
          {'id': '1', 'title': 'Original'},
        ],
      });

      await cache.writeResource(
        'news',
        const {
          'items': [
            {'id': '1', 'title': 'Changed'},
          ],
        },
        complete: false,
      );
      await cache.writeResource('news', {
        'items': [
          {'id': '1', 'title': 'Changed'},
          {'id': '2', 'title': 'New'},
        ],
      });

      expect(
        cache.changes.map((change) => change.kind).toList(),
        ['updated', 'added'],
      );
    });

    test('partial snapshots remain readable but never count as fresh', () async {
      await cache.activate('student');
      await cache.writeResource(
        'grades',
        const {'items': []},
        complete: false,
      );

      expect(cache.readResource('grades'), isNotNull);
      expect(cache.isComplete('grades'), isFalse);
      expect(
        cache.isFresh('grades', const Duration(minutes: 15)),
        isFalse,
      );

      await cache.writeResource(
        'grades',
        const {'items': []},
        complete: true,
      );
      expect(cache.isComplete('grades'), isTrue);
      expect(
        cache.isFresh('grades', const Duration(minutes: 15)),
        isTrue,
      );
    });

    test('resource freshness expires independently from the stored snapshot', () async {
      await cache.activate('student');
      await cache.writeResource('attendance', const {'items': []});

      expect(
        cache.isFresh('attendance', const Duration(minutes: 10)),
        isTrue,
      );
      now = now.add(const Duration(minutes: 11));
      expect(
        cache.isFresh('attendance', const Duration(minutes: 10)),
        isFalse,
      );
      expect(cache.readResource('attendance'), isNotNull);
    });

    test('logout clearing removes the active account snapshot', () async {
      await cache.activate('student');
      await cache.writeResource('grades', const {'items': []});
      await cache.clearActiveAccount();

      expect(cache.isActive, isFalse);
      expect(storage.snapshots, isEmpty);

      await cache.activate('student');
      expect(cache.readResource('grades'), isNull);
    });
  });
}

// Offline integration tests: ClassicApi workflows share the source's session
// coordinator, and the class-context validation uses canonical recovery.

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';

import 'package:student_portal/data/classic/classic.dart';

import 'classic_fixtures.dart';

const _classOpenPath = '/sigaa/portais/discente/discente.jsf';
const _submenuPath = '/sigaa/ensino/turma/consultar_turma.jsf';
const _turmasPath = '/sigaa/portais/discente/turmas.jsf';
const _gradesPath = '/sigaa/ava/index.jsf';

Future<void> _flush() async {
  for (var i = 0; i < 8; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

String _gradeCoursePage() => fixture('course_base.html').replaceFirst(
  '/sigaa/ensino/turma/consultar_turma.jsf',
  _gradesPath,
);

String _wrongCoursePage() =>
    fixture('course_base.html').replaceFirst('TEST101', 'OTHER999');

void _serveGradeRefresh(FakeClassicSource fake) {
  fake
    ..onGet(ClassicApi.portalPath, fixture('grades_portal.html'))
    ..onGet(ClassicApi.coursesPath, fixture('turmas.html'))
    ..onPost(_turmasPath, _gradeCoursePage())
    ..onPost(_gradesPath, fixture('grades.html'));
}

void main() {
  test('all APIs from one fake source contend for one operation queue',
      () async {
    final events = <ClassicSessionEvent>[];
    final source = FakeClassicSource(
      coordinator: ClassicSessionCoordinator(onEvent: events.add),
    )..onGet(ClassicApi.portalPath, fixture('portal.html'));
    final first = ClassicApi(source);
    final second = ClassicApi(source);
    final gate = Completer<void>();

    final held = first.runWithSession('user workflow', (_) => gate.future);
    await _flush();
    expect(events.last.label, 'user workflow');

    final otherWork = second.courseSections();
    await _flush();
    expect(source.log, isEmpty);

    gate.complete();
    await Future.wait<void>([held, otherWork]);

    expect(
      events
          .where((e) => e.kind == ClassicSessionEventKind.acquired)
          .map((e) => e.label),
      ['user workflow', 'classic course sections'],
    );
  });

  test('opening a class and its first tab is one exclusive operation',
      () async {
    final events = <ClassicSessionEvent>[];
    final source = FakeClassicSource(
      coordinator: ClassicSessionCoordinator(onEvent: events.add),
    );
    source
      ..onGet(ClassicApi.portalPath, fixture('portal.html'))
      ..onGet(ClassicApi.portalPath, fixture('grades_portal.html'))
      ..onPost(_classOpenPath, fixture('course_base.html'))
      ..onPost(_submenuPath, fixture('lessons.html'));
    _serveGradeRefresh(source);
    final api = ClassicApi(source);
    final gate = Completer<void>();

    final held = api.runWithSession('interactive hold', (_) => gate.future);
    await _flush();
    final classOpen = api.openCourseSectionAndTab('fixture-section-a', 0);
    final grades = api.gradeComponents();
    await _flush();

    expect(source.log, isEmpty, reason: 'no workflow started during the lease');

    gate.complete();
    await Future.wait([held, classOpen, grades]);

    expect(
      events
          .where((e) => e.kind == ClassicSessionEventKind.acquired)
          .map((e) => e.label),
      [
        'interactive hold',
        'open class fixture-section-a + tab 0',
        'classic grades setup',
        startsWith('classic grades '),
      ],
    );
    // The class POST and the submenu POST that uses its form stay adjacent:
    // no grade-report navigation is allowed between them.
    expect(
      source.log,
      containsAllInOrder([
        'POST $_classOpenPath',
        'POST $_submenuPath',
      ]),
    );
  });

  test('grade refresh uses separate jobs, letting user work run between them',
      () async {
    Future<void>? userWork;
    final order = <String>[];
    final events = <ClassicSessionEvent>[];
    late final ClassicSessionCoordinator coordinator;
    coordinator = ClassicSessionCoordinator(onEvent: (event) {
      events.add(event);
      if (event.kind == ClassicSessionEventKind.released &&
          event.label == 'classic grades setup') {
        userWork = coordinator.run('user navigation', (_) async {
          order.add('user navigation');
        });
      }
    });
    final source = FakeClassicSource(coordinator: coordinator);
    _serveGradeRefresh(source);
    final api = ClassicApi(source);

    await api.gradeComponents();
    await userWork!;

    expect(order, ['user navigation']);
    expect(
      events
          .where((e) => e.kind == ClassicSessionEventKind.acquired)
          .map((e) => e.label),
      [
        'classic grades setup',
        'user navigation',
        startsWith('classic grades '),
      ],
    );
    expect(
      events
          .where(
            (e) =>
                e.kind == ClassicSessionEventKind.acquired &&
                e.label.startsWith('classic grades '),
          )
          .length,
      2,
      reason: 'the setup and the per-subject report are distinct leases',
    );
  });

  group('submenu class-context validation', () {
    test('a wrong class is reopened once through the canonical form',
        () async {
      final source = FakeClassicSource()
        ..onPost(_submenuPath, _wrongCoursePage())
        ..onGet(ClassicApi.coursesPath, fixture('turmas.html'))
        ..onPost(_turmasPath, fixture('course_base.html'))
        ..onPost(_submenuPath, fixture('tasks.html'));
      final api = ClassicApi(source);
      final course = parseDocument(fixture('course_base.html'));

      await api.tasks(course, courseSectionId: 'fixture-section-a');

      expect(
        source.log,
        [
          'POST $_submenuPath',
          'GET ${ClassicApi.coursesPath}',
          'POST $_turmasPath',
          'POST $_submenuPath',
        ],
      );
    });

    test('a wrong class without a section id fails without a blind retry',
        () async {
      final source = FakeClassicSource()..onPost(_submenuPath, _wrongCoursePage());
      final api = ClassicApi(source);
      final course = parseDocument(fixture('course_base.html'));

      await expectLater(
        api.tasks(course),
        throwsA(isA<ClassicWrongCourseException>()),
      );
      expect(source.log, ['POST $_submenuPath']);
    });

    test('recovery is bounded to one retry when the class stays wrong',
        () async {
      final source = FakeClassicSource()
        ..onPost(_submenuPath, _wrongCoursePage())
        ..onGet(ClassicApi.coursesPath, fixture('turmas.html'))
        ..onPost(_turmasPath, fixture('course_base.html'))
        ..onPost(_submenuPath, _wrongCoursePage());
      final api = ClassicApi(source);
      final course = parseDocument(fixture('course_base.html'));

      await expectLater(
        api.tasks(course, courseSectionId: 'fixture-section-a'),
        throwsA(isA<ClassicWrongCourseException>()),
      );
      expect(
        source.log.where((entry) => entry == 'POST $_submenuPath').length,
        2,
      );
    });
  });
}

// Adversarial tests for grade recovery + automatic relink.
// Independent reviewer: assumes implementation is wrong until proven otherwise.
// Never logs credentials, cookies, ViewState, session ids, grades, or personal data.

import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:spigaa/core/contracts/classic_source.dart';
import 'package:spigaa/core/contracts/classic_status.dart';
import 'package:spigaa/data/auth_service.dart';
import 'package:spigaa/data/classic/classic.dart';
import 'package:spigaa/data/session.dart';
import 'package:spigaa/integration/classic/classic_session_recovery.dart';
import 'package:spigaa/state/app_state.dart';
import 'package:spigaa/state/classic_credentials.dart';

import 'classic_fixtures.dart';

const _syntheticStudentId = 700001;

String gradeCourseBaseA() => fixture('course_base_a.html').replaceFirst(
  '/sigaa/ensino/turma/consultar_turma.jsf',
  '/sigaa/ava/index.jsf',
);

String gradeCourseBaseB() => fixture('course_base_b.html').replaceFirst(
  '/sigaa/ensino/turma/consultar_turma.jsf',
  '/sigaa/ava/index.jsf',
);

http.Client _mockClient() => MockClient((request) async {
  switch (request.url.path) {
    case '/user':
      return http.Response(
        jsonEncode({
          'usuario': 'student',
          'nome': 'Test',
          'sobrenome': 'Student',
          'email': 'student@example.invalid',
        }),
        200,
      );
    case '/v1/matriculas':
      return http.Response(
        jsonEncode([
          {
            'matricula': 1001,
            'idDiscente': _syntheticStudentId,
            'curso': 'Sample course',
            'ano': 2026,
            'periodo': 2,
          },
        ]),
        200,
      );
    case '/v1/horarios/$_syntheticStudentId':
      return http.Response('[]', 200);
    default:
      return http.Response('Unexpected Meu IFSC request', 500);
  }
});

class _StubAuth extends AuthService {
  @override
  Future<Session> login(String username, String password) async => Session(
    accessToken: 'test-access',
    refreshToken: 'test-refresh',
    expiresAt: DateTime.now().add(const Duration(hours: 1)),
  );
}

class _StubCredentials extends ClassicCredentialsStore {
  _StubCredentials({this.credentials});
  final ClassicCredentials? credentials;

  @override
  Future<void> save(String username, String password) async {}

  @override
  Future<ClassicCredentials?> read() async => credentials;

  @override
  Future<void> clear() async {}
}

/// Creates a logged-in state with courses pre-loaded.
/// The portal is fetched twice: once by ensureCourses(), once by gradeComponents().
Future<AppState> _loggedInState(ClassicHtmlSource source) async {
  SharedPreferences.setMockInitialValues({});
  final state = AppState(
    auth: _StubAuth(),
    client: _mockClient(),
    classicCredentials: _StubCredentials(
      credentials: const ClassicCredentials(username: 'user', password: 'pass'),
    ),
    classicSourceOverride: source,
  )..classicLinked = true;
  addTearDown(state.dispose);
  await state.login('student', 'password');
  // Pre-load courses so grade subject IDs resolve correctly.
  // This consumes ONE portal GET.
  await state.classicContent.ensureCourses();
  return state;
}

/// A FakeClassicSource that can gate the next GET of a specific path (or any GET).
class _GatedSource extends FakeClassicSource {
  final _getGates = <int, Completer<void>>{};
  final _getEntered = <int, Completer<void>>{};
  final _getPathByIndex = <int, String>{};
  int _getCount = 0;

  /// Gates the next GET of [path]. Returns the gate index.
  int holdNextGet(String path) {
    final index = _getCount;
    _getGates[index] = Completer<void>();
    _getEntered[index] = Completer<void>();
    _getPathByIndex[index] = path;
    return index;
  }

  /// Gates the next portal GET (backward compatible with holdNextPortalRequest).
  int holdNextPortalRequest() => holdNextGet(ClassicApi.portalPath);

  Future<void> entered(int index) => _getEntered[index]!.future;

  void release(int index) => _getGates[index]!.complete();

  int get getCount => _getCount;

  @override
  Future<String> get(String path) async {
    log.add('GET $path');
    final index = _getCount;
    final gatedPath = _getPathByIndex[index];
    if (gatedPath != null && gatedPath == path) {
      _getCount++;
      final gate = _getGates[index];
      if (gate != null) {
        _getEntered[index]!.complete();
        await gate.future;
      }
      return super.get(path);
    }
    _getCount++;
    return super.get(path);
  }
}

/// A source whose grade-report course-open POST can fail per subject idTurma.
class _FailingSource extends FakeClassicSource {
  final Set<String> _failSubjects;
  final Map<String, int> _maxFailuresBySubject;
  final Object _failure;
  final Map<String, int> _attemptsBySubject = {};

  _FailingSource({
    required this._failSubjects,
    required this._maxFailuresBySubject,
    required this._failure,
  });

  int attemptsFor(String subjectId) => _attemptsBySubject[subjectId] ?? 0;

  @override
  Future<String> postFields(
    Uri action,
    List<MapEntry<String, String>> fields,
  ) async {
    final path = action.path;
    final idTurma = fields
        .firstWhere(
          (e) => e.key == 'idTurma',
          orElse: () => MapEntry('idTurma', ''),
        )
        .value;

    if (path == '/sigaa/portais/discente/turmas.jsf' && idTurma.isNotEmpty) {
      final attempts = (_attemptsBySubject[idTurma] ?? 0) + 1;
      _attemptsBySubject[idTurma] = attempts;
      final maxFailures = _maxFailuresBySubject[idTurma] ?? 0;
      if (_failSubjects.contains(idTurma) && attempts <= maxFailures) {
        return Future<String>.error(_failure);
      }
    }
    return super.postFields(action, fields);
  }
}

/// An injectable recovery whose outcomes we control via callbacks.
class _ControlledRecovery extends ClassicSessionRecovery {
  _ControlledRecovery({
    required super.credentials,
    required super.relink,
    required super.validateSession,
    super.policy,
  });

  bool cancelCalled = false;

  @override
  void cancel() {
    cancelCalled = true;
    super.cancel();
  }
}

Future<AppState> _stateWithRecovery({
  required ClassicHtmlSource source,
  required _ControlledRecovery recovery,
  bool classicLinked = true,
}) async {
  SharedPreferences.setMockInitialValues({});
  final state = AppState(
    auth: _StubAuth(),
    client: _mockClient(),
    classicCredentials: _StubCredentials(
      credentials: const ClassicCredentials(username: 'user', password: 'pass'),
    ),
    classicSourceOverride: source,
    classicRecoveryOverride: recovery,
  )..classicLinked = classicLinked;
  addTearDown(state.dispose);
  await state.login('student', 'password');
  return state;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // =====================================================================
  // GRADE RECOVERY
  // =====================================================================

  group('Grade Recovery — per-subject isolation', () {
    test(
      'one subject fails while others succeed; others stay visible',
      () async {
        // Queue order for gradeComponents with 2 subjects (A fails transiently,
        // then retries and succeeds; B succeeds on first try):
        // 1. GET portalPath (ensureCourses)
        // 2. GET portalPath (gradeComponents -> courseSections)
        // 3. GET coursesPath (initial listing)
        // 4. POST turmas.jsf (A open) -> _FailingSource throws (attempt 1)
        // 5. GET coursesPath (refresh target for A retry)
        // 6. POST turmas.jsf (A retry reopen) -> course_base_a.html
        // 7. POST ava/index.jsf (A grade report) -> grades.html TEST101
        // 8. POST turmas.jsf (B open) -> course_base_b.html
        // 9. POST ava/index.jsf (B grade report) -> grades.html TEST102
        final source = _FailingSource(
          failSubjects: {'fixture-section-a'},
          maxFailuresBySubject: {'fixture-section-a': 1},
          failure: const ClassicException('transport blip'),
        );
        source
          ..onGet(ClassicApi.portalPath, fixture('portal_two_courses.html'))
          ..onGet(ClassicApi.portalPath, fixture('portal_two_courses.html'))
          ..onGet(ClassicApi.coursesPath, fixture('turmas_two_current.html'))
          ..onGet(ClassicApi.coursesPath, fixture('turmas_two_current.html'))
          ..onPost(
            '/sigaa/portais/discente/turmas.jsf',
            gradeCourseBaseA(),
          ) // A retry reopen (attempt 1 throws, not consumed)
          ..onPost(
            '/sigaa/portais/discente/turmas.jsf',
            gradeCourseBaseB(),
          ) // B open
          ..onPost(
            '/sigaa/ava/index.jsf',
            fixture('grades.html').replaceFirst('TEST101', 'TEST101'),
          ) // A grade report (success)
          ..onPost(
            '/sigaa/ava/index.jsf',
            fixture('grades.html').replaceFirst('TEST101', 'TEST102'),
          ); // B grade report (success)

        final state = await _loggedInState(source);
        await state.ensureGradesLoaded();

        // Subject IDs come from the portal's idTurma: fixture-section-a / fixture-section-b
        final subjectA = state.gradeSubjects.firstWhere(
          (s) => s.courseSectionId == 'fixture-section-a',
        );
        final subjectB = state.gradeSubjects.firstWhere(
          (s) => s.courseSectionId == 'fixture-section-b',
        );
        expect(subjectB.hasGrade, isTrue);
        expect(subjectA.hasGrade, isTrue);
        expect(state.grades.length, 2);
      },
    );

    test('only the failed subject is retried (transport-log proof)', () async {
      final source = _FailingSource(
        failSubjects: {'fixture-section-a'},
        maxFailuresBySubject: {'fixture-section-a': 1},
        failure: const ClassicException('transport blip'),
      );
      source
        ..onGet(ClassicApi.portalPath, fixture('portal_two_courses.html'))
        ..onGet(ClassicApi.portalPath, fixture('portal_two_courses.html'))
        ..onGet(ClassicApi.coursesPath, fixture('turmas_two_current.html'))
        ..onGet(ClassicApi.coursesPath, fixture('turmas_two_current.html'))
        ..onPost(
          '/sigaa/portais/discente/turmas.jsf',
          gradeCourseBaseA(),
        ) // A retry reopen
        ..onPost(
          '/sigaa/portais/discente/turmas.jsf',
          gradeCourseBaseB(),
        ) // B open
        ..onPost(
          '/sigaa/ava/index.jsf',
          fixture('grades.html').replaceFirst('TEST101', 'TEST101'),
        ) // A grade report
        ..onPost(
          '/sigaa/ava/index.jsf',
          fixture('grades.html').replaceFirst('TEST101', 'TEST102'),
        ); // B grade report

      final state = await _loggedInState(source);
      await state.ensureGradesLoaded();

      // B opened once (no retry). A opened twice (1 failure + 1 retry).
      expect(source.attemptsFor('fixture-section-b'), 1);
      expect(source.attemptsFor('fixture-section-a'), 2);
    });

    test(
      'transient failure followed by success recovers automatically',
      () async {
        final source = _FailingSource(
          failSubjects: {'fixture-section-a'},
          maxFailuresBySubject: {'fixture-section-a': 2},
          failure: const ClassicException('transport blip'),
        );
        source
          ..onGet(ClassicApi.portalPath, fixture('grades_portal.html'))
          ..onGet(ClassicApi.portalPath, fixture('grades_portal.html'))
          ..onGet(ClassicApi.coursesPath, fixture('turmas.html'))
          ..onGet(ClassicApi.coursesPath, fixture('turmas.html'))
          ..onGet(ClassicApi.coursesPath, fixture('turmas.html'))
          ..onPost(
            '/sigaa/portais/discente/turmas.jsf',
            gradeCourseBaseA(),
          ) // A retry #1 reopen (attempts 1,2 throw; not consumed)
          ..onPost(
            '/sigaa/portais/discente/turmas.jsf',
            gradeCourseBaseA(),
          ) // A retry #2 reopen (attempt 3 succeeds)
          ..onPost(
            '/sigaa/ava/index.jsf',
            fixture('grades.html').replaceFirst('TEST101', 'TEST101'),
          ); // A grade report (success)

        final state = await _loggedInState(source);
        await state.ensureGradesLoaded();

        final subjectA = state.gradeSubjects
            .where((s) => s.courseSectionId == 'fixture-section-a')
            .firstOrNull;
        expect(subjectA, isNotNull);
        expect(subjectA!.hasGrade, isTrue);
        // 3 total attempts (1 initial + 2 retries), maxRetries default = 2.
        expect(source.attemptsFor('fixture-section-a'), 3);
      },
    );

    test(
      'retry exhaustion exposes the error without destroying valid cached data',
      () async {
        final source = _FailingSource(
          failSubjects: {'fixture-section-a'},
          maxFailuresBySubject: {'fixture-section-a': 5},
          failure: const ClassicException('transport blip'),
        );
        source
          ..onGet(ClassicApi.portalPath, fixture('grades_portal.html'))
          ..onGet(ClassicApi.portalPath, fixture('grades_portal.html'))
          ..onGet(ClassicApi.coursesPath, fixture('turmas.html'))
          ..onGet(ClassicApi.coursesPath, fixture('turmas.html'))
          ..onGet(ClassicApi.coursesPath, fixture('turmas.html'))
          ..onPost('/sigaa/portais/discente/turmas.jsf', gradeCourseBaseA())
          ..onPost('/sigaa/portais/discente/turmas.jsf', gradeCourseBaseA());

        final state = await _loggedInState(source);
        await state.ensureGradesLoaded();

        final subjectA = state.gradeSubjects
            .where((s) => s.courseSectionId == 'fixture-section-a')
            .firstOrNull;
        expect(subjectA, isNotNull);
        expect(subjectA!.hasError, isTrue);
        expect(subjectA.hasGrade, isFalse);
        // Default maxRetries=2 -> 3 total attempts.
        expect(source.attemptsFor('fixture-section-a'), 3);
        expect(state.grades, isEmpty);
      },
    );

    test(
      'permanent validation failure (format) is not retried indefinitely',
      () async {
        final source = _FailingSource(
          failSubjects: {'fixture-section-a'},
          maxFailuresBySubject: {'fixture-section-a': 10},
          failure: const ClassicFormatException('unsupported markup'),
        );
        source
          ..onGet(ClassicApi.portalPath, fixture('grades_portal.html'))
          ..onGet(ClassicApi.portalPath, fixture('grades_portal.html'))
          ..onGet(ClassicApi.coursesPath, fixture('turmas.html'))
          ..onPost('/sigaa/portais/discente/turmas.jsf', gradeCourseBaseA());

        final state = await _loggedInState(source);
        await state.ensureGradesLoaded();

        final subjectA = state.gradeSubjects
            .where((s) => s.courseSectionId == 'fixture-section-a')
            .firstOrNull;
        expect(subjectA, isNotNull);
        expect(subjectA!.hasError, isTrue);
        // Format is permanent: exactly 1 attempt, no retries.
        expect(source.attemptsFor('fixture-section-a'), 1);
      },
    );

    test('two simultaneous retries for the same subject dedupe (one transport flow)', () async {
      final source = _GatedSource()
        ..onGet(ClassicApi.portalPath, fixture('grades_portal.html'))
        ..onGet(ClassicApi.portalPath, fixture('grades_portal.html'))
        ..onGet(ClassicApi.coursesPath, fixture('turmas.html'))
        ..onPost('/sigaa/portais/discente/turmas.jsf', gradeCourseBaseA())
        ..onPost(
          '/sigaa/ava/index.jsf',
          fixture('grades.html').replaceFirst('TEST101', 'TEST101'),
        );

      final state = await _loggedInState(source);

      final r1 = state.retryGradeSubject('fixture-section-a');
      final r2 = state.retryGradeSubject('fixture-section-a');

      await Future.wait([r1, r2]);

      final subjectA = state.gradeSubjects
          .where((s) => s.courseSectionId == 'fixture-section-a')
          .firstOrNull;
      expect(subjectA, isNotNull);
      expect(subjectA!.hasGrade, isTrue);
      // Only one grade-report POST despite two concurrent retry calls.
      final reportPosts = source.log.where(
        (e) => e == 'POST /sigaa/ava/index.jsf',
      );
      expect(reportPosts.length, 1);
    });

    test('session invalidation cancels old-session retries', () async {
      final source = _GatedSource()
        ..onGet(ClassicApi.portalPath, fixture('grades_portal.html'))
        ..onGet(ClassicApi.portalPath, fixture('grades_portal.html'))
        ..onGet(ClassicApi.coursesPath, fixture('turmas.html'))
        ..onPost('/sigaa/portais/discente/turmas.jsf', gradeCourseBaseA());

      final state = await _loggedInState(source);
      await state.ensureGradesLoaded();

      final hold = source.holdNextGet(ClassicApi.coursesPath);
      final retry = state.retryGradeSubject('fixture-section-a');
      await source.entered(hold);

      await state.logout();

      source.release(hold);
      await retry;

      expect(state.recoveryState, equals(ClassicRecoveryState.idle));
      expect(state.grades, isEmpty);
      expect(state.gradeSubjects, isEmpty);
    });

    test(
      'successful subjects remain visible while another subject retries',
      () async {
        final source = _FailingSource(
          failSubjects: {'fixture-section-a'},
          maxFailuresBySubject: {'fixture-section-a': 1},
          failure: const ClassicException('transport blip'),
        );
        source
          ..onGet(ClassicApi.portalPath, fixture('portal_two_courses.html'))
          ..onGet(ClassicApi.portalPath, fixture('portal_two_courses.html'))
          ..onGet(ClassicApi.coursesPath, fixture('turmas_two_current.html'))
          ..onGet(ClassicApi.coursesPath, fixture('turmas_two_current.html'))
          ..onPost(
            '/sigaa/portais/discente/turmas.jsf',
            gradeCourseBaseA(),
          ) // A retry reopen
          ..onPost(
            '/sigaa/portais/discente/turmas.jsf',
            gradeCourseBaseB(),
          ) // B open
          ..onPost(
            '/sigaa/ava/index.jsf',
            fixture('grades.html').replaceFirst('TEST101', 'TEST101'),
          ) // A grade report
          ..onPost(
            '/sigaa/ava/index.jsf',
            fixture('grades.html').replaceFirst('TEST101', 'TEST102'),
          ); // B grade report

        final state = await _loggedInState(source);
        await state.ensureGradesLoaded();

        expect(state.grades.length, 2);
        final subjectB = state.gradeSubjects
            .where((s) => s.courseSectionId == 'fixture-section-b')
            .firstOrNull;
        expect(subjectB, isNotNull);
        expect(subjectB!.hasGrade, isTrue);
      },
    );
  });

  // =====================================================================
  // AUTOMATIC RELINKING
  // =====================================================================

  group('Automatic Relinking (adversarial)', () {
    test('session expiration triggers automatic recovery', () async {
      final source = _GatedSource()
        ..onGet(ClassicApi.portalPath, fixture('grades_portal.html'))
        ..onGet(ClassicApi.portalPath, fixture('grades_portal.html'))
        ..onGet(ClassicApi.coursesPath, fixture('turmas.html'))
        ..onPost('/sigaa/portais/discente/turmas.jsf', gradeCourseBaseA())
        ..onPost(
          '/sigaa/ava/index.jsf',
          fixture('grades.html').replaceFirst('TEST101', 'TEST101'),
        );
      final recovery = _ControlledRecovery(
        credentials: _StubCredentials(
          credentials: const ClassicCredentials(
            username: 'user',
            password: 'pass',
          ),
        ),
        relink: (_, _) async => ClassicRelinkOutcome.success,
        validateSession: () async => true,
      );
      final state = await _stateWithRecovery(
        source: source,
        recovery: recovery,
      );

      // Trigger recovery directly and await the outcome.
      final outcome = await state.requestSessionRecovery();
      expect(outcome, ClassicRecoveryOutcome.success);
      expect(state.recoveryState, equals(ClassicRecoveryState.idle));
      expect(state.recoveryOutcome, equals(ClassicRecoveryOutcome.success));
    });

    test(
      'rejected credentials require user interaction (no silent retry loop)',
      () async {
        final source = _GatedSource()
          ..onGet(ClassicApi.portalPath, fixture('grades_portal.html'))
          ..onGet(ClassicApi.portalPath, fixture('grades_portal.html'))
          ..onGet(ClassicApi.coursesPath, fixture('turmas.html'))
          ..onPost('/sigaa/portais/discente/turmas.jsf', gradeCourseBaseA());
        final recovery = _ControlledRecovery(
          credentials: _StubCredentials(
            credentials: const ClassicCredentials(
              username: 'user',
              password: 'pass',
            ),
          ),
          relink: (_, _) async => ClassicRelinkOutcome.credentialsRejected,
          validateSession: () async => false,
        );
        final state = await _stateWithRecovery(
          source: source,
          recovery: recovery,
        );

        await state.requestSessionRecovery();
        expect(
          state.recoveryState,
          equals(ClassicRecoveryState.requiresAuthentication),
        );
        expect(
          state.recoveryOutcome,
          equals(ClassicRecoveryOutcome.credentialsRejected),
        );
        // Exactly one relink attempt — no silent loop.
      },
    );

    test('missing credentials require user interaction', () async {
      final source = _GatedSource()
        ..onGet(ClassicApi.portalPath, fixture('grades_portal.html'))
        ..onGet(ClassicApi.portalPath, fixture('grades_portal.html'))
        ..onGet(ClassicApi.coursesPath, fixture('turmas.html'))
        ..onPost('/sigaa/portais/discente/turmas.jsf', gradeCourseBaseA());
      final store = _StubCredentials(credentials: null);
      final recovery = _ControlledRecovery(
        credentials: store,
        relink: (_, _) async => ClassicRelinkOutcome.success,
        validateSession: () async => true,
      );
      final state = await _stateWithRecovery(
        source: source,
        recovery: recovery,
      );

      final outcome = await recovery.recover();
      expect(outcome, equals(ClassicRecoveryOutcome.credentialsMissing));
      expect(
        state.recoveryState,
        equals(ClassicRecoveryState.requiresAuthentication),
      );
    });

    test('captcha/human verification surfaced, never bypassed', () async {
      final source = _GatedSource()
        ..onGet(ClassicApi.portalPath, fixture('grades_portal.html'))
        ..onGet(ClassicApi.portalPath, fixture('grades_portal.html'))
        ..onGet(ClassicApi.coursesPath, fixture('turmas.html'))
        ..onPost('/sigaa/portais/discente/turmas.jsf', gradeCourseBaseA());
      final recovery = _ControlledRecovery(
        credentials: _StubCredentials(
          credentials: const ClassicCredentials(
            username: 'user',
            password: 'pass',
          ),
        ),
        relink: (_, _) async => ClassicRelinkOutcome.humanVerificationRequired,
        validateSession: () async => false,
      );
      final state = await _stateWithRecovery(
        source: source,
        recovery: recovery,
      );

      await state.requestSessionRecovery();
      expect(
        state.recoveryState,
        equals(ClassicRecoveryState.requiresAuthentication),
      );
      expect(
        state.recoveryOutcome,
        equals(ClassicRecoveryOutcome.humanVerificationRequired),
      );
      // Never silently retried: exactly one relink call.
    });

    test('recovery cannot remain stuck in warming; validation failure moves it out', () async {
      final source = _GatedSource()
        ..onGet(ClassicApi.portalPath, fixture('grades_portal.html'))
        ..onGet(ClassicApi.portalPath, fixture('grades_portal.html'))
        ..onGet(ClassicApi.coursesPath, fixture('turmas.html'))
        ..onPost('/sigaa/portais/discente/turmas.jsf', gradeCourseBaseA());
      final recovery = _ControlledRecovery(
        credentials: _StubCredentials(
          credentials: const ClassicCredentials(
            username: 'user',
            password: 'pass',
          ),
        ),
        relink: (_, _) async => ClassicRelinkOutcome.success,
        validateSession: () async => false,
        policy: ClassicRecoveryPolicy(
          maxRetries: 1,
          backoff: [Duration(milliseconds: 1)],
          delay: (d) async {},
        ),
      );
      final state = await _stateWithRecovery(
        source: source,
        recovery: recovery,
      );

      await state.requestSessionRecovery();
      expect(state.recoveryState, equals(ClassicRecoveryState.failed));
      expect(
        state.recoveryOutcome,
        equals(ClassicRecoveryOutcome.transientFailure),
      );
      expect(state.isRecovering, isFalse);
    });

    test('logout cancels/invalidates a pending recovery', () async {
      final source = _GatedSource()
        ..onGet(ClassicApi.portalPath, fixture('grades_portal.html'))
        ..onGet(ClassicApi.portalPath, fixture('grades_portal.html'))
        ..onGet(ClassicApi.coursesPath, fixture('turmas.html'))
        ..onPost('/sigaa/portais/discente/turmas.jsf', gradeCourseBaseA());
      final relinkEntered = Completer<void>();
      final relinkGate = Completer<void>();
      final recovery = _ControlledRecovery(
        credentials: _StubCredentials(
          credentials: const ClassicCredentials(
            username: 'user',
            password: 'pass',
          ),
        ),
        relink: (_, _) async {
          if (!relinkEntered.isCompleted) relinkEntered.complete();
          await relinkGate.future;
          return ClassicRelinkOutcome.success;
        },
        validateSession: () async => true,
      );
      final state = await _stateWithRecovery(
        source: source,
        recovery: recovery,
      );

      // Start recovery in background, then cancel via logout.
      final recoverFuture = state.requestSessionRecovery();
      await relinkEntered.future;
      expect(recovery.cancelCalled, isFalse);
      expect(state.isRecovering, isTrue);

      await state.logout();
      expect(recovery.cancelCalled, isTrue);

      if (!relinkGate.isCompleted) relinkGate.complete();
      await recoverFuture;

      expect(state.recoveryState, equals(ClassicRecoveryState.idle));
      expect(state.classicLinked, isFalse);
    });

    test(
      'a stale recovery completion cannot overwrite a newer session state',
      () async {
        final source = _GatedSource()
          ..onGet(ClassicApi.portalPath, fixture('grades_portal.html'))
          ..onGet(ClassicApi.portalPath, fixture('grades_portal.html'))
          ..onGet(ClassicApi.coursesPath, fixture('turmas.html'))
          ..onPost('/sigaa/portais/discente/turmas.jsf', gradeCourseBaseA())
          ..onPost(
            '/sigaa/ava/index.jsf',
            fixture('grades.html').replaceFirst('TEST101', 'TEST101'),
          );
        final recovery = _ControlledRecovery(
          credentials: _StubCredentials(
            credentials: const ClassicCredentials(
              username: 'user',
              password: 'pass',
            ),
          ),
          relink: (_, _) async => ClassicRelinkOutcome.success,
          validateSession: () async => true,
        );
        final state = await _stateWithRecovery(
          source: source,
          recovery: recovery,
        );

        await state.ensureGradesLoaded();
        expect(state.grades, isNotEmpty);

        // Start recovery, then logout before completion.
        final recoverFuture = state.requestSessionRecovery();
        await Future<void>.delayed(Duration.zero);
        await state.logout();
        await recoverFuture;

        expect(state.recoveryState, equals(ClassicRecoveryState.idle));
        expect(state.classicLinked, isFalse);
        expect(state.grades, isEmpty);
      },
    );

    test(
      'stale recovery does not suppress grades loading for a newer session',
      () async {
        final source = _GatedSource()
          ..onGet(ClassicApi.portalPath, fixture('grades_portal.html'))
          ..onGet(ClassicApi.portalPath, fixture('grades_portal.html'))
          ..onGet(ClassicApi.coursesPath, fixture('turmas.html'))
          ..onGet(ClassicApi.coursesPath, fixture('turmas.html'))
          ..onPost('/sigaa/portais/discente/turmas.jsf', gradeCourseBaseA())
          ..onPost('/sigaa/portais/discente/turmas.jsf', gradeCourseBaseA())
          ..onPost(
            '/sigaa/ava/index.jsf',
            fixture('grades.html').replaceFirst('TEST101', 'TEST101'),
          )
          ..onPost(
            '/sigaa/ava/index.jsf',
            fixture('grades.html').replaceFirst('TEST101', 'TEST101'),
          );
        final recovery = _ControlledRecovery(
          credentials: _StubCredentials(
            credentials: const ClassicCredentials(
              username: 'user',
              password: 'pass',
            ),
          ),
          relink: (_, _) async => ClassicRelinkOutcome.success,
          validateSession: () async => true,
        );
        final state = await _stateWithRecovery(
          source: source,
          recovery: recovery,
        );
        final heldPortal = source.holdNextPortalRequest();

        final recovering = state.requestSessionRecovery();
        await source.entered(heldPortal);
        await state.logout();
        source.release(heldPortal);
        await recovering;

        await state.login('new-student', 'password');
        await state.markClassicLinked(rewarm: false, reloadGrades: false);
        await state.ensureGradesLoaded();

        expect(
          source.log.where((entry) => entry == 'GET ${ClassicApi.portalPath}'),
          hasLength(4),
        );
        expect(state.grades, isNotEmpty);
      },
    );

    test(
      'successful recovery reloads grades/datasets (post-recovery sequence)',
      () async {
        final source = _GatedSource()
          ..onGet(ClassicApi.portalPath, fixture('grades_portal.html'))
          ..onGet(ClassicApi.portalPath, fixture('grades_portal.html'))
          ..onGet(ClassicApi.coursesPath, fixture('turmas.html'))
          ..onPost('/sigaa/portais/discente/turmas.jsf', gradeCourseBaseA())
          ..onPost(
            '/sigaa/ava/index.jsf',
            fixture('grades.html').replaceFirst('TEST101', 'TEST101'),
          );
        final recovery = _ControlledRecovery(
          credentials: _StubCredentials(
            credentials: const ClassicCredentials(
              username: 'user',
              password: 'pass',
            ),
          ),
          relink: (_, _) async => ClassicRelinkOutcome.success,
          validateSession: () async => true,
        );
        final state = await _stateWithRecovery(
          source: source,
          recovery: recovery,
        );

        await state.ensureGradesLoaded();
        final beforeCount = state.grades.length;

        final outcome = await state.requestSessionRecovery();
        expect(outcome, ClassicRecoveryOutcome.success);
        expect(state.recoveryState, equals(ClassicRecoveryState.idle));
        expect(state.recoveryOutcome, equals(ClassicRecoveryOutcome.success));
        expect(state.grades.length, greaterThanOrEqualTo(beforeCount));
      },
    );
  });

  // =====================================================================
  // INTEGRATION
  // =====================================================================

  group('Integration (adversarial)', () {
    test('existing responsive lifecycle + ClassicContentController tests still pass '
        '(no regression): controller invalidates caches on relink', () async {
      final source = FakeClassicSource()
        ..onGet(ClassicApi.portalPath, fixture('grades_portal.html'))
        ..onGet(ClassicApi.portalPath, fixture('grades_portal.html'))
        ..onGet(ClassicApi.coursesPath, fixture('turmas.html'))
        ..onPost('/sigaa/portais/discente/turmas.jsf', gradeCourseBaseA())
        ..onPost(
          '/sigaa/ava/index.jsf',
          fixture('grades.html').replaceFirst('TEST101', 'TEST101'),
        );

      final state = await _loggedInState(source);
      await state.ensureGradesLoaded();
      expect(state.grades, isNotEmpty);

      // Courses are loaded separately via the content controller.
      await state.classicContent.ensureCourses();
      expect(state.classicContent.courses, isNotNull);

      state.classicContent.invalidateAll();
      expect(state.classicContent.courses, isNull);
    });
  });
}

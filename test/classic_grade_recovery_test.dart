// Classification and retry policy tests for grade recovery.

import 'package:flutter_test/flutter_test.dart';

import 'package:student_portal/data/classic/classic_errors.dart';
import 'package:student_portal/data/classic/classic_grade_recovery.dart';

void main() {
  group('classifyClassicGradeFailure', () {
    test('ClassicNeedsRelinkException -> sessionExpired', () {
      expect(
        classifyClassicGradeFailure(const ClassicNeedsRelinkException()),
        ClassicGradeFailureKind.sessionExpired,
      );
    });

    test('ClassicWrongCourseException -> wrongCourse', () {
      expect(
        classifyClassicGradeFailure(
          const ClassicWrongCourseException('mismatch'),
        ),
        ClassicGradeFailureKind.wrongCourse,
      );
    });

    test('ClassicFormatException (base) -> format', () {
      expect(
        classifyClassicGradeFailure(
          const ClassicFormatException('parse error'),
        ),
        ClassicGradeFailureKind.format,
      );
    });

    test('ClassicSubmenuAbsentException -> format', () {
      expect(
        classifyClassicGradeFailure(
          const ClassicSubmenuAbsentException('no Ver Notas'),
        ),
        ClassicGradeFailureKind.format,
      );
    });

    test('ClassicFormatException mentioning ViewState -> jsfState', () {
      expect(
        classifyClassicGradeFailure(
          const ClassicFormatException('javax.faces.ViewState expired'),
        ),
        ClassicGradeFailureKind.jsfState,
      );
      expect(
        classifyClassicGradeFailure(
          const ClassicFormatException('viewstate missing'),
        ),
        ClassicGradeFailureKind.jsfState,
      );
      expect(
        classifyClassicGradeFailure(
          const ClassicFormatException('ViewState invalid'),
        ),
        ClassicGradeFailureKind.jsfState,
      );
      expect(
        classifyClassicGradeFailure(
          const ClassicFormatException('javax.faces.ViewState missing'),
        ),
        ClassicGradeFailureKind.jsfState,
      );
    });

    test('ClassicTimeoutException -> transient', () {
      expect(
        classifyClassicGradeFailure(const ClassicTimeoutException()),
        ClassicGradeFailureKind.transient,
      );
    });

    test('ClassicException (transport failure) -> transient', () {
      expect(
        classifyClassicGradeFailure(const ClassicException('fetch failed')),
        ClassicGradeFailureKind.transient,
      );
    });

    test('ClassicException (captcha challenge) -> unknown (permanent)', () {
      expect(
        classifyClassicGradeFailure(
          const ClassicException('captcha challenge required'),
        ),
        ClassicGradeFailureKind.unknown,
      );
    });

    test('ClassicException (Turnstile) -> unknown (permanent)', () {
      expect(
        classifyClassicGradeFailure(
          const ClassicException('Turnstile verification required'),
        ),
        ClassicGradeFailureKind.unknown,
      );
    });

    test(
      'ClassicStaleGradeOperationException -> unknown (not sessionExpired)',
      () {
        expect(
          classifyClassicGradeFailure(
            const ClassicStaleGradeOperationException(),
          ),
          ClassicGradeFailureKind.unknown,
        );
      },
    );

    test('Arbitrary Error -> unknown', () {
      expect(
        classifyClassicGradeFailure(Exception('dart core')),
        ClassicGradeFailureKind.unknown,
      );
    });

    test('String throw -> unknown', () {
      expect(
        classifyClassicGradeFailure('raw string error'),
        ClassicGradeFailureKind.unknown,
      );
    });
  });

  group('isRetryableFailureKind', () {
    test('transient -> true', () {
      expect(isRetryableFailureKind(ClassicGradeFailureKind.transient), isTrue);
    });

    test('jsfState -> true', () {
      expect(isRetryableFailureKind(ClassicGradeFailureKind.jsfState), isTrue);
    });

    test('sessionExpired -> false', () {
      expect(
        isRetryableFailureKind(ClassicGradeFailureKind.sessionExpired),
        isFalse,
      );
    });

    test('wrongCourse -> false', () {
      expect(
        isRetryableFailureKind(ClassicGradeFailureKind.wrongCourse),
        isFalse,
      );
    });

    test('format -> false', () {
      expect(isRetryableFailureKind(ClassicGradeFailureKind.format), isFalse);
    });

    test('unknown -> false', () {
      expect(isRetryableFailureKind(ClassicGradeFailureKind.unknown), isFalse);
    });
  });

  group('ClassicGradeRetryPolicy', () {
    test('defaults: maxRetries=2, backoff=[2s, 8s]', () {
      const policy = ClassicGradeRetryPolicy();
      expect(policy.maxRetries, 2);
      expect(policy.backoff, [Duration(seconds: 2), Duration(seconds: 8)]);
      expect(policy.delay, isNull);
    });

    test('allowsRetry: attempts 1, 2, 3 allowed (maxRetries=2), 4 not', () {
      const policy = ClassicGradeRetryPolicy(maxRetries: 2);
      // attempt = 1 (initial), 2 (first retry), 3 (second retry) are allowed
      expect(policy.allowsRetry(1), isTrue);
      expect(policy.allowsRetry(2), isTrue);
      expect(policy.allowsRetry(3), isTrue);
      expect(policy.allowsRetry(4), isFalse);
    });

    test('backoffFor: wait BEFORE attempt n; backoffFor(1)=zero, backoffFor(2)=backoff[0], backoffFor(3)=backoff[1]', () {
      const policy = ClassicGradeRetryPolicy(
        maxRetries: 2,
        backoff: [Duration(seconds: 1), Duration(seconds: 2)],
      );
      expect(policy.backoffFor(1), Duration.zero); // initial attempt
      expect(policy.backoffFor(2), Duration(seconds: 1)); // first retry
      expect(policy.backoffFor(3), Duration(seconds: 2)); // second retry
      expect(policy.backoffFor(4), Duration(seconds: 2)); // clamps to last
    });

    test('backoffFor: empty backoff returns zero', () {
      const policy = ClassicGradeRetryPolicy(backoff: []);
      expect(policy.backoffFor(1), Duration.zero);
      expect(policy.backoffFor(10), Duration.zero);
    });

    test('waitBefore uses injected delay', () async {
      var calledWith = Duration.zero;
      final policy = ClassicGradeRetryPolicy(
        backoff: [Duration(milliseconds: 10)],
        delay: (d) async {
          calledWith = d;
        },
      );
      await policy.waitBefore(1, delay: (d) async => calledWith = d);
      expect(calledWith, Duration.zero); // attempt 1 = no wait
      await policy.waitBefore(2); // uses policy.delay
      expect(calledWith, Duration(milliseconds: 10));
    });

    test('custom delay is stored', () async {
      var called = false;
      final policy = ClassicGradeRetryPolicy(
        delay: (d) async {
          called = true;
        },
      );
      expect(policy.delay, isNotNull);
      await policy.delay!(Duration(milliseconds: 1));
      expect(called, isTrue);
    });
  });

  group('ClassicGradeFailure', () {
    test('constructs with all fields', () {
      const failure = ClassicGradeFailure(
        kind: ClassicGradeFailureKind.transient,
        error: ClassicTimeoutException(),
        courseSectionId: 'sec-1',
        description: 'Test Course',
        attempts: 3,
        cancelled: false,
      );
      expect(failure.kind, ClassicGradeFailureKind.transient);
      expect(failure.courseSectionId, 'sec-1');
      expect(failure.description, 'Test Course');
      expect(failure.attempts, 3);
      expect(failure.cancelled, isFalse);
    });

    test('cancelled flag can be true', () {
      const failure = ClassicGradeFailure(
        kind: ClassicGradeFailureKind.sessionExpired,
        error: ClassicNeedsRelinkException(),
        courseSectionId: 'sec-1',
        description: 'Test Course',
        attempts: 1,
        cancelled: true,
      );
      expect(failure.cancelled, isTrue);
    });
  });

  group('GradeSubjectRetryEvent', () {
    test('constructs with all fields (kind nullable)', () {
      const event = GradeSubjectRetryEvent(
        stage: GradeRetryStage.started,
        courseSectionId: 'sec-1',
        description: 'Test Course',
        attempt: 2,
        kind: null,
      );
      expect(event.stage, GradeRetryStage.started);
      expect(event.courseSectionId, 'sec-1');
      expect(event.description, 'Test Course');
      expect(event.attempt, 2);
      expect(event.kind, isNull);
    });

    test('constructs with kind for failure stages', () {
      const event = GradeSubjectRetryEvent(
        stage: GradeRetryStage.failed,
        courseSectionId: 'sec-1',
        description: 'Test Course',
        attempt: 1,
        kind: ClassicGradeFailureKind.wrongCourse,
      );
      expect(event.stage, GradeRetryStage.failed);
      expect(event.kind, ClassicGradeFailureKind.wrongCourse);
    });
  });

  group('GradeRetryStage', () {
    test('has failed and exhausted stages', () {
      expect(GradeRetryStage.failed, isNotNull);
      expect(GradeRetryStage.exhausted, isNotNull);
      expect(GradeRetryStage.cancelled, isNotNull);
    });
  });
}

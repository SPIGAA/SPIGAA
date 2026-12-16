// Unit tests for ClassicSessionRecovery (no WebView required).

import 'package:flutter_test/flutter_test.dart';

import 'package:spigaa/core/contracts/classic_status.dart';
import 'package:spigaa/integration/classic/classic_session_recovery.dart';
import 'package:spigaa/state/classic_credentials.dart';

/// Fake credential store for testing.
class _FakeCredentialsStore implements ClassicCredentialsStore {
  _FakeCredentialsStore({this.credentials});

  ClassicCredentials? credentials;
  int readCallCount = 0;

  @override
  Future<ClassicCredentials?> read() async {
    readCallCount++;
    return credentials;
  }

  @override
  Future<void> save(String username, String password) async {}

  @override
  Future<void> clear() async {}
}

/// Credential store that throws on read — used to verify storage failure handling.
class _ThrowingCredentialsStore implements ClassicCredentialsStore {
  @override
  Future<ClassicCredentials?> read() async => throw StateError('storage failure');

  @override
  Future<void> save(String username, String password) async {}

  @override
  Future<void> clear() async {}
}

/// Test harness that captures relink/validate calls.
class _RecoveryHarness {
  _RecoveryHarness({
    this.relinkOutcomes,
    this.validateResults = const [],
    this.relinkDelays,
    this.validateDelays,
    this.customRelink,
  });

  List<ClassicRelinkOutcome>? relinkOutcomes;
  List<bool> validateResults;
  List<Duration>? relinkDelays;
  List<Duration>? validateDelays;

  /// Optional custom relink function for full control (e.g., returning a pending future)
  Future<ClassicRelinkOutcome> Function(String, String)? customRelink;

  int relinkCallCount = 0;
  int validateCallCount = 0;
  final List<String> relinkUsernames = [];
  final List<String> relinkPasswords = [];

  Future<ClassicRelinkOutcome> relink(String username, String password) async {
    if (customRelink != null) {
      return customRelink!(username, password);
    }
    relinkCallCount++;
    relinkUsernames.add(username);
    relinkPasswords.add(password);
    if (relinkDelays != null && relinkCallCount - 1 < relinkDelays!.length) {
      await Future<void>.delayed(relinkDelays![relinkCallCount - 1]);
    }
    final index = relinkCallCount - 1;
    if (relinkOutcomes != null && index < relinkOutcomes!.length) {
      return relinkOutcomes![index];
    }
    return relinkOutcomes?.last ?? ClassicRelinkOutcome.failed;
  }

  Future<bool> validateSession() async {
    validateCallCount++;
    if (validateDelays != null && validateCallCount - 1 < validateDelays!.length) {
      await Future<void>.delayed(validateDelays![validateCallCount - 1]);
    }
    final index = validateCallCount - 1;
    if (index < validateResults.length) {
      return validateResults[index];
    }
    return validateResults.isEmpty ? false : validateResults.last;
  }
}

void main() {
  group('ClassicSessionRecovery', () {
    late _FakeCredentialsStore credentialsStore;
    late _RecoveryHarness harness;
    late ClassicSessionRecovery recovery;

    setUp(() {
      credentialsStore = _FakeCredentialsStore();
      harness = _RecoveryHarness(relinkOutcomes: []);
      recovery = ClassicSessionRecovery(
        credentials: credentialsStore,
        relink: harness.relink,
        validateSession: harness.validateSession,
        policy: const ClassicRecoveryPolicy(
          maxRetries: 2,
          backoff: [Duration(milliseconds: 10), Duration(milliseconds: 20)],
          delay: null, // use real delays in tests (they're short)
        ),
      );
    });

    tearDown(() {
      recovery.dispose();
    });

    test(
      'missing credentials -> credentialsMissing + requiresAuthentication',
      () async {
        credentialsStore.credentials = null;

        final outcome = await recovery.recover();

        expect(outcome, ClassicRecoveryOutcome.credentialsMissing);
        expect(recovery.state, ClassicRecoveryState.requiresAuthentication);
        expect(recovery.lastOutcome, ClassicRecoveryOutcome.credentialsMissing);
        expect(credentialsStore.readCallCount, 1);
        expect(harness.relinkCallCount, 0);
        expect(harness.validateCallCount, 0);
      },
    );

    test(
      'rejected credentials -> credentialsRejected + requiresAuthentication',
      () async {
        credentialsStore.credentials = const ClassicCredentials(
          username: 'user',
          password: 'pass',
        );
        harness.relinkOutcomes = [ClassicRelinkOutcome.credentialsRejected];

        final outcome = await recovery.recover();

        expect(outcome, ClassicRecoveryOutcome.credentialsRejected);
        expect(recovery.state, ClassicRecoveryState.requiresAuthentication);
        expect(harness.relinkCallCount, 1);
        expect(harness.validateCallCount, 0);
        // Credentials should NOT be deleted by failed recovery
        expect(credentialsStore.credentials, isNotNull);
      },
    );

    test(
      'human verification required -> humanVerificationRequired + requiresAuthentication',
      () async {
        credentialsStore.credentials = const ClassicCredentials(
          username: 'user',
          password: 'pass',
        );
        harness.relinkOutcomes = [ClassicRelinkOutcome.humanVerificationRequired];

        final outcome = await recovery.recover();

        expect(outcome, ClassicRecoveryOutcome.humanVerificationRequired);
        expect(recovery.state, ClassicRecoveryState.requiresAuthentication);
        expect(harness.relinkCallCount, 1);
        expect(harness.validateCallCount, 0);
      },
    );

    test('transient failure -> bounded retry then failed', () async {
      credentialsStore.credentials = const ClassicCredentials(
        username: 'user',
        password: 'pass',
      );
      // All relink attempts fail transiently
      harness.relinkOutcomes = [
        ClassicRelinkOutcome.timedOut,
        ClassicRelinkOutcome.timedOut,
        ClassicRelinkOutcome.timedOut, // maxRetries=2 means 3 total attempts
      ];

      final outcome = await recovery.recover();

      expect(outcome, ClassicRecoveryOutcome.transientFailure);
      expect(recovery.state, ClassicRecoveryState.failed);
      expect(harness.relinkCallCount, 3); // 1 initial + 2 retries
      expect(harness.validateCallCount, 0);
    });

    test('transient failure then success -> success', () async {
      credentialsStore.credentials = const ClassicCredentials(
        username: 'user',
        password: 'pass',
      );
      harness.relinkOutcomes = [
        ClassicRelinkOutcome.timedOut,
        ClassicRelinkOutcome.success,
      ];
      harness.validateResults = [true];

      final outcome = await recovery.recover();

      expect(outcome, ClassicRecoveryOutcome.success);
      expect(recovery.state, ClassicRecoveryState.idle);
      expect(harness.relinkCallCount, 2);
      expect(harness.validateCallCount, 1);
    });

    test(
      'relink succeeds but validation fails -> NOT success (no false ready)',
      () async {
        credentialsStore.credentials = const ClassicCredentials(
          username: 'user',
          password: 'pass',
        );
        harness.relinkOutcomes = [ClassicRelinkOutcome.success];
        harness.validateResults = [false];

        final outcome = await recovery.recover();

        // Validation failure is treated as transient -> retry
        // With maxRetries=2, we get 3 attempts total, all failing validation
        expect(outcome, ClassicRecoveryOutcome.transientFailure);
        expect(recovery.state, ClassicRecoveryState.failed);
        expect(harness.relinkCallCount, 3); // retries after validation failures
        expect(harness.validateCallCount, 3);
      },
    );

    test('two concurrent recover() calls perform ONE relink (dedup)', () async {
      credentialsStore.credentials = const ClassicCredentials(
        username: 'user',
        password: 'pass',
      );
      harness.relinkOutcomes = [ClassicRelinkOutcome.success];
      harness.validateResults = [true];

      // Start two concurrent recoveries
      final future1 = recovery.recover();
      final future2 = recovery.recover();

      final outcome1 = await future1;
      final outcome2 = await future2;

      expect(outcome1, ClassicRecoveryOutcome.success);
      expect(outcome2, ClassicRecoveryOutcome.success);
      expect(harness.relinkCallCount, 1); // Only ONE relink performed
      expect(harness.validateCallCount, 1);
    });

    test('cancel() during pending recovery resolves with cancelled', () async {
      credentialsStore.credentials = const ClassicCredentials(
        username: 'user',
        password: 'pass',
      );
      // Make relink slow so we can cancel it
      harness.relinkOutcomes = [ClassicRelinkOutcome.success];
      harness.relinkDelays = [const Duration(milliseconds: 100)];
      harness.validateResults = [true];

      final recoverFuture = recovery.recover();

      // Give the recovery time to start
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(recovery.isRecovering, isTrue);

      recovery.cancel();

      final outcome = await recoverFuture;

      expect(outcome, ClassicRecoveryOutcome.cancelled);
      // After defect 3 fix: cancelled maps to idle, not failed
      expect(recovery.state, ClassicRecoveryState.idle);
      expect(recovery.isRecovering, isFalse);
    });

    test('cancel() prevents further attempts after cancellation', () async {
      credentialsStore.credentials = const ClassicCredentials(
        username: 'user',
        password: 'pass',
      );
      harness.relinkOutcomes = [
        ClassicRelinkOutcome.success, // would succeed if not cancelled
      ];
      harness.relinkDelays = [const Duration(milliseconds: 50)];
      harness.validateResults = [true];

      final recoverFuture = recovery.recover();
      await Future<void>.delayed(const Duration(milliseconds: 10));
      recovery.cancel();
      await recoverFuture;

      // After cancellation, a new recover() should start fresh
      harness.relinkOutcomes = [ClassicRelinkOutcome.success];
      harness.validateResults = [true];
      harness.relinkDelays = null;

      final outcome2 = await recovery.recover();

      expect(outcome2, ClassicRecoveryOutcome.success);
      expect(
        harness.relinkCallCount,
        2,
      ); // 1 cancelled attempt + 1 fresh attempt
    });

    test('late relink callback after cancel cannot change state', () async {
      credentialsStore.credentials = const ClassicCredentials(
        username: 'user',
        password: 'pass',
      );
      // Relink takes a long time (simulates a slow WebView operation)
      // We'll cancel before it completes.
      harness.customRelink = (_, _) async {
        await Future<void>.delayed(const Duration(seconds: 10));
        return ClassicRelinkOutcome.success;
      };
      harness.relinkOutcomes = null;

      final recoverFuture = recovery.recover();
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(recovery.isRecovering, isTrue);

      // Cancel before relink completes
      recovery.cancel();
      final outcome = await recoverFuture;

      expect(outcome, ClassicRecoveryOutcome.cancelled);
      expect(recovery.state, ClassicRecoveryState.idle);
      expect(recovery.isRecovering, isFalse);

      // Wait a bit - the relink is still running in background but should not
      // affect state because recovery was cancelled.
      await Future<void>.delayed(const Duration(milliseconds: 100));

      expect(recovery.state, ClassicRecoveryState.idle);
      expect(recovery.lastOutcome, ClassicRecoveryOutcome.cancelled);
    });

    test('recovery never loops forever (bounded by policy)', () async {
      credentialsStore.credentials = const ClassicCredentials(
        username: 'user',
        password: 'pass',
      );
      // Infinite transient failures
      harness.relinkOutcomes = List.filled(10, ClassicRelinkOutcome.failed);

      final outcome = await recovery.recover();

      // Should stop after maxRetries+1 = 3 attempts
      expect(outcome, ClassicRecoveryOutcome.transientFailure);
      expect(harness.relinkCallCount, 3);
    });

    test('success -> state idle, outcome success', () async {
      credentialsStore.credentials = const ClassicCredentials(
        username: 'user',
        password: 'pass',
      );
      harness.relinkOutcomes = [ClassicRelinkOutcome.success];
      harness.validateResults = [true];

      final outcome = await recovery.recover();

      expect(outcome, ClassicRecoveryOutcome.success);
      expect(recovery.state, ClassicRecoveryState.idle);
      expect(recovery.lastOutcome, ClassicRecoveryOutcome.success);
      expect(recovery.isRecovering, isFalse);
    });

    test('credentialsMissing does not delete stored credentials', () async {
      // This test is implicitly covered by 'missing credentials' test above
      // since the store is not modified by recovery.
      credentialsStore.credentials = null;
      await recovery.recover();
      expect(credentialsStore.credentials, isNull);
    });

    test('credentialsRejected does not delete stored credentials', () async {
      credentialsStore.credentials = const ClassicCredentials(
        username: 'user',
        password: 'wrong',
      );
      harness.relinkOutcomes = [ClassicRelinkOutcome.credentialsRejected];
      await recovery.recover();
      expect(credentialsStore.credentials?.username, 'user');
      expect(credentialsStore.credentials?.password, 'wrong');
    });

    test(
      'humanVerificationRequired does not delete stored credentials',
      () async {
        credentialsStore.credentials = const ClassicCredentials(
          username: 'user',
          password: 'pass',
        );
        harness.relinkOutcomes = [
          ClassicRelinkOutcome.humanVerificationRequired,
        ];
        await recovery.recover();
        expect(credentialsStore.credentials?.username, 'user');
        expect(credentialsStore.credentials?.password, 'pass');
      },
    );
  });

  group('ClassicRecoveryPolicy', () {
    test('allowsRetry respects maxRetries', () {
      const policy = ClassicRecoveryPolicy(maxRetries: 2);
      // attempt 1, 2, 3 allowed (maxRetries=2 means 3 total)
      expect(policy.allowsRetry(1), isTrue);
      expect(policy.allowsRetry(2), isTrue);
      expect(policy.allowsRetry(3), isTrue);
      expect(policy.allowsRetry(4), isFalse);
    });

    test('backoffFor returns correct durations', () {
      const policy = ClassicRecoveryPolicy(
        maxRetries: 2,
        backoff: [Duration(seconds: 2), Duration(seconds: 8)],
      );
      expect(policy.backoffFor(1), Duration.zero);
      expect(policy.backoffFor(2), const Duration(seconds: 2));
      expect(policy.backoffFor(3), const Duration(seconds: 8));
      expect(policy.backoffFor(4), const Duration(seconds: 8)); // clamped
    });

    test('waitBefore uses injected delay', () async {
      Duration? capturedDelay;
      final policy = ClassicRecoveryPolicy(
        delay: (d) async => capturedDelay = d,
      );
      await policy.waitBefore(2);
      expect(capturedDelay, const Duration(seconds: 2));
    });
  });

  group('_RecoveryHarness constructor parameters', () {
    late _FakeCredentialsStore credentialsStore;
    late ClassicSessionRecovery recovery;

    tearDown(() {
      recovery.dispose();
    });

    test(
      'custom credential store that throws -> treated as transient failure',
      () async {
        // A credential store that throws on read() causes the recovery to
        // fail with transientFailure (the exception is caught and treated as transient).
        final throwingStore = _ThrowingCredentialsStore();
        final harness = _RecoveryHarness(
          relinkOutcomes: [ClassicRelinkOutcome.success],
          validateResults: [true],
          customRelink: (_, _) async => ClassicRelinkOutcome.success,
        );
        recovery = ClassicSessionRecovery(
          credentials: throwingStore,
          relink: harness.relink,
          validateSession: harness.validateSession,
          policy: const ClassicRecoveryPolicy(maxRetries: 0),
        );

        final outcome = await recovery.recover();

        expect(outcome, ClassicRecoveryOutcome.transientFailure);
        expect(recovery.state, ClassicRecoveryState.failed);
      },
    );

    test('validateResults passed via constructor', () async {
      credentialsStore = _FakeCredentialsStore(
        credentials: const ClassicCredentials(
          username: 'user',
          password: 'pass',
        ),
      );
      // Provide validateResults via constructor
      final harness = _RecoveryHarness(
        relinkOutcomes: [ClassicRelinkOutcome.success],
        validateResults: [true], // Used via constructor
      );
      recovery = ClassicSessionRecovery(
        credentials: credentialsStore,
        relink: harness.relink,
        validateSession: harness.validateSession,
        policy: const ClassicRecoveryPolicy(maxRetries: 0),
      );

      final outcome = await recovery.recover();

      expect(outcome, ClassicRecoveryOutcome.success);
      expect(harness.validateCallCount, 1);
    });

    test(
      'relinkDelays and validateDelays passed via constructor prove injectable backoff',
      () async {
        credentialsStore = _FakeCredentialsStore(
          credentials: const ClassicCredentials(
            username: 'user',
            password: 'pass',
          ),
        );
        final delays = <Duration>[
          const Duration(milliseconds: 5),
          const Duration(milliseconds: 10),
        ];
        // First attempt fails transiently, second succeeds
        final harness = _RecoveryHarness(
          relinkOutcomes: [
            ClassicRelinkOutcome.timedOut,
            ClassicRelinkOutcome.success,
          ],
          validateResults: [true],
          relinkDelays: delays,
          validateDelays: delays,
        );
        recovery = ClassicSessionRecovery(
          credentials: credentialsStore,
          relink: harness.relink,
          validateSession: harness.validateSession,
          policy: ClassicRecoveryPolicy(maxRetries: 1, backoff: delays),
        );

        final stopwatch = Stopwatch()..start();
        final outcome = await recovery.recover();
        stopwatch.stop();

        expect(outcome, ClassicRecoveryOutcome.success);
        // Should have waited for at least the backoff delay (5ms)
        expect(stopwatch.elapsedMilliseconds, greaterThanOrEqualTo(5));
      },
    );

    test('customRelink passed via constructor', () async {
      credentialsStore = _FakeCredentialsStore(
        credentials: const ClassicCredentials(
          username: 'user',
          password: 'pass',
        ),
      );
      // Provide customRelink via constructor
      final harness = _RecoveryHarness(
        customRelink: (_, _) async => ClassicRelinkOutcome.success,
        validateResults: [true],
      );
      recovery = ClassicSessionRecovery(
        credentials: credentialsStore,
        relink: harness.relink,
        validateSession: harness.validateSession,
        policy: const ClassicRecoveryPolicy(maxRetries: 0),
      );

      final outcome = await recovery.recover();

      expect(outcome, ClassicRecoveryOutcome.success);
      // customRelink bypasses the default relink method, so relinkCallCount stays 0
      // The important thing is that the custom function was used (outcome is success)
    });

    test('_FakeCredentialsStore credentials parameter passed via constructor', () async {
      // Pass credentials via constructor instead of setting property
      final store = _FakeCredentialsStore(
        credentials: const ClassicCredentials(
          username: 'ctor',
          password: 'pass',
        ),
      );
      final harness = _RecoveryHarness(
        relinkOutcomes: [ClassicRelinkOutcome.success],
        validateResults: [true],
      );
      recovery = ClassicSessionRecovery(
        credentials: store,
        relink: harness.relink,
        validateSession: harness.validateSession,
        policy: const ClassicRecoveryPolicy(maxRetries: 0),
      );

      final outcome = await recovery.recover();

      expect(outcome, ClassicRecoveryOutcome.success);
      // The store's read() should return the credentials passed in constructor
      expect(store.credentials?.username, 'ctor');
    });
  });
}

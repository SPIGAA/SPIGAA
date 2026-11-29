// Sending a quiz is a privileged, user-confirmed action. These checks guard
// against accidentally wiring it to a list tile, background refresh, or any
// screen other than the attempt UI's explicit confirmation handler.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  Iterable<File> dartFiles(String directory) =>
      Directory(directory)
          .listSync(recursive: true)
          .whereType<File>()
          .where((file) => file.path.endsWith('.dart'));

  test('only the attempt screen may call the submission API', () {
    final allowed = {
      'lib/data/classic/classic_api.dart',
      'lib/features/courses/quiz_attempt_screen.dart',
    };
    for (final file in dartFiles('lib')) {
      final normalized = file.path.replaceAll(r'\', '/');
      if (allowed.contains(normalized)) continue;
      expect(
        file.readAsStringSync(),
        isNot(contains('submitQuiz(')),
        reason: '$normalized must not submit a quiz',
      );
    }
  });

  test('starting a counted attempt is confined to the attempt screen', () {
    final allowed = {
      'lib/data/classic/classic_api.dart',
      'lib/features/courses/quiz_attempt_screen.dart',
    };
    for (final file in dartFiles('lib')) {
      final normalized = file.path.replaceAll(r'\', '/');
      if (allowed.contains(normalized)) continue;
      expect(
        file.readAsStringSync(),
        isNot(contains('startQuizAttempt(')),
        reason: '$normalized must not start a counted attempt',
      );
    }
  });

  test('UI gates start and send behind explicit dialogs', () {
    final intro = File('lib/features/courses/quiz_intro_screen.dart')
        .readAsStringSync();
    expect(intro, contains('showDialog<bool>'));
    expect(intro, contains('quizDisclosureAccept'));

    final attempt = File('lib/features/courses/quiz_attempt_screen.dart')
        .readAsStringSync();
    expect(attempt, contains('showDialog<bool>'));
    expect(attempt, contains('quizConfirmSend'));
    expect(attempt, contains('quizAnswerRequired'));
  });
}

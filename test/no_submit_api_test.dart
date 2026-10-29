// Quiz answering remains intentionally unsupported. Task delivery is available
// only through the explicit task-submit flow in ClassicApi.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('classic data layer has no quiz-answer submission methods', () {
    final banned = RegExp(
      r'\b_?(?:submitQuiz|answerQuiz|responderQuestionario|enviarQuestionario)\w*\s*\(',
      caseSensitive: false,
    );

    final sources =
        Directory('lib/data/classic')
            .listSync()
            .whereType<File>()
            .where((f) => f.path.endsWith('.dart'))
            .toList()
          ..sort((a, b) => a.path.compareTo(b.path));
    expect(sources, isNotEmpty);

    for (final file in sources) {
      final match = banned.firstMatch(file.readAsStringSync());
      expect(
        match,
        isNull,
        reason:
            '${file.path} declares a submit-capable method: '
            '${match?.group(0)}',
      );
    }
  });
}

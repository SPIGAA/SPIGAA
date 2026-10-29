import 'package:flutter_test/flutter_test.dart';
import 'package:student_portal/data/classic/classic.dart';

import 'classic_fixtures.dart';

void main() {
  test('parses total, maximum, present days, and absence counts', () {
    final result = parseAbsences(parseDocument(fixture('frequency.html')));

    expect(result.totalAbsences, greaterThanOrEqualTo(0));
    expect(result.maxAbsences, greaterThan(0));
    expect(result.remainingAbsences, result.maxAbsences - result.totalAbsences);
    expect(
      result.absenceRatio,
      closeTo(result.totalAbsences / result.maxAbsences, 0.0001),
    );
    expect(
      result.list.every(
        (day) =>
            day.dateText.trim().isNotEmpty &&
            day.numOfAbsences >= 0 &&
            (day.date == null || day.dateText.trim().isNotEmpty),
      ),
      isTrue,
    );
  });

  test('ClassicApi navigates to the frequency submenu through JSF', () async {
    final source = FakeClassicSource()
      ..onPost(
        '/sigaa/ensino/turma/consultar_turma.jsf',
        fixture('frequency.html'),
      );
    final api = ClassicApi(source);

    final result = await api.absences(
      parseDocument(fixture('course_base.html')),
    );

    expect(result, isNotNull);
    expect(result!.totalAbsences, greaterThanOrEqualTo(0));
    expect(source.log, ['POST /sigaa/ensino/turma/consultar_turma.jsf']);
  });

  test('returns unavailable when a class has no frequency submenu', () async {
    final source = FakeClassicSource();
    final api = ClassicApi(source);
    final courseWithoutFrequency = parseDocument(
      fixture('course_base.html').replaceFirst(
        RegExp(
          r'<div class="opcao" onclick="[^\"]*frequencia.*?</div>\s*</div>',
          dotAll: true,
        ),
        '',
      ),
    );

    expect(await api.absences(courseWithoutFrequency), isNull);
    expect(source.log, isEmpty);
  });
}

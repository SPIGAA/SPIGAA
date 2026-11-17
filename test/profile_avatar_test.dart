// The profile avatar must show the classic-site photo (verFoto id+key) once
// linked, while keeping the letter child as the load/error fallback.

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:student_portal/features/profile/profile_screen.dart';
import 'package:student_portal/state/app_state.dart';

import 'localized_app.dart';

void main() {
  testWidgets('letter avatar when the classic site is not linked', (
    tester,
  ) async {
    final state = AppState()..classicPhotoUrl = null;

    await pumpLocalized(tester, ProfileScreen(state: state));

    final avatar = tester.widget<CircleAvatar>(find.byType(CircleAvatar));
    expect(avatar.foregroundImage, isNull);
    expect(find.text('?'), findsOneWidget);
  });

  testWidgets('linked profile puts the verFoto image over the letter', (
    tester,
  ) async {
    final state = AppState()
      ..classicPhotoUrl =
          'https://sigaa.ifsc.edu.br/sigaa/verFoto?idArquivo=1&key=fixture-placeholder';

    await pumpLocalized(tester, ProfileScreen(state: state));

    final avatar = tester.widget<CircleAvatar>(find.byType(CircleAvatar));
    final image = avatar.foregroundImage;
    expect(image, isA<NetworkImage>());
    expect((image as NetworkImage).url, contains('verFoto'));
    // The letter child remains, so a slow load or a stale capability token
    // degrades to the initial instead of an error.
    expect(find.text('?'), findsOneWidget);
  });
}

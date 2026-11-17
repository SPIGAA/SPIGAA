// The main screen's AppBar action must show the classic-site photo when
// linked, falling back to the person icon otherwise (shared UserAvatar).

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:student_portal/features/overview/overview_screen.dart';
import 'package:student_portal/models.dart';
import 'package:student_portal/state/app_state.dart';

import 'localized_app.dart';

void main() {
  testWidgets('greets the student by first name without the identity card', (
    tester,
  ) async {
    final state = AppState()
      ..userProfile = const UserProfile(
        username: 'student',
        name: 'Synthetic Example',
        surname: 'Student',
        email: 'student@example.invalid',
      );

    await pumpLocalized(
      tester,
      OverviewScreen(state: state),
      locale: const Locale('en'),
    );

    expect(find.text('Hello, Synthetic'), findsOneWidget);
    expect(find.text('Home'), findsNothing);
    expect(find.text('student@example.invalid'), findsNothing);
  });

  testWidgets('person icon when the classic site is not linked', (
    tester,
  ) async {
    final state = AppState();

    await pumpLocalized(tester, OverviewScreen(state: state));

    expect(find.byIcon(Icons.person), findsOneWidget);
    final avatar = tester.widget<CircleAvatar>(find.byType(CircleAvatar));
    expect(avatar.foregroundImage, isNull);
  });

  testWidgets('photo shows in the AppBar when linked', (tester) async {
    final state = AppState()
      ..classicPhotoUrl =
          'https://sigaa.ifsc.edu.br/sigaa/verFoto?idArquivo=1&key=fixture-placeholder';

    await pumpLocalized(tester, OverviewScreen(state: state));

    final avatar = tester.widget<CircleAvatar>(find.byType(CircleAvatar));
    final image = avatar.foregroundImage;
    expect(image, isA<NetworkImage>());
    expect((image as NetworkImage).url, contains('verFoto'));
    // The person icon remains as the child fallback under the photo.
    expect(find.byIcon(Icons.person), findsOneWidget);
  });
}

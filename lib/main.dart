import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'app/app.dart';
import 'data/tls_policy.dart';
import 'features/launcher/today_widget_background.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  // dart:io trusts only the platform CA store, which on frozen old Android
  // lacks GlobalSign Root R46 (the root every *.ifsc.edu.br host now uses);
  // install the pinned-root policy before any request (docs/authentication-and-api.md).
  installPinnedRootTlsPolicy();
  unawaited(initializeTodayWidgetBackgroundRefresh());
  runApp(const StudentPortalApp());
}

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'package:spigaa/app/app.dart';
import 'package:spigaa/data/tls_policy.dart';
import 'package:spigaa/integration/launcher/today_widget_sync.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  // dart:io trusts only the platform CA store, which on frozen old Android
  // lacks GlobalSign Root R46 (the root every *.ifsc.edu.br host now uses);
  // install the pinned-root policy before any request (docs/authentication-and-api.md).
  installPinnedRootTlsPolicy();
  unawaited(initializeTodayWidgetBackgroundRefresh());
  runApp(const StudentPortalApp());
}

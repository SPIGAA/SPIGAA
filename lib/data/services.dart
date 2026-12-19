/// Data layer: auth + API access against the SIGAA servers.
///
/// A barrel so `tool/` scripts and app code can keep importing a single
/// `services.dart`. The real code lives in the sibling files.
library;

export 'api_client.dart';
export 'auth_failures.dart';
export 'auth_service.dart';
export 'health/service_health.dart';
export 'logging.dart';
export 'session.dart';
export 'transport.dart';

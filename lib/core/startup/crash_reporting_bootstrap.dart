// dart format width=100
import 'package:sentry_flutter/sentry_flutter.dart';

import '../crash_reporting/crash_reporter.dart';
import '../crash_reporting/pii_scrubber.dart';
import '../crash_reporting/sentry_crash_reporter.dart';

/// [SentryFlutter.init], as a parameter so the start order can be tested.
typedef SentryInit =
    Future<void> Function(FlutterOptionsConfiguration configure, {AppRunner? appRunner});

/// Starts Sentry (when [dsn] is set), then the app.
///
/// The [CrashReporter] is installed inside the appRunner, BEFORE [startApp]: the runner is awaited
/// by `init`, so installing it after `init` returned left every startup failure (Firebase, push,
/// kiosk, session restore) going to the no-op reporter.
Future<void> startWithCrashReporting({
  required String dsn,
  required Future<void> Function() startApp,
  SentryInit init = SentryFlutter.init,
}) async {
  // No DSN — keep the default no-op CrashReporter; still start the app.
  if (dsn.isEmpty) {
    await startApp();
    return;
  }
  await init(
    (options) {
      options.dsn = dsn;
      // Only send traces in release mode to keep dev logs clean.
      options.tracesSampleRate = 0.2;
      // Attach stack traces to all captured messages.
      options.attachStacktrace = true;
      // No print breadcrumbs; tokens and emails stripped from everything that is sent.
      applySentryPrivacy(options);
    },
    // appRunner wraps the whole app so Sentry can catch Flutter framework
    // errors (FlutterError.onError) and async zone errors automatically.
    appRunner: () {
      CrashReporter.setInstance(const SentryCrashReporter());
      return startApp();
    },
  );
}

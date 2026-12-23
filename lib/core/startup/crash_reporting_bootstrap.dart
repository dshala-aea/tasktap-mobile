// dart format width=100
import 'package:flutter/foundation.dart';
import 'package:sentry_flutter/sentry_flutter.dart';

import '../crash_reporting/crash_reporter.dart';
import '../crash_reporting/pii_scrubber.dart';
import '../crash_reporting/sentry_crash_reporter.dart';
import '../diagnostics/app_log.dart';

/// [SentryFlutter.init], as a parameter so the start order can be tested.
typedef SentryInit =
    Future<void> Function(FlutterOptionsConfiguration configure, {AppRunner? appRunner});

/// Silences `debugPrint` in release builds, where it would otherwise reach logcat / the iOS log.
/// (The Sentry SDK used to swallow it there, but only with print breadcrumbs on.)
void silenceDebugPrintInRelease({bool isRelease = kReleaseMode}) {
  if (isRelease) debugPrint = (String? message, {int? wrapWidth}) {};
}

/// Starts Sentry (when [dsn] is set), then the app. A Sentry that fails to start never keeps the
/// app from starting.
///
/// The [CrashReporter] is installed inside the appRunner, BEFORE [startApp]: the runner is awaited
/// by `init`, so installing it after `init` returned left every startup failure (Firebase, push,
/// kiosk, session restore) going to the no-op reporter.
Future<void> startWithCrashReporting({
  required String dsn,
  required Future<void> Function() startApp,
  SentryInit init = SentryFlutter.init,
}) async {
  silenceDebugPrintInRelease();
  // No DSN — keep the default no-op CrashReporter; still start the app.
  if (dsn.isEmpty) {
    await startApp();
    return;
  }
  var started = false;
  try {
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
        started = true;
        CrashReporter.setInstance(const SentryCrashReporter());
        return startApp();
      },
    );
  } catch (e, st) {
    // The app's own startup error: leave it uncaught, and never call runApp a second time.
    if (started) rethrow;
    // On-device diagnostics only: there is no Sentry to tell.
    AppLog.error('crash-reporting', 'Sentry failed to start', e, st);
    await startApp();
  }
}

// dart format width=100
// ignore_for_file: invalid_use_of_internal_member
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sentry_flutter/sentry_flutter.dart';
import 'package:tasktap_mobile/core/crash_reporting/crash_reporter.dart';
import 'package:tasktap_mobile/core/notifications/push_reporting.dart';
import 'package:tasktap_mobile/core/startup/crash_reporting_bootstrap.dart';

class _CapturingTransport implements Transport {
  _CapturingTransport(this.options);

  final SentryOptions options;
  final List<String> sent = [];

  @override
  Future<SentryId?> send(SentryEnvelope envelope) async {
    final bytes = await envelope.envelopeStream(options).expand((b) => b).toList();
    sent.add(utf8.decode(bytes));
    return envelope.header.eventId;
  }
}

void main() {
  late CrashReporter previous;

  setUp(() {
    previous = CrashReporter.instance;
    resetPushReporting();
  });

  tearDown(() async {
    CrashReporter.setInstance(previous);
    await Sentry.close();
  });

  test('a failure during startup reaches Sentry, scrubbed', () async {
    late _CapturingTransport transport;

    // Stands in for SentryFlutter.init (needs native plugins): same callbacks, same order.
    Future<void> init(FlutterOptionsConfiguration configure, {AppRunner? appRunner}) async {
      final configured = SentryFlutterOptions();
      await configure(configured);
      await Sentry.init((options) {
        options.dsn = 'https://public@example.invalid/1';
        options.automatedTestMode = true;
        options.enablePrintBreadcrumbs = configured.enablePrintBreadcrumbs;
        options.beforeSend = configured.beforeSend;
        options.beforeBreadcrumb = configured.beforeBreadcrumb;
        transport = _CapturingTransport(options);
        options.transport = transport;
      });
      await appRunner!();
    }

    await startWithCrashReporting(
      dsn: 'https://public@example.invalid/1',
      init: init,
      // What initializePush does when Firebase cannot start.
      startApp: () async => reportPushFailure(
        PushStage.firebaseInit,
        StateError('no config for mario.rossi@example.com'),
      ),
    );
    // Reporting is fire-and-forget on the failure path.
    await Future<void>.delayed(const Duration(milliseconds: 200));

    final payload = transport.sent.join();
    expect(payload, contains('push/firebase-init'));
    expect(payload, contains('no config for [email]'));
    expect(payload, isNot(contains('mario.rossi')));
  });

  test('the app still starts, once, when Sentry fails to start', () async {
    var starts = 0;
    await startWithCrashReporting(
      dsn: 'bad',
      init: (configure, {appRunner}) async => throw ArgumentError('bad DSN'),
      startApp: () async => starts++,
    );
    expect(starts, 1);
    expect(CrashReporter.instance, same(previous));
  });

  test('an error from the app itself is not swallowed or started twice', () async {
    var starts = 0;
    await expectLater(
      startWithCrashReporting(
        dsn: 'https://public@example.invalid/1',
        init: (configure, {appRunner}) async => await appRunner!(),
        startApp: () async {
          starts++;
          throw StateError('boom');
        },
      ),
      throwsStateError,
    );
    expect(starts, 1);
  });

  test('debugPrint is silenced in release builds only', () {
    final original = debugPrint;
    addTearDown(() => debugPrint = original);

    silenceDebugPrintInRelease(isRelease: false);
    expect(debugPrint, same(original));
    silenceDebugPrintInRelease(isRelease: true);
    expect(debugPrint, isNot(same(original)));
  });

  test('without a DSN the app starts and Sentry is left alone', () async {
    var started = false;
    await startWithCrashReporting(
      dsn: '',
      init: (configure, {appRunner}) async => fail('init must not run'),
      startApp: () async => started = true,
    );
    expect(started, isTrue);
    expect(CrashReporter.instance, same(previous));
  });
}

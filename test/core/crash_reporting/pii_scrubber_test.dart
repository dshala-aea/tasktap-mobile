// dart format width=100
// ignore_for_file: invalid_use_of_internal_member
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:sentry_flutter/sentry_flutter.dart';
import 'package:tasktap_mobile/core/crash_reporting/pii_scrubber.dart';

// Made-up values, assembled at runtime so no secret scanner mistakes them for real ones.
final _fcm = '${'fakeInstance0'}:${'APA91'}${'bFakeRegistration_0123456789-abc'}';
final _jwt = ['eyJmYWtl', 'ZmFrZS1wYXlsb2Fk', 'ZmFrZS1zaWc'].join('.');
final _apns = 'ab12' * 16;
const _email = 'mario.rossi@example.com';
const _notification = 'Intervento urgente — Sig. Bianchi, via Roma 1';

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
  group('scrubPii', () {
    test('strips tokens in every shape the app handles', () {
      for (final secret in [_fcm, _jwt, _apns]) {
        expect(scrubPii('failed for $secret.'), isNot(contains(secret)));
      }
      const opaque = 'opaque-value-123456';
      for (final line in [
        'Authorization: Bearer $opaque',
        'refresh_token=$opaque',
        '{"deviceToken": "$opaque"}',
        'GET https://auth.example.com/cb?code=$opaque&state=x',
      ]) {
        expect(scrubPii(line), isNot(contains(opaque)), reason: line);
      }
    });

    test('strips emails, plain and URL-encoded', () {
      expect(scrubPii('no user $_email found'), 'no user [email] found');
      expect(scrubPii('/u?q=mario%40example.com'), isNot(contains('mario')));
    });

    test('strips notification text from the old print line and from SQL parameters', () {
      expect(scrubPii('FCM foreground: $_notification'), isNot(contains('Bianchi')));
      final sql =
          'SqliteException(19): constraint failed\n'
          '  Causing statement: INSERT INTO notifications VALUES (?, ?), '
          'parameters: 1, $_notification';
      expect(scrubPii(sql), allOf(contains('constraint failed'), isNot(contains('Bianchi'))));
    });

    test('leaves ordinary diagnostics readable', () {
      for (final line in [
        'push/permission: requestPermission → authorized',
        'push/fcm-token: token issued …abc123 (len-163)',
        'timbra sync refused, retired: status=409 code=- events=2',
        'Token: SocketException: connection refused',
        'FCM foreground message: 0:1700000000%abc',
      ]) {
        expect(scrubPii(line), line);
      }
    });
  });

  group('Sentry pipeline', () {
    late _CapturingTransport transport;

    setUp(() async {
      await Sentry.init((options) {
        options.dsn = 'https://public@example.invalid/1';
        options.tracesSampleRate = 1;
        options.automatedTestMode = true;
        applySentryPrivacy(options);
        transport = _CapturingTransport(options);
        options.transport = transport;
      });
    });

    tearDown(Sentry.close);

    void expectClean() {
      final payload = transport.sent.join();
      for (final secret in [_fcm, _jwt, _email, 'Bianchi']) {
        expect(payload, isNot(contains(secret)));
      }
    }

    test('print output never becomes a breadcrumb', () {
      expect(Sentry.currentHub.options.enablePrintBreadcrumbs, isFalse);
      expect(scrubBreadcrumb(Breadcrumb.console(message: _notification)), isNull);
    });

    test('events and their breadcrumbs are scrubbed', () async {
      await Sentry.addBreadcrumb(Breadcrumb.console(message: _notification));
      await Sentry.addBreadcrumb(
        Breadcrumb(
          message: 'registering $_fcm',
          data: {'title': _notification, 'nested': {'who': _email}},
        ),
      );
      await Sentry.captureException(
        Exception('rejected $_email with $_jwt'),
        withScope: (scope) async {
          await scope.setTag('who', _email);
          await scope.setContexts('request-info', {'auth': 'Bearer $_jwt', 'body': _notification});
        },
      );
      await Sentry.captureMessage('token $_fcm');

      expect(transport.sent, hasLength(2));
      expect(transport.sent.first, contains('registering [token]'));
      expectClean();
    });

    test('streamed spans (the default trace mode) are scrubbed', () async {
      await Sentry.startSpan('screen $_email', (_) async {
        await Sentry.startSpan(
          'lookup $_email',
          (span) async {},
          attributes: {
            'body': SentryAttribute.string(_notification),
            'url': SentryAttribute.string('https://api.example.com/x?token=$_fcm'),
            'who': SentryAttribute.stringArray([_email]),
          },
        );
      });
      // Spans are captured after `startSpan` returns; then flush the buffer.
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await Sentry.close();

      final payload = transport.sent.join();
      expect(payload, contains('lookup [email]'));
      expectClean();
    });

    test('transactions and their spans are scrubbed (static trace mode)', () async {
      Sentry.currentHub.options.traceLifecycle = SentryTraceLifecycle.static;
      // Static name: the SDK copies it into the envelope header, which no callback reaches.
      final transaction = Sentry.startTransaction('screen', 'ui.load');
      transaction.setData('token', _jwt);
      final child = transaction.startChild('db.query', description: 'lookup $_email');
      child.setData('body', _notification);
      child.setData('url', 'https://api.example.com/x?token=$_fcm');
      child.setTag('user', _email);
      await child.finish();
      await transaction.finish();

      expect(transport.sent, hasLength(1));
      expect(transport.sent.single, contains('lookup [email]'));
      expectClean();
    });
  });
}

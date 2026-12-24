// The billing actions follow the tenant's invoicing mode (`GET /api/fatturazione/modalita`),
// so the app never offers an action the server would refuse.

import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:tasktap_mobile/data/entitlements/entitlement_providers.dart';
import 'package:tasktap_mobile/data/entitlements/entitlement_repository.dart';
import 'package:tasktap_mobile/domain/auth/auth_user.dart';
import 'package:tasktap_mobile/features/admin/admin_api_client.dart';
import 'package:tasktap_mobile/features/admin/reports/admin_report_detail_screen.dart';
import 'package:tasktap_mobile/features/admin/reports/admin_report_list_screen.dart';
import 'package:tasktap_mobile/presentation/providers/auth_providers.dart';

const _xml = 'Scarica XML fattura';
const _mark = 'Segna come fatturato';
const _web = 'La fattura si crea dal web';

class _Api extends AdminApiClient {
  _Api(this.answer) : super(Dio());

  final Future<ModalitaFatturazione> Function() answer;
  int fatturaCalls = 0;
  bool refuseFattura = false;

  @override
  Future<ModalitaFatturazione> modalitaFatturazione() => answer();

  @override
  Future<void> fatturaReport(String reportId) async {
    fatturaCalls++;
    if (refuseFattura) throw StateError('409 usa_fatture_emesse');
  }
}

/// Answers the mode GET with a fixed status and body, so the client's parsing is exercised.
class _Adapter implements HttpClientAdapter {
  _Adapter(this.status, this.body);

  final int status;
  final String body;
  String? path;

  @override
  Future<ResponseBody> fetch(RequestOptions options, _, _) async {
    path = options.uri.path;
    return ResponseBody.fromString(
      body,
      status,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

Future<ModalitaFatturazione> Function() _answers(ModalitaFatturazione mode) =>
    () async => mode;

Future<ModalitaFatturazione> _offline() async => throw DioException.connectionError(
  requestOptions: RequestOptions(path: '/api/fatturazione/modalita'),
  reason: 'offline',
);

Future<ModalitaFatturazione> _status(int code) async {
  final options = RequestOptions(path: '/api/fatturazione/modalita');
  throw DioException.badResponse(
    statusCode: code,
    requestOptions: options,
    response: Response(requestOptions: options, statusCode: code),
  );
}

Future<_Api> _pump(
  WidgetTester tester,
  Future<ModalitaFatturazione> Function() answer, {
  required String stato,
}) async {
  final api = _Api(answer);
  await tester.pumpWidget(
    ProviderScope(
      retry: (_, _) => null,
      overrides: [
        adminApiClientProvider.overrideWithValue(api),
        authStateProvider.overrideWith(
          (ref) => Stream.value(
            AuthUser(
              id: 'u1',
              email: 'u1@example.invalid',
              accessToken: 'a',
              refreshToken: 'r',
              expiresAt: DateTime.utc(2030),
            ),
          ),
        ),
        cachedEntitlementProvider.overrideWith(
          (ref) async => Entitlement(
            features: const {'rapportini'},
            capabilities: const {'rapportini.report.write'},
            seatType: 'office',
            fetchedAt: DateTime.utc(2026, 11, 9),
          ),
        ),
        adminReportsProvider.overrideWith(
          (ref, filter) async => const ReportListRows([], fromMirror: false),
        ),
      ],
      child: MaterialApp(
        home: AdminReportDetailScreen(
          key: UniqueKey(),
          report: {'id': 'r1', 'title': 'Rapportino 1', 'stato': stato},
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return api;
}

Future<void> _close(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pumpAndSettle();
}

/// What the screen offers on a Controllato and then on a Fatturato rapportino.
Future<void> _expectOffers(
  WidgetTester tester,
  Future<ModalitaFatturazione> Function() answer, {
  required bool mark,
  required bool xml,
  bool web = false,
}) async {
  await _pump(tester, answer, stato: 'Controllato');
  expect(find.text(_mark), mark ? findsOneWidget : findsNothing);
  expect(find.text(_web), web ? findsOneWidget : findsNothing);
  await _close(tester);

  await _pump(tester, answer, stato: 'Fatturato');
  expect(find.text(_xml), xml ? findsOneWidget : findsNothing);
  expect(find.text(_web), web ? findsOneWidget : findsNothing);
  await _close(tester);
}

void _cache(Map<String, String> byUser) => SharedPreferences.setMockInitialValues({
  for (final e in byUser.entries) 'fatturazione_modalita_${e.key}': e.value,
});

Future<String?> _cached() async =>
    (await SharedPreferences.getInstance()).getString('fatturazione_modalita_u1');

void main() {
  setUpAll(() async => initializeDateFormatting('it'));
  setUp(() => _cache({}));

  group('by mode', () {
    testWidgets('Precedente keeps both actions', (tester) async {
      await _expectOffers(
        tester,
        _answers(ModalitaFatturazione.precedente),
        mark: true,
        xml: true,
      );
    });

    testWidgets('TaskTap hides both and points to the web', (tester) async {
      await _expectOffers(
        tester,
        _answers(ModalitaFatturazione.taskTap),
        mark: false,
        xml: false,
        web: true,
      );
      expect(await _cached(), 'TaskTap');
    });

    for (final mode in [ModalitaFatturazione.erp, ModalitaFatturazione.senzaModulo]) {
      testWidgets('${mode.name} hides only the XML', (tester) async {
        await _expectOffers(tester, _answers(mode), mark: true, xml: false);
      });
    }

    testWidgets('Erp: marking as invoiced still works and offers no XML afterwards', (tester) async {
      final api = await _pump(tester, _answers(ModalitaFatturazione.erp), stato: 'Controllato');
      await tester.ensureVisible(find.text(_mark));
      await tester.tap(find.text(_mark));
      await tester.pumpAndSettle();

      expect(api.fatturaCalls, 1);
      expect(find.text(_mark), findsNothing);
      expect(find.text(_xml), findsNothing);
      await _close(tester);
    });
  });

  testWidgets('a refused action reads the mode again', (tester) async {
    var mode = ModalitaFatturazione.precedente;
    final api = await _pump(tester, () async => mode, stato: 'Controllato');
    api.refuseFattura = true;
    mode = ModalitaFatturazione.taskTap;

    await tester.ensureVisible(find.text(_mark));
    await tester.tap(find.text(_mark));
    await tester.pumpAndSettle();

    expect(find.text(_mark), findsNothing);
    expect(find.text(_web), findsOneWidget);
    await tester.pump(const Duration(seconds: 10)); // the error toast's timer
    await _close(tester);
  });

  group('when the mode cannot be read', () {
    testWidgets('404 means Precedente, and replaces a cached mode', (tester) async {
      _cache({'u1': 'TaskTap'});
      await _expectOffers(tester, () => _status(404), mark: true, xml: true);
      expect(await _cached(), 'Precedente');
    });

    for (final (name, answer) in [
      ('offline', _offline),
      ('a server error', () => _status(500)),
    ]) {
      testWidgets('$name keeps the cached mode', (tester) async {
        _cache({'u1': 'TaskTap'});
        await _expectOffers(tester, answer, mark: false, xml: false, web: true);
        expect(await _cached(), 'TaskTap');
      });

      testWidgets('$name with nothing cached is Precedente', (tester) async {
        await _expectOffers(tester, answer, mark: true, xml: true);
        expect(await _cached(), isNull);
      });
    }

    testWidgets('a cached mode applies while the request is still in flight', (tester) async {
      _cache({'u1': 'TaskTap'});
      final pending = Completer<ModalitaFatturazione>();
      await _expectOffers(tester, () => pending.future, mark: false, xml: false, web: true);
    });

    testWidgets('a mode cached for another user is ignored', (tester) async {
      _cache({'someone-else': 'TaskTap'});
      await _expectOffers(tester, _offline, mark: true, xml: true);
    });
  });

  group('AdminApiClient.modalitaFatturazione', () {
    test('reads the mode from the endpoint', () async {
      final adapter = _Adapter(200, '{"modalita":"SenzaModulo"}');
      final client = AdminApiClient(Dio()..httpClientAdapter = adapter);

      expect(await client.modalitaFatturazione(), ModalitaFatturazione.senzaModulo);
      expect(adapter.path, '/api/fatturazione/modalita');
    });

    test('an unknown value is a failure, not a mode', () async {
      final client = AdminApiClient(
        Dio()..httpClientAdapter = _Adapter(200, '{"modalita":"Nuova"}'),
      );

      await expectLater(client.modalitaFatturazione(), throwsFormatException);
    });
  });
}

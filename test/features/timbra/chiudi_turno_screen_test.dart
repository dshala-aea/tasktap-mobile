// test/features/timbra/chiudi_turno_screen_test.dart
//
// Widget tests for ChiudiTurnoScreen — the end-of-session flow relocated off
// `_ActiveSessionBody`'s old in-place "Note di chiusura" bottom sheet + immediate `onEnd` call.
// These exercise the exact GPS-purpose/offline-fallback/error-humanising behaviour
// cantiere_timbra_screen_test.dart used to cover on `_handleEndCantiere` before it moved here —
// see chiudi_turno_screen.dart's own header comment on why this is a relocation, not a rewrite.

import 'dart:io' show sleep;

import 'package:dio/dio.dart';
import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tasktap_mobile/core/location/location_service.dart';
import 'package:tasktap_mobile/core/time/business_time.dart';
import 'package:tasktap_mobile/data/local/app_database.dart';
import 'package:tasktap_mobile/data/sync/sync_service.dart';
import 'package:tasktap_mobile/data/timbratura/cantiere_timbra_sync_service.dart';
import 'package:tasktap_mobile/data/timbratura/cantiere_worklog_api_client.dart';
import 'package:tasktap_mobile/data/timbratura/gps_enabled_flag.dart';
import 'package:tasktap_mobile/features/timbra/cantiere_timbra_screen.dart'
    show cantiereNetworkErrorMessage;
import 'package:tasktap_mobile/features/timbra/chiudi_turno_screen.dart';

// ── Fakes ─────────────────────────────────────────────────────────────────────

class _FakeLocationService extends ILocationService {
  @override
  Future<GpsCoords?> getCurrentPosition() async => (lat: 45.4654, lng: 9.1859, accuracy: 10.0);
}

class _FakeApiClient extends CantiereWorklogApiClient {
  _FakeApiClient({this.endShouldThrow = false, this.endErrorStatusCode})
    : super(Dio(), currentUserId: () async => 'me');

  final bool endShouldThrow;

  /// When set, the thrown DioException carries a response with this status code instead of being
  /// a bare connection error — exercises the "server answered, don't fall back to the queue" path.
  final int? endErrorStatusCode;

  final List<EndCantiereRequest?> endRequests = [];
  final List<List<CantiereMobileSessionDto>> upsertCalls = [];

  // Overridden so ChiudiTurnoScreen's own `activeCantiereLogProvider.notifier` read (to call
  // `clearActive()` on a successful end) doesn't fall through to the real base implementation's
  // network call — with no baseUrl configured that hangs for a very long default timeout instead
  // of failing fast, which is what made this fake necessary in the original
  // cantiere_timbra_screen_test.dart's own `_FakeApiClient` too.
  /// The visit being closed is open on the server, as long as the server can be reached.
  @override
  Future<List<CantiereWorkLogDto>> getActive() async {
    if (endShouldThrow && endErrorStatusCode == null) {
      throw DioException(
        requestOptions: RequestOptions(path: '/api/cantiereworklog'),
        type: DioExceptionType.connectionError,
      );
    }
    return [
      CantiereWorkLogDto(
        id: 'open',
        userId: 'me',
        cantiereId: 'cant-1',
        customerId: 'cust-1',
        workDate: DateTime.utc(2020),
        startTime: '08:00:00',
      ),
    ];
  }

  @override
  Future<int?> endCantiere([EndCantiereRequest? request]) async {
    if (endShouldThrow) {
      throw DioException(
        requestOptions: RequestOptions(path: '/api/cantiereworklog/end'),
        type: endErrorStatusCode == null
            ? DioExceptionType.connectionError
            : DioExceptionType.badResponse,
        response: endErrorStatusCode == null
            ? null
            : Response(
                requestOptions: RequestOptions(path: '/api/cantiereworklog/end'),
                statusCode: endErrorStatusCode,
              ),
      );
    }
    endRequests.add(request);
    return null;
  }

  @override
  Future<List<CantiereMobileSessionResult>> upsertSessions(
    List<CantiereMobileSessionDto> sessions,
  ) async {
    upsertCalls.add(List.of(sessions));
    if (endShouldThrow) {
      throw DioException(
        requestOptions: RequestOptions(path: '/api/cantiereworklog/mobile/sessions'),
        type: DioExceptionType.connectionError,
      );
    }
    return sessions
        .map(
          (s) => CantiereMobileSessionResult(
            clientId: s.clientId,
            cantiereWorkLogId: 'wl-${s.clientId}',
            startTime: s.startTime,
            endTime: s.endTime,
            isActive: s.endTime == null,
          ),
        )
        .toList();
  }
}

class _SlowLocationService extends ILocationService {
  late DateTime answeredAt;

  @override
  Future<GpsCoords?> getCurrentPosition() async {
    sleep(const Duration(milliseconds: 1100));
    answeredAt = DateTime.now().toUtc();
    return (lat: 45.4654, lng: 9.1859, accuracy: 10.0);
  }
}

// ── Helpers ───────────────────────────────────────────────────────────────────

AppDatabase _makeDb() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  return AppDatabase(NativeDatabase.memory());
}

/// An instant inside today's business day that is never after now: [ago] ago, or the day's own
/// start when [ago] reaches back past it. Anchoring to `now - ago` alone put the seed in the
/// PREVIOUS business day during the first [ago] of the day, so the sync service's today-window
/// query saw no opening event and the queued 'uscita' had nothing to close. Anchoring to the
/// day's start alone would seed a future instant during the day's first hours, so the interval's
/// end would precede its start.
DateTime _earlierToday(Duration ago) {
  final bt = BusinessTime.fallback();
  final start = bt.utcRangeForBusinessDate(bt.businessToday()).$1;
  final candidate = DateTime.now().toUtc().subtract(ago);
  return candidate.isAfter(start) ? candidate : start;
}

/// Pumps a placeholder "Home" screen with a button that pushes ChiudiTurnoScreen, matching how
/// `_ActiveSessionBody` really reaches it (`Navigator.push`, not a named route — see that
/// button's own doc comment). Lets a successful end's `Navigator.pop()` land somewhere real,
/// instead of popping a test harness's only route.
Widget _buildHarness({
  required AppDatabase db,
  required _FakeApiClient apiClient,
  ILocationService? locationService,
  String cantiereId = 'cant-1',
  String? ticketId,
  DateTime? startTime,
  bool gpsEnabled = true,
}) {
  return ProviderScope(retry: (_, _) => null, 
    overrides: [
      appDatabaseProvider.overrideWithValue(db),
      cantiereWorklogApiClientProvider.overrideWithValue(apiClient),
      locationServiceProvider.overrideWithValue(locationService ?? _FakeLocationService()),
      gpsEnabledReaderProvider.overrideWithValue(() async => gpsEnabled),
    ],
    child: MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: ElevatedButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (_) => ChiudiTurnoScreen(
                    cantiereId: cantiereId,
                    ticketId: ticketId,
                    startTime: startTime ?? DateTime.now().toUtc().subtract(const Duration(hours: 1)),
                  ),
                ),
              ),
              child: const Text('apri'),
            ),
          ),
        ),
      ),
    ),
  );
}

Future<void> _openChiudiTurno(WidgetTester tester) async {
  await tester.tap(find.text('apri'));
  await tester.pumpAndSettle();
}

Future<void> _teardown(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  });

  late AppDatabase db;
  setUp(() => db = _makeDb());
  tearDown(() async => db.close());

  Future<void> seedCantiere(AppDatabase db) => db
      .into(db.cantieri)
      .insert(
        CantieriCompanion.insert(
          id: 'cant-1',
          tenantId: 'tenant-1',
          createdAt: DateTime.utc(2026, 1, 1),
          name: 'Cantiere Via Roma',
        ),
      );

  testWidgets('renders the session summary and both closing fields', (tester) async {
    await seedCantiere(db);
    final api = _FakeApiClient();
    await tester.pumpWidget(_buildHarness(db: db, apiClient: api));
    await _openChiudiTurno(tester);

    expect(find.text('Timbra uscita'), findsOneWidget);
    expect(find.text('Cantiere Via Roma'), findsOneWidget);
    // AppFieldLabel uppercases its text (see app_text_field.dart) — the field labels render as
    // "LAVORO SVOLTO" / "NOTE DI SICUREZZA", not title case.
    expect(find.text('LAVORO SVOLTO'), findsOneWidget);
    expect(find.text('NOTE DI SICUREZZA'), findsOneWidget);
    expect(find.text('Conferma uscita'), findsOneWidget);
    expect(find.text('Esci senza aggiungere note'), findsOneWidget);

    await _teardown(tester);
  });

  testWidgets('the notes stop at the length the server can store', (tester) async {
    await seedCantiere(db);
    await tester.pumpWidget(_buildHarness(db: db, apiClient: _FakeApiClient()));
    await _openChiudiTurno(tester);
    final limits = tester.widgetList<TextField>(find.byType(TextField)).map((f) => f.maxLength);
    expect(limits, [2000, 1000]);
    await _teardown(tester);
  });

  testWidgets('shows the passive departure GPS indicator', (tester) async {
    await seedCantiere(db);
    final api = _FakeApiClient();
    await tester.pumpWidget(_buildHarness(db: db, apiClient: api));
    await _openChiudiTurno(tester);

    expect(find.text('Posizione rilevata automaticamente'), findsOneWidget);

    await _teardown(tester);
  });

  testWidgets('Conferma uscita sends the typed notes and pops back on success', (tester) async {
    await seedCantiere(db);
    final api = _FakeApiClient();
    await tester.pumpWidget(_buildHarness(db: db, apiClient: api));
    await _openChiudiTurno(tester);

    // Two AppTextField.multiline in order — Lavoro svolto, then Note di sicurezza (the label sits
    // above each field as its own Text, not inside the TextFormField's decoration — see
    // app_text_field.dart's own doc comment — so these are found by position, not by label text).
    final fields = find.byType(TextFormField);
    await tester.enterText(fields.at(0), 'Sostituito filtro');
    await tester.enterText(fields.at(1), 'Nessuna anomalia');

    await tester.tap(find.text('Conferma uscita'));
    await tester.pumpAndSettle();

    expect(api.endRequests, hasLength(1));
    expect(api.endRequests.single?.description, 'Sostituito filtro');
    expect(api.endRequests.single?.safetyNotes, 'Nessuna anomalia');
    expect(api.endRequests.single?.departureLatitude, 45.4654);

    // Popped back to the harness's own "apri" button.
    expect(find.text('apri'), findsOneWidget);
    expect(find.text('Uscita cantiere registrata con successo.'), findsOneWidget);

    await _teardown(tester);
  });

  testWidgets(
    '"Esci senza aggiungere note" discards whatever is typed and still ends the session',
    (tester) async {
      await seedCantiere(db);
      final api = _FakeApiClient();
      await tester.pumpWidget(_buildHarness(db: db, apiClient: api));
      await _openChiudiTurno(tester);

      await tester.enterText(
        find.byType(TextFormField).first,
        'testo che non deve essere inviato',
      );

      await tester.tap(find.text('Esci senza aggiungere note'));
      await tester.pumpAndSettle();

      expect(api.endRequests, hasLength(1));
      expect(api.endRequests.single?.description, isNull);
      expect(api.endRequests.single?.safetyNotes, isNull);
      expect(find.text('apri'), findsOneWidget);

      await _teardown(tester);
    },
  );

  testWidgets(
    'connection error queues the end event locally and still pops, with a warning toast',
    (tester) async {
      await seedCantiere(db);
      // A real "uscita" queued offline always closes a real open "ingresso" already in the local
      // queue (this screen is only ever reached from an active session) — without one,
      // assembleCantiereIntervals() has nothing to close and CantiereTimbraSyncService's own
      // syncNow() has no interval to upsert at all, which isn't the scenario this test means to
      // cover.
      await db
          .into(db.cantierePunches)
          .insert(
            CantierePunchesCompanion.insert(
              id: 'e-ingresso',
              eventTime: _earlierToday(const Duration(hours: 1)),
              eventType: 'ingresso',
              cantiereId: const Value('cant-1'),
              // assembleCantiereIntervals() drops an interval with no customerId carried from its
              // opening event (see that function's own closeOpen() null-guard) — without this the
              // sync push silently has nothing to send.
              customerId: const Value('cust-1'),
            ),
          );
      final api = _FakeApiClient(endShouldThrow: true);
      await tester.pumpWidget(_buildHarness(db: db, apiClient: api));
      await _openChiudiTurno(tester);

      await tester.tap(find.text('Conferma uscita'));
      await tester.pumpAndSettle();
      // The queued event's own background sync is fire-and-forget (`unawaited(...syncNow())` —
      // see chiudi_turno_screen.dart) and goes through Drift's real async isolate round-trip, which
      // `pumpAndSettle()` alone doesn't reliably wait out — same race
      // cantiere_timbra_screen_test.dart's own offline check-in test documents. A couple of fixed
      // pumps drain it.
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 300));

      expect(
        find.text('Uscita registrata offline: verrà inviata al ritorno della connessione.'),
        findsOneWidget,
      );
      expect(find.text('apri'), findsOneWidget);

      final events = await (db.select(db.cantierePunches)).get();
      expect(events.where((e) => e.eventType == 'uscita' && e.isPendingSync), hasLength(1));
      expect(api.upsertCalls, isNotEmpty);

      await _teardown(tester);
    },
  );

  testWidgets(
    'a server-answered error (not a reachability failure) surfaces inline instead of queueing',
    (tester) async {
      await seedCantiere(db);
      final api = _FakeApiClient(endShouldThrow: true, endErrorStatusCode: 403);
      await tester.pumpWidget(_buildHarness(db: db, apiClient: api));
      await _openChiudiTurno(tester);

      await tester.tap(find.text('Conferma uscita'));
      await tester.pumpAndSettle();

      expect(
        find.text(
          cantiereNetworkErrorMessage(
            DioException(
              requestOptions: RequestOptions(),
              response: Response(requestOptions: RequestOptions(), statusCode: 403),
            ),
            closing: true,
          ),
        ),
        findsOneWidget,
      );
      // Stayed on screen — a 403 is a real answer, not a reachability failure to queue past.
      expect(find.text('apri'), findsNothing);
      expect(find.text('Conferma uscita'), findsOneWidget);

      final events = await (db.select(db.cantierePunches)).get();
      expect(events, isEmpty);

      await _teardown(tester);
    },
  );

  testWidgets('a visit the server does not have: the stop is kept, and the screen says so', (
    tester,
  ) async {
    await seedCantiere(db);
    final api = _FakeApiClient(endShouldThrow: true, endErrorStatusCode: 404);
    await tester.pumpWidget(_buildHarness(db: db, apiClient: api));
    await _openChiudiTurno(tester);

    await tester.tap(find.text('Conferma uscita'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.textContaining(siteVisitUnknownMessage), findsOneWidget);
    final stop = (await db.select(db.cantierePunches).get()).single;
    expect(stop.isPendingSync, isTrue);
    expect(stop.syncError, siteVisitUnknownMessage);

    await _teardown(tester);
  });

  testWidgets('a tenant with GPS off gets no departure position, whichever route is used', (
    tester,
  ) async {
    await seedCantiere(db);
    await db
        .into(db.cantierePunches)
        .insert(
          CantierePunchesCompanion.insert(
            id: 'v1',
            eventTime: _earlierToday(const Duration(hours: 1)),
            eventType: 'ingresso',
            cantiereId: const Value('cant-1'),
            customerId: const Value('cust-1'),
            isPendingSync: const Value(false),
          ),
        );
    final api = _FakeApiClient();
    await tester.pumpWidget(_buildHarness(db: db, apiClient: api, gpsEnabled: false));
    await _openChiudiTurno(tester);

    await tester.tap(find.text('Conferma uscita'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));

    final sent = api.upsertCalls.single.single;
    expect(sent.clientId, 'v1');
    expect(sent.endTime, isNotNull);
    expect(sent.departureLatitude, isNull);
    expect(api.endRequests, isEmpty);
    await _teardown(tester);
  });

  for (final offline in [false, true]) {
    testWidgets('clock-out records the tap time, not the time GPS answered (offline: $offline)', (
      tester,
    ) async {
      await seedCantiere(db);
      final api = _FakeApiClient(endShouldThrow: offline);
      final gps = _SlowLocationService();
      await tester.pumpWidget(_buildHarness(db: db, apiClient: api, locationService: gps));
      await _openChiudiTurno(tester);

      await tester.tap(find.text('Conferma uscita'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 300));

      final recorded = offline
          ? (await db.select(db.cantierePunches).get()).single.eventTime.toUtc()
          : api.endRequests.single!.deviceUtc!;
      expect(gps.answeredAt.difference(recorded).inMilliseconds, greaterThanOrEqualTo(1000));

      await _teardown(tester);
    });
  }
}

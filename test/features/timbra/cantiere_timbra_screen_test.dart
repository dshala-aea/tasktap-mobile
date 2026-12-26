// test/features/timbra/cantiere_timbra_screen_test.dart
//
// Widget tests for CantiereTimbraScreen.
//
// CRITICAL: every test that pumps a screen watching a Drift stream MUST end
// with:
//   await tester.pumpWidget(const SizedBox.shrink());
//   await tester.pumpAndSettle();
// to avoid "A Timer is still pending" hangs from Drift's StreamQueryStore.

import 'dart:async';
import 'dart:io' show sleep;

import 'package:dio/dio.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/drift.dart' as drift show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:tasktap_mobile/core/location/location_service.dart';
import 'package:tasktap_mobile/core/time/business_time.dart';
import 'package:tasktap_mobile/core/time/business_time_providers.dart';
import 'package:tasktap_mobile/core/widgets/app_button.dart';
import 'package:tasktap_mobile/data/local/app_database.dart';
import 'package:tasktap_mobile/data/sync/connectivity_provider.dart';
import 'package:tasktap_mobile/data/sync/sync_service.dart';
import 'package:tasktap_mobile/data/timbratura/cantiere_session_repository.dart';
import 'package:tasktap_mobile/data/timbratura/cantiere_worklog_api_client.dart';
import 'package:tasktap_mobile/domain/auth/auth_user.dart';
import 'package:tasktap_mobile/features/cantiere/cantiere_providers.dart';
import 'package:tasktap_mobile/features/timbra/cantiere_timbra_screen.dart';
import 'package:tasktap_mobile/presentation/providers/auth_providers.dart';

import '../../support/server_time_label.dart';

// ── Fakes ─────────────────────────────────────────────────────────────────────

/// Fake LocationService that always returns a fixed coord.
class _FakeLocationService extends ILocationService {
  @override
  Future<GpsCoords?> getCurrentPosition() async =>
      (lat: 45.4654, lng: 9.1859, accuracy: 10.0);
}

/// GPS that takes over a second to answer, and notes when it did. `sleep` blocks the real clock,
/// which `tester.pump` does not move.
class _SlowLocationService extends ILocationService {
  late DateTime answeredAt;

  @override
  Future<GpsCoords?> getCurrentPosition() async {
    sleep(const Duration(milliseconds: 1100));
    answeredAt = DateTime.now().toUtc();
    return (lat: 45.4654, lng: 9.1859, accuracy: 10.0);
  }
}

/// The permission dialog is left unanswered.
class _SilentLocationService extends ILocationService {
  @override
  Future<GpsCoords?> getCurrentPosition() => Completer<GpsCoords?>().future;
}

/// Fake CantiereWorklogApiClient — no network calls.
class _FakeApiClient extends CantiereWorklogApiClient {
  _FakeApiClient({
    this.activeLog,
    this.startShouldThrow = false,
    this.assegnazioni = const [],
    this.assegnazioniShouldThrow = false,
  }) : super(Dio());

  final CantiereWorkLogDto? activeLog;
  final bool startShouldThrow;

  /// Crew assignments getAssegnazioni() answers with. Empty by default — matches "no assignment
  /// row for me" for every pre-existing test in this file, which never overrides this and so keeps
  /// getting today's single-button flow unchanged (isLeadForCantiereProvider reads "not lead").
  final List<CantiereCrewAssignmentDto> assegnazioni;
  final bool assegnazioniShouldThrow;

  /// How many times the crew endpoint was hit. The offline test asserts 0: the provider answers
  /// from the Drift mirror there.
  int getAssegnazioniCalls = 0;

  /// Captures the [StartCantiereRequest] passed to startCantiere.
  final List<StartCantiereRequest> startedRequests = [];

  /// Captures batch-upsert calls the offline-fallback path makes.
  final List<List<CantiereMobileSessionDto>> upsertCalls = [];

  /// Captures the [BatchStartCantiereRequest]s passed to batchStart.
  final List<BatchStartCantiereRequest> batchStartRequests = [];

  /// Overrides the default all-success response for a given batchStart call.
  BatchStartResponse Function(BatchStartCantiereRequest)?
  batchStartResponseBuilder;

  bool endCalled = false;

  @override
  Future<List<CantiereCrewAssignmentDto>> getAssegnazioni(
    String cantiereId,
  ) async {
    getAssegnazioniCalls++;
    if (assegnazioniShouldThrow) {
      throw DioException(
        requestOptions: RequestOptions(
          path: '/api/cantieri/$cantiereId/assegnazioni',
        ),
        type: DioExceptionType.connectionError,
      );
    }
    return assegnazioni;
  }

  @override
  Future<BatchStartResponse> batchStart(
    BatchStartCantiereRequest request,
  ) async {
    batchStartRequests.add(request);
    if (batchStartResponseBuilder != null) {
      return batchStartResponseBuilder!(request);
    }
    return BatchStartResponse(
      results: request.userIds
          .map(
            (id) => BatchStartResult(
              userId: id,
              success: true,
              workLogId: 'wl-$id',
            ),
          )
          .toList(),
    );
  }

  @override
  Future<List<CantiereWorkLogDto>> getActive() async =>
      activeLog != null ? [activeLog!] : [];

  /// Holds a start until completed.
  Completer<void>? startGate;

  /// Refuses the start with this status and the `NotAssigned` body.
  int? startRefusal;

  @override
  Future<int?> startCantiere(StartCantiereRequest request) async {
    await startGate?.future;
    if (startRefusal case final status?) {
      final options = RequestOptions(path: '/api/cantiereworklog/start');
      throw DioException(
        requestOptions: options,
        type: DioExceptionType.badResponse,
        response: Response<Object?>(
          requestOptions: options,
          statusCode: status,
          data: {'error': 'NotAssigned'},
        ),
      );
    }
    if (startShouldThrow) {
      throw DioException(
        requestOptions: RequestOptions(path: '/api/cantiereworklog/start'),
        type: DioExceptionType.connectionError,
      );
    }
    startedRequests.add(request);
    return null;
  }

  // The offline-fallback/error-handling behaviour of the end-of-session call itself moved to
  // ChiudiTurnoScreen (see chiudi_turno_screen_test.dart) — this fake only needs to prove
  // CantiereTimbraScreen's own "Timbra uscita cantiere" button never calls it directly anymore
  // (see the 'active session' group's own navigation test below), so there's no throw branch here
  // to exercise from this file.
  @override
  Future<EndCantiereResult> endCantiere([EndCantiereRequest? request]) async {
    endCalled = true;
    return const EndCantiereResult();
  }

  @override
  Future<List<CantiereMobileSessionResult>> upsertSessions(
    List<CantiereMobileSessionDto> sessions,
  ) async {
    upsertCalls.add(List.of(sessions));
    return sessions
        .map(
          (s) => CantiereMobileSessionResult(
            clientId: s.clientId,
            cantiereWorkLogId: 'wl-${s.clientId}',
            startTime: serverTimeLabel(s.startTime),
            endTime: s.endTime == null ? null : serverTimeLabel(s.endTime!),
            isActive: s.endTime == null,
          ),
        )
        .toList();
  }
}

/// Override notifier that extends the real notifier type and uses a fake client.
class _FakeActiveNotifier extends ActiveCantiereLogNotifier {
  _FakeActiveNotifier(this._fakeLog);
  final CantiereWorkLogDto? _fakeLog;

  @override
  Future<CantiereWorkLogDto?> build() async => _fakeLog;

  @override
  Future<void> refresh() async {
    state = AsyncData(_fakeLog);
  }
}

// ── Helpers ───────────────────────────────────────────────────────────────────

AppDatabase _makeDb() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  return AppDatabase(NativeDatabase.memory());
}

/// Test AuthUser for lead-branching tests — id matches the fake assignments' own `userId: 'me'`
/// rows so isLeadForCantiereProvider can resolve "am I the lead" against them.
final _testUser = AuthUser(
  id: 'me',
  email: 'tecnico@example.com',
  accessToken: 'tok',
  refreshToken: 'ref',
  expiresAt: DateTime.utc(2030, 1, 1),
);

Widget _buildScreen({
  required AppDatabase db,
  required _FakeApiClient apiClient,
  ILocationService? locationService,
  String? ticketId,
  String? customerId,
  String? cantiereId,
  AuthUser? currentUser,
  // `cantiereCrewAssignmentsProvider` reads the Drift crew mirror when offline instead of calling
  // the client, so the pre-existing lead-branching tests (which all run through the fake client)
  // have to say they are online. The offline tests pass false and seed the mirror themselves.
  bool online = true,
  // When set, the screen is mounted under this router so `context.push` works.
  GoRouter? router,
}) {
  return ProviderScope(retry: (_, _) => null, 
    overrides: [
      appDatabaseProvider.overrideWithValue(db),
      cantiereWorklogApiClientProvider.overrideWithValue(apiClient),
      isOnlineProvider.overrideWithValue(online),
      locationServiceProvider.overrideWithValue(
        locationService ?? _FakeLocationService(),
      ),
      activeCantiereLogProvider.overrideWith(
        () => _FakeActiveNotifier(apiClient.activeLog),
      ),
      currentUserProvider.overrideWithValue(currentUser),
      // isLeadForCantiereProvider reads the internal id, not currentUserProvider.id — same value
      // here since _testUser.id ('me') already IS what the fake assignment rows use as userId.
      internalUserIdProvider.overrideWith((ref) async => currentUser?.id),
    ],
    child: router != null
        ? MaterialApp.router(routerConfig: router)
        : MaterialApp(
            home: CantiereTimbraScreen(
              ticketId: ticketId,
              customerId: customerId,
              cantiereId: cantiereId,
            ),
          ),
  );
}

// ── Test data ─────────────────────────────────────────────────────────────────

CantiereWorkLogDto _activeLog() => CantiereWorkLogDto(
  id: 'log-1',
  cantiereId: 'cant-1',
  customerId: 'cust-1',
  ticketId: 'tick-1',
  workDate: DateTime.utc(2026, 6, 23),
  startTime: '08:00:00',
);

Future<void> _teardown(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pumpAndSettle();
}

// ── Tests ─────────────────────────────────────────────────────────────────────

/// [hour]:00 after the start of the current business (default Rome) day, as a UTC instant.
DateTime _businessTodayAt(int hour) {
  final bt = BusinessTime.fallback();
  return bt
      .utcRangeForBusinessDate(bt.businessToday())
      .$1
      .add(Duration(hours: hour));
}

void main() {
  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await initializeDateFormatting('it', null);
  });

  late AppDatabase db;

  setUp(() => db = _makeDb());
  tearDown(() async => db.close());

  // ── Check-in UI (no active session, direct-entry) ──────────────────────────
  //
  // Every real navigation into this screen now resolves a cantiereId before arriving (see the
  // screen's own header comment) — the inline cantiere picker this group used to exercise with no
  // cantiereId at all was extracted into its own screen, SelezionaCantiereScreen (see
  // seleziona_cantiere_screen_test.dart for that coverage). These tests pass a cantiereId like
  // every real caller now does.

  group('no active session', () {
    testWidgets('renders Timbra cantiere header', (tester) async {
      await db
          .into(db.cantieri)
          .insert(
            CantieriCompanion.insert(
              id: 'cant-1',
              tenantId: 'tenant-1',
              createdAt: DateTime.utc(2026, 1, 1),
              name: 'Cantiere Via Roma',
            ),
          );
      final api = _FakeApiClient();
      await tester.pumpWidget(
        _buildScreen(db: db, apiClient: api, cantiereId: 'cant-1'),
      );
      await tester.pumpAndSettle();

      expect(find.text('Timbra cantiere'), findsOneWidget);
      await _teardown(tester);
    });

    testWidgets('renders Inizia timbratura button', (tester) async {
      await db
          .into(db.cantieri)
          .insert(
            CantieriCompanion.insert(
              id: 'cant-1',
              tenantId: 'tenant-1',
              createdAt: DateTime.utc(2026, 1, 1),
              name: 'Cantiere Via Roma',
            ),
          );
      final api = _FakeApiClient();
      await tester.pumpWidget(
        _buildScreen(db: db, apiClient: api, cantiereId: 'cant-1'),
      );
      await tester.pumpAndSettle();

      expect(find.text('Inizia timbratura'), findsOneWidget);
      await _teardown(tester);
    });

    testWidgets('shows linked ticket banner when ticketId provided', (
      tester,
    ) async {
      await db
          .into(db.cantieri)
          .insert(
            CantieriCompanion.insert(
              id: 'cant-1',
              tenantId: 'tenant-1',
              createdAt: DateTime.utc(2026, 1, 1),
              name: 'Cantiere Via Roma',
            ),
          );
      final api = _FakeApiClient();
      await tester.pumpWidget(
        _buildScreen(
          db: db,
          apiClient: api,
          cantiereId: 'cant-1',
          ticketId: 'tick-1',
          customerId: 'cust-1',
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Collegato al ticket'), findsOneWidget);
      await _teardown(tester);
    });

    testWidgets('shows the passive GPS indicator near the cantiere card', (
      tester,
    ) async {
      await db
          .into(db.cantieri)
          .insert(
            CantieriCompanion.insert(
              id: 'cant-1',
              tenantId: 'tenant-1',
              createdAt: DateTime.utc(2026, 1, 1),
              name: 'Cantiere Via Roma',
            ),
          );
      final api = _FakeApiClient();
      await tester.pumpWidget(
        _buildScreen(
          db: db,
          apiClient: api,
          cantiereId: 'cant-1',
          // willPromptForPermission() isn't overridden by _FakeLocationService — its base default
          // (see ILocationService) is `false`, so the indicator calls getCurrentPosition() itself
          // and lands on "acquired" here.
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Posizione rilevata automaticamente'), findsOneWidget);
      await _teardown(tester);
    });
  });

  // ── Active session (clock-out) UI ─────────────────────────────────────────

  group('active session', () {
    // NOTE ON pumpAndSettle: _ActiveSessionBody now mounts Ticker-driven widgets
    // (_CantiereElapsedTicker, _CantiereTodayTotal) that reschedule a frame every tick for as
    // long as they're on screen — exactly like personal Timbra's own ticking hero
    // (_TimbraScreenState with TickerProviderStateMixin), whose own test file
    // (timbra_screen_test.dart) never calls pumpAndSettle() for the same reason: it would never
    // observe zero scheduled frames and always time out. Tests below use a fixed pump()
    // sequence instead, once the screen has an active session on the very first frame.
    // _teardown() itself stays safe: it unmounts the tree (disposing the ticker) before its own
    // pumpAndSettle().
    testWidgets('shows TIMBRATURA ATTIVA indicator', (tester) async {
      final api = _FakeApiClient(activeLog: _activeLog());
      await tester.pumpWidget(_buildScreen(db: db, apiClient: api));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text('TIMBRATURA ATTIVA'), findsOneWidget);
      await _teardown(tester);
    });

    testWidgets('shows Timbra uscita cantiere button', (tester) async {
      final api = _FakeApiClient(activeLog: _activeLog());
      await tester.pumpWidget(_buildScreen(db: db, apiClient: api));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text('Timbra uscita cantiere'), findsOneWidget);
      await _teardown(tester);
    });

    // The session carries a ticket id and nothing else, so this row used to render
    // `#${ticketId.substring(0, 8)}` — and the old test asserted exactly that, which is how the
    // GUID fragment survived review. It now resolves against the local mirror to the job's name.
    testWidgets('names the linked ticket, rather than printing its id', (
      tester,
    ) async {
      await db
          .into(db.tickets)
          .insert(
            TicketsCompanion.insert(
              id: 'tick-1',
              tenantId: 'tenant-1',
              createdAt: DateTime.utc(2026, 1, 1),
              title: 'Sostituzione pompa',
              customerId: 'cust-1',
              locationId: 'loc-1',
              statusId: 1,
              typeId: 1,
            ),
          );

      final api = _FakeApiClient(activeLog: _activeLog());
      await tester.pumpWidget(_buildScreen(db: db, apiClient: api));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      // The ticket label now renders inline with the cantiere name in a single Text ("<cantiere>
      // · <ticket title>"), not its own standalone widget the way the old KeyVal row was — so an
      // exact find.text('Sostituzione pompa') no longer matches; textContaining does, without
      // caring which container renders it (same intent the original assertion had).
      expect(find.textContaining('Sostituzione pompa'), findsOneWidget);
      expect(find.textContaining('tick-1'), findsNothing);
      await _teardown(tester);
    });

    testWidgets(
      'drops the row entirely when the mirror does not hold the ticket',
      (tester) async {
        // Nothing seeded. The honest answer is silence: printing the id back would name the job
        // with something the technician cannot match to anything in front of them.
        final api = _FakeApiClient(activeLog: _activeLog());
        await tester.pumpWidget(_buildScreen(db: db, apiClient: api));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        expect(find.text('TICKET'), findsNothing);
        expect(find.textContaining('tick-1'), findsNothing);
        await _teardown(tester);
      },
    );

    testWidgets(
      'tapping Timbra uscita cantiere pushes ChiudiTurnoScreen instead of ending in place',
      (tester) async {
        // The end-of-session call (endCantiere, offline fallback, error handling) moved to
        // ChiudiTurnoScreen — see that screen's own test file for coverage of the actual call.
        // This screen's own button now only navigates.
        final api = _FakeApiClient(activeLog: _activeLog());
        await tester.pumpWidget(_buildScreen(db: db, apiClient: api));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        await tester.ensureVisible(find.text('Timbra uscita cantiere'));
        await tester.tap(find.text('Timbra uscita cantiere'));
        await tester.pumpAndSettle();

        expect(find.text('Timbra uscita'), findsOneWidget);
        expect(find.text('Conferma uscita'), findsOneWidget);
        expect(api.endCalled, isFalse);

        await _teardown(tester);
      },
    );
  });

  // ── Direct-entry mode (cantiereId provided — skips the picker) ─────────────

  group('direct-entry mode (cantiereId provided)', () {
    testWidgets('given a cantiereId, the picker is not shown', (tester) async {
      await db
          .into(db.cantieri)
          .insert(
            CantieriCompanion.insert(
              id: 'c1',
              tenantId: 'tenant1',
              createdAt: DateTime.utc(2026, 8, 31),
              name: 'Cantiere Diretto',
            ),
          );

      final api = _FakeApiClient();
      await tester.pumpWidget(
        _buildScreen(db: db, apiClient: api, cantiereId: 'c1'),
      );
      await tester.pumpAndSettle();

      // The full picker section header only renders in picker mode.
      expect(find.text('Seleziona cantiere'), findsNothing);
      expect(find.text('Cantiere Diretto'), findsOneWidget);

      await _teardown(tester);
    });

    testWidgets(
      'check-in succeeds against the fixed cantiere, without ever touching the picker',
      (tester) async {
        await db
            .into(db.cantieri)
            .insert(
              CantieriCompanion.insert(
                id: 'c1',
                tenantId: 'tenant1',
                createdAt: DateTime.utc(2026, 8, 31),
                name: 'Cantiere Diretto',
                customerId: const drift.Value('cust-1'),
              ),
            );

        final api = _FakeApiClient();
        await tester.pumpWidget(
          _buildScreen(
            db: db,
            apiClient: api,
            cantiereId: 'c1',
            ticketId: 'tick-1',
          ),
        );
        await tester.pumpAndSettle();

        // Direct-entry mode: no picker row to tap — the button must work off the resolved fixed
        // cantiere alone (see _effectiveCantiere in cantiere_timbra_screen.dart; this used to fall
        // through to the "Seleziona un cantiere" validation error because _handleStartCantiere read
        // the picker-only _selectedCantiere field instead).
        await tester.ensureVisible(find.text('Inizia timbratura'));
        await tester.tap(find.text('Inizia timbratura'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        expect(
          find.text('Seleziona un cantiere prima di timbrare.'),
          findsNothing,
        );
        expect(api.startedRequests, hasLength(1));
        expect(api.startedRequests.first.cantiereId, 'c1');
        expect(api.startedRequests.first.customerId, 'cust-1');
        expect(api.startedRequests.first.ticketId, 'tick-1');

        await _teardown(tester);
      },
    );

    testWidgets(
      'shows an honest not-found message when the fixed cantiere is not synced locally',
      (tester) async {
        // Nothing seeded for 'missing-id' — the fixed-cantiere card must distinguish this from
        // "still loading" rather than spinning forever (see fixedCantiereAsync.when in
        // cantiere_timbra_screen.dart).
        final api = _FakeApiClient();
        await tester.pumpWidget(
          _buildScreen(db: db, apiClient: api, cantiereId: 'missing-id'),
        );
        await tester.pumpAndSettle();

        expect(
          find.text('Cantiere non trovato su questo dispositivo.'),
          findsOneWidget,
        );
        expect(find.byType(CircularProgressIndicator), findsNothing);

        await _teardown(tester);
      },
    );

    testWidgets('the start button stays disabled, not just the card message, when the fixed cantiere is '
        'not found', (tester) async {
      // Regression for the button previously staying enabled through both the loading and
      // not-found direct-entry states, falling through to the self-contradictory "Seleziona un
      // cantiere prima di timbrare." on a screen with no picker at all.
      final api = _FakeApiClient();
      await tester.pumpWidget(
        _buildScreen(db: db, apiClient: api, cantiereId: 'missing-id'),
      );
      await tester.pumpAndSettle();

      final button = tester.widget<AppButton>(
        find.widgetWithText(AppButton, 'Inizia timbratura'),
      );
      expect(button.onPressed, isNull);

      await _teardown(tester);
    });

    testWidgets(
      'the start button stays disabled while the fixed cantiere is still loading',
      (tester) async {
        // A real Drift StreamProvider backed by an in-memory NativeDatabase resolves its first
        // watchSingleOrNull value within a single pump, so there's no reliable window to observe
        // "still loading" through the real provider. Overriding cantiereByIdProvider with a stream
        // that never emits pins the screen in AsyncLoading deterministically instead.
        final neverEmits = StreamController<CantieriData?>();
        addTearDown(neverEmits.close);

        final api = _FakeApiClient();
        await tester.pumpWidget(
          ProviderScope(retry: (_, _) => null, 
            overrides: [
              appDatabaseProvider.overrideWithValue(db),
              cantiereWorklogApiClientProvider.overrideWithValue(api),
              locationServiceProvider.overrideWithValue(_FakeLocationService()),
              activeCantiereLogProvider.overrideWith(
                () => _FakeActiveNotifier(api.activeLog),
              ),
              cantiereByIdProvider.overrideWith((ref, id) => neverEmits.stream),
            ],
            child: const MaterialApp(
              home: CantiereTimbraScreen(cantiereId: 'c1'),
            ),
          ),
        );
        await tester.pump();

        expect(find.byType(CircularProgressIndicator), findsWidgets);
        final button = tester.widget<AppButton>(
          find.widgetWithText(AppButton, 'Inizia timbratura'),
        );
        expect(button.onPressed, isNull);

        await _teardown(tester);
      },
    );
  });

  // ── Offline check-in (item B2) ────────────────────────────────────────────

  group('offline check-in', () {
    testWidgets(
      'connection error on startCantiere queues locally and switches to the active session body',
      (tester) async {
        await db
            .into(db.cantieri)
            .insert(
              CantieriCompanion.insert(
                id: 'cant-1',
                tenantId: 'tenant-1',
                createdAt: DateTime.utc(2026, 1, 1),
                name: 'Cantiere Via Roma',
              ),
            );

        final api = _FakeApiClient(startShouldThrow: true);
        await tester.pumpWidget(
          _buildScreen(
            db: db,
            apiClient: api,
            cantiereId: 'cant-1',
            ticketId: 'tick-1',
            customerId: 'cust-1',
          ),
        );
        await tester.pumpAndSettle();

        await tester.ensureVisible(find.text('Inizia timbratura'));
        await tester.tap(find.text('Inizia timbratura'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        // Not pumpAndSettle(): the active-session body now mounts Ticker-driven widgets (see the
        // 'active session' group's note above) that never let scheduled frames reach zero.
        await tester.pump(const Duration(milliseconds: 300));

        // No online request ever landed, and the screen did not show a blocking error — it
        // switched straight to "on site" from the local queue.
        expect(api.startedRequests, isEmpty);
        expect(find.text('TIMBRATURA ATTIVA'), findsOneWidget);

        final events = await (db.select(db.cantierePunches)).get();
        expect(events, hasLength(1));
        expect(events.single.eventType, 'ingresso');
        expect(events.single.cantiereId, 'cant-1');
        // The queued event's own background sync (fire-and-forget, via
        // CantiereTimbraSyncService) races the rest of this test — the fake API client answers
        // that push successfully, so by the time the two `pump(300ms)` calls above have drained
        // the microtask/immediate-future chain against the in-memory fake DB/API client, the
        // event is already marked synced. The point of this test is that the *screen* never
        // blocked on reachability, not that the queue stays pending forever.
        expect(events.single.isPendingSync, isFalse);
        expect(api.upsertCalls, isNotEmpty);

        await _teardown(tester);
      },
    );
  });

  // ── Lead branching (Task 3) ────────────────────────────────────────────────

  group('lead branching', () {
    // The lead "chi timbra" choice is now an always-visible three-pill segmented control (see
    // cantiere_timbra_screen.dart's own header comment on the redesign), not a "Per: Me ▾" popup
    // menu. Choosing "Tutta la squadra" or "Seleziona squadra" only sets the mode — the actual
    // batch-start call now fires when "Inizia timbratura" itself is tapped (see
    // `_primaryStartAction`), so every test below adds that extra tap where the old popup-menu
    // selection used to fire the call immediately.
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

    Future<void> chooseTuttaLaSquadraAndStart(WidgetTester tester) async {
      await tester.tap(find.text('Tutta la squadra'));
      await tester.pump();
      await tester.tap(find.text('Inizia timbratura'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
    }

    GoRouter badgeRouter() => GoRouter(
      routes: [
        GoRoute(
          path: '/',
          builder: (_, _) => const CantiereTimbraScreen(
            cantiereId: 'cant-1',
            customerId: 'cust-1',
          ),
        ),
        GoRoute(
          path: '/cantiere-badge-scan/:cantiereId',
          builder: (_, state) =>
              Text('SCANNER ${state.pathParameters['cantiereId']}'),
        ),
      ],
    );

    testWidgets('entry_point_hidden_for_non_lead', (tester) async {
      await seedCantiere(db);
      final api = _FakeApiClient(
        assegnazioni: [
          CantiereCrewAssignmentDto(id: 'a1', userId: 'me', isLead: false),
        ],
      );
      await tester.pumpWidget(
        _buildScreen(
          db: db,
          apiClient: api,
          currentUser: _testUser,
          router: badgeRouter(),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Inizia timbratura'), findsOneWidget);
      expect(find.text('Scansiona badge'), findsNothing);
      await _teardown(tester);
    });

    testWidgets('entry_point_opens_scanner_for_lead', (tester) async {
      await seedCantiere(db);
      final api = _FakeApiClient(
        assegnazioni: [
          CantiereCrewAssignmentDto(id: 'a1', userId: 'me', isLead: true),
        ],
      );
      await tester.pumpWidget(
        _buildScreen(
          db: db,
          apiClient: api,
          currentUser: _testUser,
          router: badgeRouter(),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Scansiona badge'), findsOneWidget);
      await tester.tap(find.text('Scansiona badge'));
      await tester.pumpAndSettle();
      expect(find.text('SCANNER cant-1'), findsOneWidget);
      await _teardown(tester);
    });

    testWidgets('entry_point_visible_for_lead_during_active_shift', (
      tester,
    ) async {
      await seedCantiere(db);
      final api = _FakeApiClient(
        activeLog: _activeLog(),
        assegnazioni: [
          CantiereCrewAssignmentDto(id: 'a1', userId: 'me', isLead: true),
        ],
      );
      await tester.pumpWidget(
        _buildScreen(
          db: db,
          apiClient: api,
          currentUser: _testUser,
          router: badgeRouter(),
        ),
      );
      // The elapsed ticker never settles: fixed pumps (see the active-session notes above).
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text('Timbra uscita cantiere'), findsOneWidget);
      expect(find.text('Scansiona badge'), findsOneWidget);
      await tester.tap(find.text('Scansiona badge'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('SCANNER cant-1'), findsOneWidget);
      await _teardown(tester);
    });

    testWidgets('entry point hidden for a non-lead during an active shift', (
      tester,
    ) async {
      await seedCantiere(db);
      final api = _FakeApiClient(
        activeLog: _activeLog(),
        assegnazioni: [
          CantiereCrewAssignmentDto(id: 'a1', userId: 'me', isLead: false),
        ],
      );
      await tester.pumpWidget(
        _buildScreen(
          db: db,
          apiClient: api,
          currentUser: _testUser,
          router: badgeRouter(),
        ),
      );
      // The elapsed ticker never settles: fixed pumps (see the active-session notes above).
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text('Timbra uscita cantiere'), findsOneWidget);
      expect(find.text('Scansiona badge'), findsNothing);
      await _teardown(tester);
    });

    testWidgets('offline: the mirrored crew still makes the technician lead', (
      tester,
    ) async {
      await seedCantiere(db);
      await db
          .into(db.cantiereCrewAssignments)
          .insert(
            CantiereCrewAssignmentsCompanion.insert(
              id: 'a1',
              cantiereId: 'cant-1',
              userId: 'me',
              isLead: const Value(true),
            ),
          );
      // Would throw if the offline path ever called it — the mirror answer must not depend on it.
      final api = _FakeApiClient(assegnazioniShouldThrow: true);

      await tester.pumpWidget(
        _buildScreen(
          db: db,
          apiClient: api,
          cantiereId: 'cant-1',
          customerId: 'cust-1',
          currentUser: _testUser,
          online: false,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text("Per chi registri l'ingresso?"), findsOneWidget);
      expect(
        api.getAssegnazioniCalls,
        0,
        reason: 'offline is answered from the Drift mirror',
      );

      await _teardown(tester);
    });

    testWidgets(
      '"Tutta la squadra" calls batchStart with every assigned userId',
      (tester) async {
        await seedCantiere(db);
        final api = _FakeApiClient(
          assegnazioni: const [
            CantiereCrewAssignmentDto(id: 'a1', userId: 'me', isLead: true),
            CantiereCrewAssignmentDto(
              id: 'a2',
              userId: 'teammate-1',
              isLead: false,
            ),
            CantiereCrewAssignmentDto(
              id: 'a3',
              userId: 'teammate-2',
              isLead: false,
            ),
          ],
        );

        await tester.pumpWidget(
          _buildScreen(
            db: db,
            apiClient: api,
            cantiereId: 'cant-1',
            customerId: 'cust-1',
            currentUser: _testUser,
          ),
        );
        await tester.pumpAndSettle();

        await chooseTuttaLaSquadraAndStart(tester);

        expect(api.batchStartRequests, hasLength(1));
        expect(
          api.batchStartRequests.first.userIds,
          unorderedEquals(['me', 'teammate-1', 'teammate-2']),
        );
        expect(api.batchStartRequests.first.cantiereId, 'cant-1');

        await _teardown(tester);
      },
    );

    testWidgets(
      'names every offender when batch-start partially fails, without dropping anyone',
      (tester) async {
        // The endpoint's own "name every offender" contract (see BatchStartResult.error): a
        // failed person must never be silently dropped, and the whole batch must not fail just
        // because one person's clock-in did.
        await seedCantiere(db);
        final api = _FakeApiClient(
          assegnazioni: const [
            CantiereCrewAssignmentDto(id: 'a1', userId: 'me', isLead: true),
            CantiereCrewAssignmentDto(
              id: 'a2',
              userId: 'teammate-1',
              isLead: false,
            ),
            CantiereCrewAssignmentDto(
              id: 'a3',
              userId: 'teammate-2',
              isLead: false,
            ),
          ],
        );
        api.batchStartResponseBuilder = (request) => BatchStartResponse(
          results: [
            const BatchStartResult(
              userId: 'me',
              success: true,
              workLogId: 'wl-me',
            ),
            const BatchStartResult(
              userId: 'teammate-1',
              success: false,
              error: 'AlreadyOpen',
            ),
            const BatchStartResult(
              userId: 'teammate-2',
              success: false,
              error: 'NotAssigned',
            ),
          ],
        );

        await tester.pumpWidget(
          _buildScreen(
            db: db,
            apiClient: api,
            cantiereId: 'cant-1',
            currentUser: _testUser,
          ),
        );
        await tester.pumpAndSettle();

        await chooseTuttaLaSquadraAndStart(tester);
        await tester.pumpAndSettle();

        expect(
          find.text('Alcuni membri non sono stati avviati'),
          findsOneWidget,
        );
        // Neither the local mirror nor the fake seeds a colleague row for these ids: the dialog
        // says so rather than showing an internal id.
        expect(
          find.text('Collega non ancora scaricato: ha già una timbratura aperta'),
          findsOneWidget,
        );
        expect(
          find.text('Collega non ancora scaricato: non risulta assegnato a questo cantiere'),
          findsOneWidget,
        );
        // The one person who *did* succeed must not appear in the failures dialog.
        expect(find.textContaining('me:'), findsNothing);

        // Close the dialog before teardown.
        await tester.tap(find.text('OK'));
        await tester.pumpAndSettle();

        await _teardown(tester);
      },
    );

    testWidgets(
      '"Seleziona squadra" calls batchStart with only the checked subset of userIds',
      (tester) async {
        await seedCantiere(db);
        final api = _FakeApiClient(
          assegnazioni: const [
            CantiereCrewAssignmentDto(id: 'a1', userId: 'me', isLead: true),
            CantiereCrewAssignmentDto(
              id: 'a2',
              userId: 'teammate-1',
              isLead: false,
            ),
            CantiereCrewAssignmentDto(
              id: 'a3',
              userId: 'teammate-2',
              isLead: false,
            ),
            CantiereCrewAssignmentDto(
              id: 'a4',
              userId: 'teammate-3',
              isLead: false,
            ),
          ],
        );

        await tester.pumpWidget(
          _buildScreen(
            db: db,
            apiClient: api,
            cantiereId: 'cant-1',
            currentUser: _testUser,
          ),
        );
        await tester.pumpAndSettle();

        // Choosing "Seleziona squadra" opens the crew picker right away.
        await tester.tap(find.text('Seleziona squadra'));
        await tester.pumpAndSettle();

        // Toggle exactly two of the four assigned rows (skip 'me' the lead, and skip
        // 'teammate-2') — the fake seeds no colleague rows, so the picker falls back to raw
        // userIds as the row labels (same fallback contract as colleagueNameProvider).
        await tester.tap(find.text('teammate-1'));
        await tester.tap(find.text('teammate-3'));
        await tester.pump();

        await tester.ensureVisible(find.text('Conferma (2)'));
        await tester.tap(find.text('Conferma (2)'));
        await tester.pumpAndSettle();

        // The batch-start call itself only fires once "Inizia timbratura" is tapped — confirming
        // the picker only resolves the selection.
        expect(api.batchStartRequests, isEmpty);
        await tester.tap(find.text('Inizia timbratura'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        expect(api.batchStartRequests, hasLength(1));
        expect(
          api.batchStartRequests.first.userIds,
          unorderedEquals(['teammate-1', 'teammate-3']),
        );
        // Neither the lead nor the skipped teammate should have been included.
        expect(api.batchStartRequests.first.userIds, isNot(contains('me')));
        expect(
          api.batchStartRequests.first.userIds,
          isNot(contains('teammate-2')),
        );

        await _teardown(tester);
      },
    );

    testWidgets('disables Inizia timbratura with an inline hint while "Seleziona squadra" is chosen but '
        'nobody has been picked yet', (tester) async {
      await seedCantiere(db);
      final api = _FakeApiClient(
        assegnazioni: const [
          CantiereCrewAssignmentDto(id: 'a1', userId: 'me', isLead: true),
          CantiereCrewAssignmentDto(
            id: 'a2',
            userId: 'teammate-1',
            isLead: false,
          ),
        ],
      );

      await tester.pumpWidget(
        _buildScreen(
          db: db,
          apiClient: api,
          cantiereId: 'cant-1',
          currentUser: _testUser,
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Seleziona squadra'));
      await tester.pumpAndSettle();
      // Dismiss the picker without confirming anyone — tapping the modal barrier, since the
      // sheet's own close button is an icon-only HeaderIconBtn (no visible "Chiudi" text; its
      // label is a Semantics-only a11y label).
      await tester.tapAt(const Offset(20, 20));
      await tester.pumpAndSettle();

      expect(
        find.text('Scegli almeno una persona per avviare la timbratura.'),
        findsOneWidget,
      );
      final button = tester.widget<AppButton>(
        find.widgetWithText(AppButton, 'Inizia timbratura'),
      );
      expect(button.onPressed, isNull);

      await _teardown(tester);
    });

    testWidgets(
      'shows a success toast counting how many people were actually started',
      (tester) async {
        // Final-review fix: a fully successful batch used to leave the lead's own screen
        // unchanged (nothing to clock in/out of themselves), so there was no feedback at all that
        // anything happened.
        await seedCantiere(db);
        final api = _FakeApiClient(
          assegnazioni: const [
            CantiereCrewAssignmentDto(id: 'a1', userId: 'me', isLead: true),
            CantiereCrewAssignmentDto(
              id: 'a2',
              userId: 'teammate-1',
              isLead: false,
            ),
            CantiereCrewAssignmentDto(
              id: 'a3',
              userId: 'teammate-2',
              isLead: false,
            ),
          ],
        );

        await tester.pumpWidget(
          _buildScreen(
            db: db,
            apiClient: api,
            cantiereId: 'cant-1',
            currentUser: _testUser,
          ),
        );
        await tester.pumpAndSettle();

        await chooseTuttaLaSquadraAndStart(tester);
        await tester.pumpAndSettle();

        expect(find.text('Timbrate 3 persone'), findsOneWidget);

        await _teardown(tester);
      },
    );

    testWidgets(
      'still shows the success-count toast alongside the failures dialog on a partial success',
      (tester) async {
        // The toast must appear regardless of whether some people also failed — the lead should
        // always get a count of what worked, not just what didn't.
        await seedCantiere(db);
        final api = _FakeApiClient(
          assegnazioni: const [
            CantiereCrewAssignmentDto(id: 'a1', userId: 'me', isLead: true),
            CantiereCrewAssignmentDto(
              id: 'a2',
              userId: 'teammate-1',
              isLead: false,
            ),
          ],
        );
        api.batchStartResponseBuilder = (request) => BatchStartResponse(
          results: [
            const BatchStartResult(
              userId: 'me',
              success: true,
              workLogId: 'wl-me',
            ),
            const BatchStartResult(
              userId: 'teammate-1',
              success: false,
              error: 'AlreadyOpen',
            ),
          ],
        );

        await tester.pumpWidget(
          _buildScreen(
            db: db,
            apiClient: api,
            cantiereId: 'cant-1',
            currentUser: _testUser,
          ),
        );
        await tester.pumpAndSettle();

        await chooseTuttaLaSquadraAndStart(tester);
        await tester.pumpAndSettle();

        expect(find.text('Timbrata 1 persona'), findsOneWidget);
        expect(
          find.text('Alcuni membri non sono stati avviati'),
          findsOneWidget,
        );

        await tester.tap(find.text('OK'));
        await tester.pumpAndSettle();

        await _teardown(tester);
      },
    );

    testWidgets(
      "resolves a failed teammate's real name in the failures dialog, not just the raw id",
      (tester) async {
        // Regression test for the colleagueNameProvider misuse: _showBatchFailuresDialog used to
        // call `ref.read(colleagueNameProvider(...))` inside a one-shot `showDialog` builder, which
        // captures whatever the (async, Drift-backed) provider's state happened to be at that exact
        // instant — almost always AsyncLoading — and never rebuilds, so a colleague row that
        // resolves moments later stayed invisible and the dialog was stuck on the raw userId
        // forever. It now watches from a Consumer scoped to each row.
        await seedCantiere(db);
        await db
            .into(db.colleagues)
            .insert(
              ColleaguesCompanion.insert(
                id: 'teammate-1',
                displayName: 'Luigi Bianchi',
              ),
            );

        final api = _FakeApiClient(
          assegnazioni: const [
            CantiereCrewAssignmentDto(id: 'a1', userId: 'me', isLead: true),
            CantiereCrewAssignmentDto(
              id: 'a2',
              userId: 'teammate-1',
              isLead: false,
            ),
          ],
        );
        api.batchStartResponseBuilder = (request) => BatchStartResponse(
          results: [
            const BatchStartResult(
              userId: 'me',
              success: true,
              workLogId: 'wl-me',
            ),
            const BatchStartResult(
              userId: 'teammate-1',
              success: false,
              error: 'AlreadyOpen',
            ),
          ],
        );

        await tester.pumpWidget(
          _buildScreen(
            db: db,
            apiClient: api,
            cantiereId: 'cant-1',
            currentUser: _testUser,
          ),
        );
        await tester.pumpAndSettle();

        await chooseTuttaLaSquadraAndStart(tester);
        await tester.pumpAndSettle();

        expect(
          find.text('Luigi Bianchi: ha già una timbratura aperta'),
          findsOneWidget,
        );
        expect(find.textContaining('teammate-1:'), findsNothing);

        await tester.tap(find.text('OK'));
        await tester.pumpAndSettle();

        await _teardown(tester);
      },
    );
  });

  group('formatHoursMinutes', () {
    test('formats whole hours with zero minutes', () {
      expect(formatHoursMinutes(const Duration(hours: 2)), '2h 00m');
    });

    test('formats hours and minutes, zero-padded', () {
      expect(
        formatHoursMinutes(const Duration(hours: 6, minutes: 5)),
        '6h 05m',
      );
    });

    test('formats zero duration', () {
      expect(formatHoursMinutes(Duration.zero), '0h 00m');
    });
  });

  group('clampedElapsedSinceMidnight', () {
    Duration clamp(String start, String now, [String zone = 'Europe/Rome']) =>
        clampedElapsedSinceMidnight(
          DateTime.parse(start),
          DateTime.parse(now),
          businessTime: BusinessTime(zone),
        );

    test(
      'returns the full elapsed time when startTime is after the midnight',
      () {
        expect(
          clamp('2026-07-10T06:00:00Z', '2026-07-10T07:18:00Z'),
          const Duration(hours: 1, minutes: 18),
        );
      },
    );

    test('clamps to the Rome midnight when startTime was the day before', () {
      // Rome midnight is 2026-07-09T22:00Z: 10 h, not 12.
      expect(
        clamp('2026-07-09T20:00:00Z', '2026-07-10T08:00:00Z'),
        const Duration(hours: 10),
      );
    });

    test('25 h day: counts since 2026-10-24T22:00Z', () {
      expect(
        clamp('2026-10-24T20:00:00Z', '2026-10-25T10:00:00Z'),
        const Duration(hours: 12),
      );
    });

    test('23 h day: counts since 2027-03-27T23:00Z', () {
      expect(
        clamp('2027-03-27T20:00:00Z', '2027-03-28T10:00:00Z'),
        const Duration(hours: 11),
      );
    });

    test(
      'business zone differing from the device zone uses its own midnight',
      () {
        // LA midnight of 2026-07-10 is 07:00Z.
        expect(
          clamp(
            '2026-07-10T02:00:00Z',
            '2026-07-10T10:00:00Z',
            'America/Los_Angeles',
          ),
          const Duration(hours: 3),
        );
      },
    );
  });

  group('_CantiereElapsedTicker / _CantiereTodayTotal — injected clock', () {
    testWidgets(
      '_CantiereElapsedTicker shows elapsed time computed from its injected clock',
      (tester) async {
        final start = DateTime.utc(2026, 6, 21, 8, 0);
        final fixedNow = DateTime.utc(2026, 6, 21, 9, 30);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: cantiereElapsedTickerForTest(
                startTime: start,
                style: const TextStyle(),
                clock: () => fixedNow,
              ),
            ),
          ),
        );
        await tester.pump();

        expect(find.text('1h 30m'), findsOneWidget);

        await _teardown(tester);
      },
    );

    testWidgets(
      '_CantiereTodayTotal combines closed hours with the live session elapsed',
      (tester) async {
        final sessionStart = DateTime.utc(2026, 6, 21, 8, 0);
        final fixedNow = DateTime.utc(
          2026,
          6,
          21,
          9,
          0,
        ); // 1h into the current session

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: cantiereTodayTotalForTest(
                closedHours: const Duration(hours: 2),
                sessionStart: sessionStart,
                clock: () => fixedNow,
              ),
            ),
          ),
        );
        await tester.pump();

        // 2h closed + 1h live = 3h 00m
        expect(find.text('3h 00m'), findsOneWidget);

        await _teardown(tester);
      },
    );
  });

  group('check-in body — OGGI header and lead chi-timbra pills', () {
    testWidgets('shows OGGI 0h 00m when no hours logged yet today', (
      tester,
    ) async {
      await db
          .into(db.cantieri)
          .insert(
            CantieriCompanion.insert(
              id: 'cant-1',
              tenantId: 'tenant-1',
              createdAt: DateTime.utc(2026, 1, 1),
              name: 'Cantiere Via Roma',
            ),
          );
      final api = _FakeApiClient();

      await tester.pumpWidget(
        _buildScreen(
          db: db,
          apiClient: api,
          cantiereId: 'cant-1',
          currentUser: _testUser,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('OGGI'), findsOneWidget);
      expect(find.text('0h 00m'), findsOneWidget);

      await _teardown(tester);
    });

    testWidgets('OGGI total reflects a closed interval logged earlier today', (
      tester,
    ) async {
      await db
          .into(db.cantieri)
          .insert(
            CantieriCompanion.insert(
              id: 'cant-1',
              tenantId: 'tenant-1',
              createdAt: DateTime.utc(2026, 1, 1),
              name: 'Cantiere Via Roma',
            ),
          );
      final start = _businessTodayAt(7);
      await db
          .into(db.cantierePunches)
          .insert(
            CantierePunchesCompanion.insert(
              id: 'e1',
              eventTime: start,
              eventType: 'ingresso',
              cantiereId: const Value('cant-1'),
            ),
          );
      await db
          .into(db.cantierePunches)
          .insert(
            CantierePunchesCompanion.insert(
              id: 'e2',
              eventTime: start.add(const Duration(hours: 2, minutes: 30)),
              eventType: 'uscita',
            ),
          );

      final api = _FakeApiClient();
      await tester.pumpWidget(
        _buildScreen(
          db: db,
          apiClient: api,
          cantiereId: 'cant-1',
          currentUser: _testUser,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('2h 30m'), findsOneWidget);

      await _teardown(tester);
    });

    testWidgets(
      'shows a single Inizia timbratura button and no menu for a non-lead',
      (tester) async {
        await db
            .into(db.cantieri)
            .insert(
              CantieriCompanion.insert(
                id: 'cant-1',
                tenantId: 'tenant-1',
                createdAt: DateTime.utc(2026, 1, 1),
                name: 'Cantiere Via Roma',
              ),
            );
        final api = _FakeApiClient(
          assegnazioni: const [
            CantiereCrewAssignmentDto(id: 'a1', userId: 'me', isLead: false),
          ],
        );

        await tester.pumpWidget(
          _buildScreen(
            db: db,
            apiClient: api,
            cantiereId: 'cant-1',
            currentUser: _testUser,
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Inizia timbratura'), findsOneWidget);
        expect(find.text("Per chi registri l'ingresso?"), findsNothing);
        expect(find.text('Solo io'), findsNothing);
        expect(find.text('Seleziona squadra'), findsNothing);
        expect(find.text('Tutta la squadra'), findsNothing);

        await _teardown(tester);
      },
    );

    testWidgets(
      'shows the Inizia timbratura button plus the three chi-timbra pills for a lead',
      (tester) async {
        await db
            .into(db.cantieri)
            .insert(
              CantieriCompanion.insert(
                id: 'cant-1',
                tenantId: 'tenant-1',
                createdAt: DateTime.utc(2026, 1, 1),
                name: 'Cantiere Via Roma',
              ),
            );
        final api = _FakeApiClient(
          assegnazioni: const [
            CantiereCrewAssignmentDto(id: 'a1', userId: 'me', isLead: true),
            CantiereCrewAssignmentDto(
              id: 'a2',
              userId: 'teammate-1',
              isLead: false,
            ),
          ],
        );

        await tester.pumpWidget(
          _buildScreen(
            db: db,
            apiClient: api,
            cantiereId: 'cant-1',
            currentUser: _testUser,
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Inizia timbratura'), findsOneWidget);
        expect(find.text("Per chi registri l'ingresso?"), findsOneWidget);
        expect(find.text('Solo io'), findsOneWidget);
        expect(find.text('Seleziona squadra'), findsOneWidget);
        expect(find.text('Tutta la squadra'), findsOneWidget);

        await _teardown(tester);
      },
    );

    testWidgets(
      'shows no chi-timbra pills when the assignment fetch fails (offline fallback)',
      (tester) async {
        await db
            .into(db.cantieri)
            .insert(
              CantieriCompanion.insert(
                id: 'cant-1',
                tenantId: 'tenant-1',
                createdAt: DateTime.utc(2026, 1, 1),
                name: 'Cantiere Via Roma',
              ),
            );
        final api = _FakeApiClient(assegnazioniShouldThrow: true);

        await tester.pumpWidget(
          _buildScreen(
            db: db,
            apiClient: api,
            cantiereId: 'cant-1',
            currentUser: _testUser,
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Inizia timbratura'), findsOneWidget);
        expect(find.text("Per chi registri l'ingresso?"), findsNothing);

        await _teardown(tester);
      },
    );

    testWidgets(
      'tapping Inizia timbratura starts solo, for a lead or non-lead alike',
      (tester) async {
        await db
            .into(db.cantieri)
            .insert(
              CantieriCompanion.insert(
                id: 'cant-1',
                tenantId: 'tenant-1',
                createdAt: DateTime.utc(2026, 1, 1),
                name: 'Cantiere Via Roma',
              ),
            );
        final api = _FakeApiClient(
          assegnazioni: const [
            CantiereCrewAssignmentDto(id: 'a1', userId: 'me', isLead: true),
          ],
        );

        await tester.pumpWidget(
          _buildScreen(
            db: db,
            apiClient: api,
            cantiereId: 'cant-1',
            currentUser: _testUser,
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('Inizia timbratura'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        expect(api.startedRequests, hasLength(1));
        expect(api.batchStartRequests, isEmpty);

        await _teardown(tester);
      },
    );

    testWidgets('choosing "Seleziona squadra" opens the teammate picker', (
      tester,
    ) async {
      await db
          .into(db.cantieri)
          .insert(
            CantieriCompanion.insert(
              id: 'cant-1',
              tenantId: 'tenant-1',
              createdAt: DateTime.utc(2026, 1, 1),
              name: 'Cantiere Via Roma',
            ),
          );
      final api = _FakeApiClient(
        assegnazioni: const [
          CantiereCrewAssignmentDto(id: 'a1', userId: 'me', isLead: true),
          CantiereCrewAssignmentDto(
            id: 'a2',
            userId: 'teammate-1',
            isLead: false,
          ),
        ],
      );

      await tester.pumpWidget(
        _buildScreen(
          db: db,
          apiClient: api,
          cantiereId: 'cant-1',
          currentUser: _testUser,
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Seleziona squadra'));
      await tester.pumpAndSettle();

      // The teammate picker sheet is now open (same sheet _handleChiTimbraChanged always opens
      // for this mode).
      expect(find.text('teammate-1'), findsOneWidget);

      await _teardown(tester);
    });

    testWidgets(
      'choosing "Tutta la squadra" then Inizia timbratura batch-starts everyone',
      (tester) async {
        await db
            .into(db.cantieri)
            .insert(
              CantieriCompanion.insert(
                id: 'cant-1',
                tenantId: 'tenant-1',
                createdAt: DateTime.utc(2026, 1, 1),
                name: 'Cantiere Via Roma',
              ),
            );
        final api = _FakeApiClient(
          assegnazioni: const [
            CantiereCrewAssignmentDto(id: 'a1', userId: 'me', isLead: true),
            CantiereCrewAssignmentDto(
              id: 'a2',
              userId: 'teammate-1',
              isLead: false,
            ),
          ],
        );

        await tester.pumpWidget(
          _buildScreen(
            db: db,
            apiClient: api,
            cantiereId: 'cant-1',
            currentUser: _testUser,
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('Tutta la squadra'));
        await tester.pump();
        await tester.tap(find.text('Inizia timbratura'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        expect(api.batchStartRequests, hasLength(1));
        expect(
          api.batchStartRequests.first.userIds,
          unorderedEquals(['me', 'teammate-1']),
        );

        await _teardown(tester);
      },
    );
  });

  group('active session body — OGGI header and live elapsed', () {
    testWidgets('shows OGGI total plus the live current-session elapsed', (
      tester,
    ) async {
      final api = _FakeApiClient(activeLog: _activeLog());
      await tester.pumpWidget(_buildScreen(db: db, apiClient: api));
      // Not pumpAndSettle(): the active-session body mounts Ticker-driven widgets (see the
      // 'active session' group's note above) that never let scheduled frames reach zero.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text('OGGI'), findsOneWidget);
      // _CantiereElapsedTicker is private to the lib file (separate Dart library from this test
      // file), so it can't be named directly here — match by runtimeType string instead, the
      // standard way to assert a private widget type is present from outside its library.
      expect(
        find.byWidgetPredicate(
          (w) => w.runtimeType.toString() == '_CantiereElapsedTicker',
        ),
        findsOneWidget,
      );

      await _teardown(tester);
    });

    testWidgets('shows TIMBRATURA ATTIVA and the cantiere name', (
      tester,
    ) async {
      final api = _FakeApiClient(activeLog: _activeLog());
      await tester.pumpWidget(_buildScreen(db: db, apiClient: api));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text('TIMBRATURA ATTIVA'), findsOneWidget);

      await _teardown(tester);
    });

    testWidgets(
      'still shows the pending-sync indicator when a punch has not synced',
      (tester) async {
        // eventTime must fall within today's real-clock business-day bounds (see
        // CantiereSessionRepository._todayRange()) for
        // todayCantiereEventsProvider to pick it up and derive an active local session — a fixed
        // historical date would never qualify, same reasoning as the check-in body's own
        // "today"-scoped OGGI test above.
        final eventTime = _businessTodayAt(8);
        await db
            .into(db.cantierePunches)
            .insert(
              CantierePunchesCompanion.insert(
                id: 'e1',
                eventTime: eventTime,
                eventType: 'ingresso',
                cantiereId: const Value('cant-1'),
              ),
            );
        final api = _FakeApiClient();
        await tester.pumpWidget(_buildScreen(db: db, apiClient: api));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        expect(find.byTooltip('Non sincronizzata'), findsOneWidget);

        await _teardown(tester);
      },
    );

    testWidgets(
      'shows the sync error text for a punch the server permanently refused',
      (tester) async {
        // P0-3: a permanent 4xx marks the row with a human-readable syncError and the automatic
        // sweep stops retrying it — this is the only place the technician can see why.
        final eventTime = _businessTodayAt(8);
        await db
            .into(db.cantierePunches)
            .insert(
              CantierePunchesCompanion.insert(
                id: 'e1',
                eventTime: eventTime,
                eventType: 'ingresso',
                cantiereId: const Value('cant-1'),
                syncError: const Value(
                  'Il cantiere non accetta più timbrature.',
                ),
              ),
            );
        final api = _FakeApiClient();
        await tester.pumpWidget(_buildScreen(db: db, apiClient: api));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        expect(
          find.text('Il cantiere non accetta più timbrature.'),
          findsOneWidget,
        );

        await _teardown(tester);
      },
    );

    testWidgets(
      'still shows Timbra uscita cantiere for a session with no closed hours yet',
      (tester) async {
        // Coverage for the button's mere presence alongside the OGGI/live-elapsed assertions
        // above; the button's actual behaviour (navigates to ChiudiTurnoScreen, doesn't call
        // endCantiere directly) is covered in the 'active session' group above.
        final api = _FakeApiClient(activeLog: _activeLog());
        await tester.pumpWidget(_buildScreen(db: db, apiClient: api));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        expect(find.text('Timbra uscita cantiere'), findsOneWidget);
        await _teardown(tester);
      },
    );
  });

  group('cantiereTodayHoursProvider', () {
    ProviderContainer buildContainer(AppDatabase db) => ProviderContainer(
      retry: (_, _) => null,
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );

    Future<void> punch(
      AppDatabase db, {
      required String id,
      required DateTime eventTime,
      required String eventType,
      String? cantiereId,
    }) => db
        .into(db.cantierePunches)
        .insert(
          CantierePunchesCompanion.insert(
            id: id,
            eventTime: eventTime,
            eventType: eventType,
            cantiereId: Value(cantiereId),
          ),
        );

    test(
      'sums a single closed ingresso→uscita interval for the given cantiere',
      () async {
        final container = buildContainer(db);
        addTearDown(container.dispose);
        final start = _businessTodayAt(8);

        await punch(
          db,
          id: 'e1',
          eventTime: start,
          eventType: 'ingresso',
          cantiereId: 'cant-1',
        );
        await punch(
          db,
          id: 'e2',
          eventTime: start.add(const Duration(hours: 3)),
          eventType: 'uscita',
        );

        // Let the StreamProvider this derives from emit its first value.
        container.listen(todayCantiereEventsProvider, (_, _) {});
        await Future<void>.delayed(Duration.zero);

        final result = container.read(cantiereTodayHoursProvider('cant-1'));

        expect(result, const Duration(hours: 3));
      },
    );

    test('ignores events for a different cantiere', () async {
      final container = buildContainer(db);
      addTearDown(container.dispose);
      final start = _businessTodayAt(8);

      await punch(
        db,
        id: 'e1',
        eventTime: start,
        eventType: 'ingresso',
        cantiereId: 'cant-OTHER',
      );
      await punch(
        db,
        id: 'e2',
        eventTime: start.add(const Duration(hours: 3)),
        eventType: 'uscita',
      );

      container.listen(todayCantiereEventsProvider, (_, _) {});
      await Future<void>.delayed(Duration.zero);

      final result = container.read(cantiereTodayHoursProvider('cant-1'));

      expect(result, Duration.zero);
    });

    test('excludes a still-open interval (no matching uscita yet)', () async {
      final container = buildContainer(db);
      addTearDown(container.dispose);
      final closedStart = _businessTodayAt(7);

      await punch(
        db,
        id: 'e1',
        eventTime: closedStart,
        eventType: 'ingresso',
        cantiereId: 'cant-1',
      );
      await punch(
        db,
        id: 'e2',
        eventTime: closedStart.add(const Duration(hours: 2)),
        eventType: 'uscita',
      );
      // A second, still-open interval later the same day.
      await punch(
        db,
        id: 'e3',
        eventTime: closedStart.add(const Duration(hours: 4)),
        eventType: 'ingresso',
        cantiereId: 'cant-1',
      );

      container.listen(todayCantiereEventsProvider, (_, _) {});
      await Future<void>.delayed(Duration.zero);

      final result = container.read(cantiereTodayHoursProvider('cant-1'));

      // Only the first, closed 2h interval counts — the open 'ingresso' with no 'uscita' after it
      // must not contribute anything (that portion is the live-ticking concern, not this provider).
      expect(result, const Duration(hours: 2));
    });

    test('sums multiple closed intervals for the same cantiere', () async {
      final container = buildContainer(db);
      addTearDown(container.dispose);
      final s1 = _businessTodayAt(7);
      final s2 = _businessTodayAt(12);

      await punch(
        db,
        id: 'e1',
        eventTime: s1,
        eventType: 'ingresso',
        cantiereId: 'cant-1',
      );
      await punch(
        db,
        id: 'e2',
        eventTime: s1.add(const Duration(hours: 2)),
        eventType: 'uscita',
      );
      await punch(
        db,
        id: 'e3',
        eventTime: s2,
        eventType: 'ingresso',
        cantiereId: 'cant-1',
      );
      await punch(
        db,
        id: 'e4',
        eventTime: s2.add(const Duration(minutes: 90)),
        eventType: 'uscita',
      );

      container.listen(todayCantiereEventsProvider, (_, _) {});
      await Future<void>.delayed(Duration.zero);

      final result = container.read(cantiereTodayHoursProvider('cant-1'));

      expect(result, const Duration(hours: 3, minutes: 30));
    });

    test('returns Duration.zero when there are no events at all', () async {
      final container = buildContainer(db);
      addTearDown(container.dispose);

      container.listen(todayCantiereEventsProvider, (_, _) {});
      await Future<void>.delayed(Duration.zero);

      final result = container.read(cantiereTodayHoursProvider('cant-1'));

      expect(result, Duration.zero);
    });
  });

  group('server-only active session start (Rome label as an instant)', () {
    DateTime start(String zone, DateTime workDate, String startTime) =>
        cantiereActiveStartInstant(
          workDate,
          startTime,
          BusinessTime(zone, clock: () => DateTime.utc(2026, 7, 10, 12)),
        );

    for (final zone in ['Europe/Rome', 'America/New_York']) {
      test('2026-07-10 08:00:00 is 06:00Z for business zone $zone', () {
        expect(
          start(zone, DateTime.utc(2026, 7, 10), '08:00:00'),
          DateTime.utc(2026, 7, 10, 6),
        );
      });
    }

    test('winter label uses the Rome winter offset', () {
      expect(
        start('Europe/Rome', DateTime.utc(2026, 1, 15), '08:00:00'),
        DateTime.utc(2026, 1, 15, 7),
      );
    });

    test('spring-forward gap label 02:30 resolves forward (01:30Z)', () {
      expect(
        start('Europe/Rome', DateTime.utc(2026, 3, 29), '02:30:00'),
        DateTime.utc(2026, 3, 29, 1, 30),
      );
    });

    test('autumn fold label 02:30 resolves to the later instant (01:30Z)', () {
      expect(
        start('Europe/Rome', DateTime.utc(2026, 10, 25), '02:30:00'),
        DateTime.utc(2026, 10, 25, 1, 30),
      );
    });

    test('a local-flagged workDate gives the same result', () {
      expect(
        start('Europe/Rome', DateTime(2026, 7, 10), '08:00:00'),
        DateTime.utc(2026, 7, 10, 6),
      );
    });

    for (final bad in ['', 'garbage', '25:00:00', '08:60:00']) {
      test('unparseable start "$bad" throws instead of becoming midnight', () {
        expect(
          () => start('Europe/Rome', DateTime.utc(2026, 7, 10), bad),
          throwsFormatException,
        );
      });
    }

    test(
      'cantiereActiveSessionProvider exposes the instant for a server-only log',
      () async {
        final container = ProviderContainer(
          retry: (_, _) => null,
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            activeCantiereLogProvider.overrideWith(
              () => _FakeActiveNotifier(
                CantiereWorkLogDto(
                  id: 'log-1',
                  cantiereId: 'cant-1',
                  customerId: 'cust-1',
                  workDate: DateTime.utc(2026, 7, 10),
                  startTime: '08:00:00',
                ),
              ),
            ),
            businessTimeProvider.overrideWithValue(
              BusinessTime(
                'America/New_York',
                clock: () => DateTime.utc(2026, 7, 10, 12),
              ),
            ),
          ],
        );
        addTearDown(container.dispose);
        container.listen(cantiereActiveSessionProvider, (_, _) {});
        container.listen(activeCantiereLogProvider, (_, _) {});
        await container.read(activeCantiereLogProvider.future);
        container.listen(todayCantiereEventsProvider, (_, _) {});
        await container.read(todayCantiereEventsProvider.future);

        expect(
          container.read(cantiereActiveSessionProvider)?.startTime,
          DateTime.utc(2026, 7, 10, 6),
        );
      },
    );

    test('a visit stopped here and not sent yet is not offered again from the server', () async {
      await db
          .into(db.cantierePunches)
          .insert(
            CantierePunchesCompanion.insert(
              id: 'out',
              eventTime: DateTime.utc(2026, 6, 23, 15),
              eventType: 'uscita',
            ),
          );
      final container = ProviderContainer(
        retry: (_, _) => null,
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          activeCantiereLogProvider.overrideWith(() => _FakeActiveNotifier(_activeLog())),
        ],
      );
      addTearDown(container.dispose);
      container.listen(cantiereActiveSessionProvider, (_, _) {});
      await container.read(activeCantiereLogProvider.future);
      await container.read(cantiereLatestPunchProvider.future);
      expect(container.read(cantiereActiveSessionProvider), isNull);

      await CantiereSessionRepository(db).markSynced(['out']);
      await pumpEventQueue();
      expect(container.read(cantiereActiveSessionProvider)?.cantiereId, 'cant-1');
    });

    test('a visit opened elsewhere carries its server id, and a waiting stop hides it', () async {
      final container = ProviderContainer(
        retry: (_, _) => null,
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          activeCantiereLogProvider.overrideWith(() => _FakeActiveNotifier(_activeLog())),
        ],
      );
      addTearDown(container.dispose);
      container.listen(cantiereActiveSessionProvider, (_, _) {});
      await container.read(activeCantiereLogProvider.future);
      await container.read(cantiereLatestPunchProvider.future);
      expect(container.read(cantiereActiveSessionProvider)?.workLogId, 'log-1');

      await db
          .into(db.cantierePunches)
          .insert(
            CantierePunchesCompanion.insert(
              id: 'out',
              eventTime: DateTime.utc(2026, 6, 23, 15),
              eventType: siteStopEvent,
              workLogId: const drift.Value('log-1'),
            ),
          );
      await pumpEventQueue();
      expect(container.read(cantiereActiveSessionProvider), isNull);
    });

    test(
      'a check-in left open overnight is still the active session',
      () async {
        // Recorded yesterday evening, never closed. The screen must not offer "Ingresso" again: a
        // second opener would orphan this interval, and the technician could not close it at all.
        // Drift stores a `dateTime()` column as whole seconds, so the mirrored instant is what a
        // second-precision clock would have written — compare at that precision, not to the
        // microsecond this test's own `now` happened to carry.
        final start = DateTime.now()
            .toUtc()
            .subtract(const Duration(hours: 14))
            .copyWith(millisecond: 0, microsecond: 0);
        await CantiereSessionRepository(db).addEvent(
          id: 'overnight-in',
          eventTime: start,
          eventType: 'ingresso',
          cantiereId: 'cant-9',
          customerId: 'cust-9',
        );

        final container = ProviderContainer(
          retry: (_, _) => null,
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            activeCantiereLogProvider.overrideWith(
              () => _FakeActiveNotifier(null),
            ),
            // Nothing local is "today", which is exactly the case a day-scoped derivation got wrong.
            todayCantiereEventsProvider.overrideWith(
              (ref) => Stream.value(const <CantierePunche>[]),
            ),
          ],
        );
        addTearDown(container.dispose);
        container.listen(cantiereActiveSessionProvider, (_, _) {});
        container.listen(activeCantiereLogProvider, (_, _) {});
        await container.read(activeCantiereLogProvider.future);
        container.listen(cantiereLatestPunchProvider, (_, _) {});
        await container.read(cantiereLatestPunchProvider.future);

        final session = container.read(cantiereActiveSessionProvider);
        expect(session?.cantiereId, 'cant-9');
        expect(session?.pendingSync, isTrue);
        expect(session?.startTime.toUtc(), start);
      },
    );
  });

  group('B6 clock-in', () {
    Future<void> seedCantiere() => db
        .into(db.cantieri)
        .insert(
          CantieriCompanion.insert(
            id: 'cant-1',
            tenantId: 'tenant-1',
            createdAt: DateTime.utc(2026, 1, 1),
            name: 'Cantiere Via Roma',
          ),
        );

    for (final offline in [false, true]) {
      testWidgets('records the tap time, not the time GPS answered (offline: $offline)', (
        tester,
      ) async {
        await seedCantiere();
        final api = _FakeApiClient(startShouldThrow: offline);
        final gps = _SlowLocationService();
        await tester.pumpWidget(
          _buildScreen(db: db, apiClient: api, cantiereId: 'cant-1', locationService: gps),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('Inizia timbratura'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pump(const Duration(milliseconds: 300));

        final recorded = offline
            ? (await db.select(db.cantierePunches).get()).single.eventTime.toUtc()
            : api.startedRequests.single.deviceUtc!;
        expect(gps.answeredAt.difference(recorded).inMilliseconds, greaterThanOrEqualTo(1000));

        await _teardown(tester);
      });
    }

    testWidgets('a position that never comes does not leave the screen waiting', (tester) async {
      await seedCantiere();
      await tester.pumpWidget(
        _buildScreen(
          db: db,
          apiClient: _FakeApiClient(),
          cantiereId: 'cant-1',
          locationService: _SilentLocationService(),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      await tester.tap(find.text('Inizia timbratura'));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(seconds: 31));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text('Ingresso cantiere registrato senza posizione GPS.'), findsOneWidget);
      expect(find.text('TIMBRATURA ATTIVA'), findsOneWidget);
      await _teardown(tester);
    });

    testWidgets('an online clock-in is kept on the phone under the id the server was given', (
      tester,
    ) async {
      await seedCantiere();
      final api = _FakeApiClient();
      await tester.pumpWidget(_buildScreen(db: db, apiClient: api, cantiereId: 'cant-1'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Inizia timbratura'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 300));

      final row = (await db.select(db.cantierePunches).get()).single;
      expect(row.id, api.startedRequests.single.clientId);
      expect(row.isPendingSync, isFalse);
      expect(find.text('TIMBRATURA ATTIVA'), findsOneWidget);
      await _teardown(tester);
    });

    testWidgets('leaving the screen while the clock-in is failing does not lose it', (
      tester,
    ) async {
      await seedCantiere();
      final gate = Completer<void>();
      final api = _FakeApiClient(startShouldThrow: true)..startGate = gate;
      await tester.pumpWidget(_buildScreen(db: db, apiClient: api, cantiereId: 'cant-1'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Inizia timbratura'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('TIMBRATURA ATTIVA'), findsNothing, reason: 'the server has not answered');

      tester.state<NavigatorState>(find.byType(Navigator)).pushReplacement(
        MaterialPageRoute<void>(builder: (_) => const Text('altrove')),
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      gate.complete();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 300));

      expect(tester.takeException(), isNull);
      expect((await db.select(db.cantierePunches).get()).single.eventType, 'ingresso');
      await _teardown(tester);
    });

    testWidgets('a refused clock-in leaves the form as it was, with the reason', (tester) async {
      await seedCantiere();
      final api = _FakeApiClient()..startRefusal = 403;
      await tester.pumpWidget(_buildScreen(db: db, apiClient: api, cantiereId: 'cant-1'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Inizia timbratura'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text('Non risulti assegnato a questo cantiere. Chiedi in ufficio.'), findsOneWidget);
      expect(find.text('TIMBRATURA ATTIVA'), findsNothing);
      expect(await db.select(db.cantierePunches).get(), isEmpty);
      await _teardown(tester);
    });

    Future<void> openVisit({String cantiereId = 'cant-1', DateTime? at}) => db
        .into(db.cantierePunches)
        .insert(
          CantierePunchesCompanion.insert(
            id: 'e1',
            eventTime: at ?? _businessTodayAt(0),
            eventType: 'ingresso',
            cantiereId: Value(cantiereId),
          ),
        );

    testWidgets('a site not yet downloaded is named as such, never by its id', (tester) async {
      await openVisit(cantiereId: '7f3a9c2e-site-id');
      await tester.pumpWidget(_buildScreen(db: db, apiClient: _FakeApiClient()));
      await tester.pumpAndSettle();

      expect(find.textContaining('7f3a9c2e'), findsNothing);
      expect(find.text('Cantiere non ancora scaricato'), findsOneWidget);
      await _teardown(tester);
    });

    testWidgets('an unsent punch says so in words, also when recorded yesterday', (tester) async {
      await openVisit(at: _businessTodayAt(0).subtract(const Duration(hours: 3)));
      await tester.pumpWidget(_buildScreen(db: db, apiClient: _FakeApiClient()));
      await tester.pumpAndSettle();

      expect(find.text('Non sincronizzata'), findsOneWidget);
      await _teardown(tester);
    });

    testWidgets('the running time does not schedule a frame every vsync', (tester) async {
      await openVisit();
      await tester.pumpWidget(_buildScreen(db: db, apiClient: _FakeApiClient()));
      await tester.pumpAndSettle(
        const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 5),
      );

      expect(find.text('TIMBRATURA ATTIVA'), findsOneWidget);
      expect(tester.binding.hasScheduledFrame, isFalse);
      await _teardown(tester);
    });
  });

  group('cantiereNetworkErrorMessage', () {
    DioException refusal(int status, [Object? body]) {
      final options = RequestOptions(path: '/api/cantiereworklog/start');
      return DioException(
        requestOptions: options,
        type: DioExceptionType.badResponse,
        response: Response<Object?>(requestOptions: options, statusCode: status, data: body),
      );
    }

    const alreadyOpen = 'Esiste già una sessione cantiere attiva. Chiudila prima.';

    test('says a visit is already open only when the server says so', () {
      expect(
        cantiereNetworkErrorMessage(
          refusal(400, 'You already have an active cantiere work log entry. Please end it first.'),
        ),
        alreadyOpen,
      );
      for (final body in [
        null,
        'Invalid model state',
        'Tenant context is required',
        <String, dynamic>{'title': 'Invalid request', 'detail': 'Invalid ticket state'},
      ]) {
        expect(cantiereNetworkErrorMessage(refusal(400, body)), isNot(alreadyOpen));
        expect(cantiereNetworkErrorMessage(refusal(400, body)), isNot(contains('Invalid')));
      }
    });

    test('a locked payroll period is explained in Italian', () {
      final message = cantiereNetworkErrorMessage(
        refusal(409, <String, dynamic>{
          'code': 'payroll_period_locked',
          'detail': 'The payroll period 2026-11 is locked.',
        }),
      );
      expect(message, 'Il periodo paghe è chiuso: non puoi timbrare. Chiedi in ufficio.');
    });

    test('a 404 while starting is not a missing session', () {
      final missing = refusal(404, <String, dynamic>{'code': 'not_found'});
      expect(
        cantiereNetworkErrorMessage(missing),
        'Cantiere, cliente o ticket non trovato sul server. Aggiorna i dati e riprova.',
      );
      expect(
        cantiereNetworkErrorMessage(refusal(404), closing: true),
        'Nessuna sessione cantiere attiva trovata.',
      );
    });
  });
}

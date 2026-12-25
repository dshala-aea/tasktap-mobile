// dart format width=100
import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tasktap_mobile/core/theme/app_theme.dart';
import 'package:tasktap_mobile/data/auth/session_recovery_providers.dart';
import 'package:tasktap_mobile/data/auth/unsent_work_counter.dart';
import 'package:tasktap_mobile/data/sync/connectivity_provider.dart';
import 'package:tasktap_mobile/data/timbratura/cantiere_session_repository.dart';
import 'package:tasktap_mobile/data/timbratura/cantiere_timbra_sync_service.dart';
import 'package:tasktap_mobile/data/timbratura/cantiere_worklog_api_client.dart';
import 'package:tasktap_mobile/data/local/app_database.dart';
import 'package:tasktap_mobile/data/sync/sync_service.dart' show appDatabaseProvider;
import 'package:tasktap_mobile/data/timbratura/work_session_repository.dart';
import 'package:tasktap_mobile/features/altro/sync_queue_screen.dart';

void main() {
  late AppDatabase db;
  late WorkSessionRepository repo;

  late _FakeFlusher flusher;
  late _FakeCantiereSync cantiere;
  late bool online;
  late ConnectivityNotifier Function() connectivity;
  CantiereTimbraSyncService? siteSync;
  late Future<int> Function() voiceCount;

  setUp(() {
    flusher = _FakeFlusher();
    cantiere = _FakeCantiereSync();
    online = true;
    connectivity = () => _FakeConnectivity(online);
    siteSync = null;
    voiceCount = () async => 0;
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    db = AppDatabase(NativeDatabase.memory());
    repo = WorkSessionRepository(db);
  });
  tearDown(() => db.close());

  Future<void> pump(WidgetTester tester) async {
    await tester.pumpWidget(
      ProviderScope(retry: (_, _) => null, 
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          unsentWorkCounterProvider.overrideWithValue(
            UnsentWorkCounter(db: db, countVoiceRecordings: voiceCount),
          ),
          connectivityProvider.overrideWith(connectivity),
          unsentWorkFlusherProvider.overrideWithValue(flusher),
          cantiereTimbraSyncServiceProvider.overrideWithValue(siteSync ?? cantiere),
        ],
        child: MaterialApp(theme: buildAppTheme(), home: const SyncQueueScreen()),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// Unmounts the screen so Drift's zero-duration stream timers are flushed (same as the timbra
  /// screen tests).
  Future<void> unmount(WidgetTester tester) async {
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    for (var i = 0; i < 5; i++) {
      await tester.pump(Duration.zero);
    }
  }

  final t0 = DateTime.utc(2026, 11, 6, 8, 11);

  Future<void> seed() async {
    await repo.addEvent(id: 'in', eventTime: t0, eventType: 'ingresso');
    await repo.addEvent(
      id: 'pausa',
      eventTime: t0.add(const Duration(minutes: 7)),
      eventType: 'pausa',
    );
    await repo.addEvent(
      id: 'old',
      eventTime: t0.subtract(const Duration(days: 1)),
      eventType: 'ingresso',
    );
    await repo.markSyncFailed('old');
  }

  testWidgets('empty state', (tester) async {
    await pump(tester);
    expect(find.text('Niente in attesa di invio'), findsOneWidget);
    await unmount(tester);
  });

  testWidgets('lists pending and refused items with their state', (tester) async {
    await seed();
    await pump(tester);
    expect(find.text('in attesa'), findsNWidgets(2));
    expect(find.text('rifiutata: non viene rinviata, avvisa l\'ufficio'), findsOneWidget);
    expect(find.text('Riprova ora'), findsOneWidget);
    await unmount(tester);
  });

  testWidgets('delete asks for confirmation and removes the newest pending item', (tester) async {
    await seed();
    await pump(tester);
    await tester.tap(find.byTooltip(RegExp(r'^Elimina Pausa')));
    await tester.pumpAndSettle();
    expect(find.text('Eliminare la timbratura?'), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, 'Elimina'));
    await tester.pumpAndSettle();

    expect(find.byTooltip(RegExp(r'^Elimina Pausa')), findsNothing);
    final rows = await db.select(db.workSessions).get();
    expect(rows.map((r) => r.id), isNot(contains('pausa')));
    await unmount(tester);
  });

  testWidgets('cancelling the confirmation keeps the item', (tester) async {
    await seed();
    await pump(tester);
    await tester.tap(find.byTooltip(RegExp(r'^Elimina Pausa')));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, 'Annulla'));
    await tester.pumpAndSettle();

    expect(find.byTooltip(RegExp(r'^Elimina Pausa')), findsOneWidget);
    expect((await db.select(db.workSessions).get()).map((r) => r.id), contains('pausa'));
    await unmount(tester);
  });

  testWidgets('a pending opener with later pending events is refused, not deleted', (tester) async {
    await seed();
    await pump(tester);
    await tester.tap(find.byTooltip(RegExp(r'^Elimina Inizio turno')).last);
    await tester.pumpAndSettle();

    expect(find.text('Eliminare la timbratura?'), findsNothing);
    expect(find.textContaining('Elimina prima le timbrature successive'), findsOneWidget);
    expect((await db.select(db.workSessions).get()).map((r) => r.id), contains('in'));
    await unmount(tester);
  });

  Future<void> seedTicket() async {
    await db
        .into(db.pendingTickets)
        .insert(
          PendingTicketsCompanion.insert(
            id: 't1',
            createdAt: t0,
            title: 'Caldaia',
            customerId: 'c',
            locationId: 'l',
            statusId: 1,
            typeId: 1,
            state: const Value('failed'),
          ),
        );
  }

  Future<void> seedQueues() async {
    await seedTicket();
    await db
        .into(db.cantierePunches)
        .insert(
          CantierePunchesCompanion.insert(id: 'c1', eventTime: t0, eventType: 'ingresso'),
        );
  }

  Future<void> retry(WidgetTester tester) async {
    await tester.tap(find.text('Riprova ora'));
    await tester.pumpAndSettle();
  }

  testWidgets('lists the queues beyond personal punches, with their state', (tester) async {
    voiceCount = () async => 2;
    await seedQueues();
    await pump(tester);

    expect(find.text('Niente in attesa di invio'), findsNothing);
    expect(find.text('Ticket'), findsOneWidget);
    expect(find.text('1 non inviato'), findsOneWidget);
    expect(find.text('Timbrature cantiere'), findsOneWidget);
    expect(find.text('1 in coda'), findsOneWidget);
    expect(find.text('Registrazioni vocali'), findsOneWidget);
    await unmount(tester);
  });

  testWidgets('a retry that sends nothing says what is left, never success', (tester) async {
    await seedQueues();
    await pump(tester);
    await retry(tester);

    expect(flusher.calls, 1);
    expect(cantiere.manualCalls, 1, reason: 'refused site punches are released only by a manual run');
    expect(flusher.includedSite, isFalse, reason: 'a second site run would send what was held');
    expect(find.text('Sincronizzazione eseguita'), findsNothing);
    expect(
      find.text('Non tutto è partito: 1 in coda, 1 non inviato. Restano sul telefono.'),
      findsOneWidget,
    );
    await unmount(tester);
  });

  testWidgets('a retry that empties the queues says so', (tester) async {
    await seedQueues();
    flusher.onFlush = () async {
      await db.delete(db.pendingTickets).go();
      await db.delete(db.cantierePunches).go();
    };
    await pump(tester);
    await retry(tester);

    expect(find.text('Tutto inviato.'), findsOneWidget);
    expect(find.text('Niente in attesa di invio'), findsOneWidget);
    await unmount(tester);
  });

  testWidgets('refused personal punches alone offer no retry, since none would send them', (
    tester,
  ) async {
    await repo.addEvent(id: 'in', eventTime: t0, eventType: 'ingresso');
    await repo.markSyncFailed('in');
    await pump(tester);

    expect(find.text('rifiutata: non viene rinviata, avvisa l\'ufficio'), findsOneWidget);
    expect(find.text('Riprova ora'), findsNothing);
    await unmount(tester);
  });

  testWidgets('a refused site clock-out with no clock-in is left to the office', (tester) async {
    final api = _RecordingSiteApi();
    siteSync = CantiereTimbraSyncService(repo: CantiereSessionRepository(db), apiClient: api);
    await db
        .into(db.cantierePunches)
        .insert(
          CantierePunchesCompanion.insert(
            id: 'out',
            eventTime: t0,
            eventType: 'uscita',
            syncError: const Value('rifiutata'),
          ),
        );
    await seedTicket();
    await pump(tester);

    expect(find.text('Uscite cantiere senza ingresso'), findsOneWidget);
    expect(find.text('Timbrature cantiere'), findsNothing);
    await retry(tester);

    expect(api.ended, 0);
    expect((await db.select(db.cantierePunches).get()).single.syncError, 'rifiutata');
    expect(find.textContaining('avvisa l\'ufficio.'), findsOneWidget);
    await unmount(tester);
  });

  testWidgets('a refused stop of a visit opened elsewhere is listed and sent again', (tester) async {
    final api = _RecordingSiteApi();
    siteSync = CantiereTimbraSyncService(repo: CantiereSessionRepository(db), apiClient: api);
    await db
        .into(db.cantierePunches)
        .insert(
          CantierePunchesCompanion.insert(
            id: 'out',
            eventTime: t0,
            eventType: siteStopEvent,
            workLogId: const Value('theirs'),
            syncError: const Value('rifiutata'),
          ),
        );
    await pump(tester);

    expect(find.text('Timbrature cantiere'), findsOneWidget);
    expect(find.text('1 non inviato'), findsOneWidget);
    expect(find.text('Uscite cantiere senza ingresso'), findsNothing);
    await retry(tester);

    expect(api.ended, 1);
    expect((await db.select(db.cantierePunches).get()).single.isPendingSync, isFalse);
    expect(find.text('Tutto inviato.'), findsOneWidget);
    await unmount(tester);
  });

  testWidgets('a connectivity reading that fails does not stop the send', (tester) async {
    connectivity = () => _BrokenConnectivity();
    await seedQueues();
    await pump(tester);
    await retry(tester);

    expect(flusher.calls, 1);
    await unmount(tester);
  });

  testWidgets('a punch the retry gets refused is not reported as sent', (tester) async {
    await repo.addEvent(id: 'in', eventTime: t0, eventType: 'ingresso');
    flusher.onFlush = () => repo.markSyncFailed('in');
    await pump(tester);
    await retry(tester);

    expect(find.text('Tutto inviato.'), findsNothing);
    expect(
      find.text('Coda inviata. 1 timbratura rifiutata non viene rinviata: avvisa l\'ufficio.'),
      findsOneWidget,
    );
    await unmount(tester);
  });

  testWidgets('a retry while reported offline still tries, and says there is no connection', (tester) async {
    online = false;
    await seedQueues();
    await pump(tester);
    await retry(tester);

    expect(flusher.calls, 1);
    expect(find.text('Nessuna connessione: tutto resta sul telefono.'), findsOneWidget);
    await unmount(tester);
  });

  testWidgets('a queue that cannot be counted is not shown as empty', (tester) async {
    voiceCount = () async => throw StateError('no documents directory');
    await pump(tester);

    expect(find.text('Niente in attesa di invio'), findsNothing);
    expect(find.text('Impossibile controllare tutta la coda.'), findsOneWidget);
    expect(find.text('Riprova ora'), findsOneWidget);
    await unmount(tester);
  });
}

class _FakeFlusher extends Fake implements UnsentWorkFlusher {
  int calls = 0;
  bool? includedSite;
  Future<void> Function()? onFlush;

  @override
  Future<void> flush({bool includeSite = true}) async {
    includedSite = includeSite;
    calls++;
    await onFlush?.call();
  }
}

class _FakeCantiereSync extends Fake implements CantiereTimbraSyncService {
  int manualCalls = 0;

  @override
  Future<void> syncNow({bool manual = false}) async {
    if (manual) manualCalls++;
  }

  @override
  Future<List<CantierePunche>> heldForOffice() async => [];
}

class _RecordingSiteApi extends Fake implements CantiereWorklogApiClient {
  int ended = 0;

  @override
  Future<List<CantiereWorkLogDto>> getActive() async => [];

  @override
  Future<EndCantiereResult> endCantiere([EndCantiereRequest? request]) async {
    ended++;
    return const EndCantiereResult();
  }
}

class _BrokenConnectivity extends ConnectivityNotifier {
  @override
  Future<bool> build() async => throw StateError('no connectivity plugin');
}

class _FakeConnectivity extends ConnectivityNotifier {
  _FakeConnectivity(this._value);
  final bool _value;

  @override
  Future<bool> build() async => _value;
}

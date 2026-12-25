// Unit tests for CantiereTimbraSyncService. Mirrors timbra_sync_service_test.dart's coverage.
//
// Uses fakes for ICantiereSessionRepository and CantiereWorklogApiClient. No network calls.

import 'dart:async';

import 'package:dio/dio.dart';
import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tasktap_mobile/core/time/business_time.dart';
import 'package:tasktap_mobile/data/local/app_database.dart';
import 'package:tasktap_mobile/data/timbratura/cantiere_session_assembler.dart';
import 'package:tasktap_mobile/data/timbratura/cantiere_session_repository.dart';
import 'package:tasktap_mobile/data/timbratura/cantiere_timbra_sync_service.dart';
import 'package:tasktap_mobile/data/timbratura/cantiere_worklog_api_client.dart';

// ── Fake repo ─────────────────────────────────────────────────────────────────

class _FakeRepo implements ICantiereSessionRepository {
  final List<CantierePunche> events;

  /// Pending rows that are NOT in [events] — i.e. a backlog from an earlier business day. The real
  /// repository's `getPendingEvents()` is day-agnostic; this models that.
  final List<CantierePunche> pendingBeyondToday;
  final List<String> markedSynced = [];
  final Map<String, String?> syncErrors = {};

  _FakeRepo(this.events, {this.pendingBeyondToday = const []});

  @override
  Future<void> addEvent({
    required String id,
    required DateTime eventTime,
    required String eventType,
    String? cantiereId,
    String? customerId,
    String? ticketId,
    String? description,
    double? latitude,
    double? longitude,
    String? safetyNotes,
    double? departureLatitude,
    double? departureLongitude,
    String? workOrderNumber,
    String? equipmentUsed,
    int? teamSize,
    String? weatherConditions,
    String? workLogId,
  }) async {}

  @override
  Future<void> amendStop(
    String id, {
    String? workLogId,
    String? description,
    String? safetyNotes,
  }) async {}

  @override
  Stream<List<CantierePunche>> watchTodayEvents() => Stream.value(events);

  /// The screen's "is a session open" read — the latest punch of the whole log. This fake holds
  /// one day's events, so its last row is that punch.
  @override
  Stream<CantierePunche?> watchLatestPunch() =>
      Stream.value(events.isEmpty ? null : events.last);

  @override
  Future<CantierePunche?> getLatestPunch() async =>
      events.where((e) => e.notes != cantiereReconciledOrphanMarker).lastOrNull;

  @override
  Future<CantierePunche?> getOpenerOf(CantierePunche close) async {
    final before = events
        .where((e) => e.id != close.id && !e.eventTime.isAfter(close.eventTime))
        .lastOrNull;
    if (before == null || before.eventType != 'ingresso') return null;
    return before.notes == cantiereReconciledOrphanMarker ? null : before;
  }

  @override
  Future<void> deleteEvents(List<String> ids) async =>
      events.removeWhere((e) => ids.contains(e.id));

  @override
  Future<void> setPosition(
    String id, {
    required double latitude,
    required double longitude,
  }) async {}

  @override
  Future<List<CantierePunche>> getTodayEvents() async => events;

  @override
  Future<List<CantierePunche>> getPendingEvents() async =>
      [...events.where((e) => e.isPendingSync), ...pendingBeyondToday];

  // Not exercised by these tests (the sync never asks); implemented off the same assembler the
  // real repository uses so the fake stays a faithful stand-in for the interface.
  @override
  Future<List<CantiereWorkInterval>> getClosedIntervalsFor(String cantiereId) async => [
    for (final i in assembleCantiereIntervals(events))
      if (i.cantiereId == cantiereId && i.endTime != null) i,
  ];

  @override
  Future<List<String>> getClosedIntervalClientIds(String cantiereId) async =>
      [for (final i in await getClosedIntervalsFor(cantiereId)) i.clientId];

  @override
  Future<int> getPendingCount() async => (await getPendingEvents())
      .where((e) => e.notes != cantiereReconciledOrphanMarker)
      .length;

  @override
  Future<void> markSynced(List<String> ids) async {
    markedSynced.addAll(ids);
  }

  @override
  Future<void> markOverruled(String id, String serverEnd) async => markSynced([id]);

  @override
  Future<void> markSyncError(String id, String? message) async {
    syncErrors[id] = message;
    final i = events.indexWhere((e) => e.id == id);
    if (i == -1) return;
    final e = events[i];
    events[i] = CantierePunche(
      id: e.id,
      eventTime: e.eventTime,
      eventType: e.eventType,
      cantiereId: e.cantiereId,
      customerId: e.customerId,
      ticketId: e.ticketId,
      description: e.description,
      latitude: e.latitude,
      longitude: e.longitude,
      safetyNotes: e.safetyNotes,
      departureLatitude: e.departureLatitude,
      departureLongitude: e.departureLongitude,
      notes: e.notes,
      isPendingSync: e.isPendingSync,
      syncError: message,
    );
  }

  @override
  Future<void> markReconciledOrphan(String id) async {}

  @override
  Future<void> clearToday() async {}
}

/// [_FakeRepo] with synced rows leaving the queue, as they do in the real repository.
class _Draining extends _FakeRepo {
  _Draining(_FakeRepo source) : super(source.events);

  @override
  Future<void> markSynced(List<String> ids) async {
    await super.markSynced(ids);
    events.removeWhere((e) => ids.contains(e.id));
  }
}

// ── Fake API client ───────────────────────────────────────────────────────────

class _FakeApiClient extends CantiereWorklogApiClient {
  _FakeApiClient() : super(Dio(), currentUserId: () async => 'me');

  final List<List<CantiereMobileSessionDto>> calls = [];
  bool shouldThrow = false;

  /// Closes drained through the online `end` route — the orphan-close path. A normal pair must
  /// never appear here: those belong to the batch.
  final List<EndCantiereRequest> endedCalls = [];
  Object? endErrorToThrow;
  Completer<void>? endGate;

  /// What the server has open: a visit begun before anything here.
  List<CantiereWorkLogDto> active = [
    CantiereWorkLogDto(
      id: 'open',
      userId: 'me',
      cantiereId: 'cant-1',
      customerId: 'u',
      workDate: DateTime.utc(2020),
      startTime: '08:00:00',
    ),
  ];

  @override
  Future<List<CantiereWorkLogDto>> getActive() async => active;

  /// What reached the server, in order.
  final List<String> ops = [];

  /// A customer whose sessions the server refuses.
  String? refuseCustomer;

  /// When set, [upsertSessions] throws exactly this instead of [shouldThrow]'s generic exception —
  /// for the classification tests, which need a real server answer.
  Object? errorToThrow;

  /// What the server would echo per session: the gap it judged a disagreement, or null.
  int? clockDisagreementSeconds;

  @override
  Future<EndCantiereResult> endCantiere([EndCantiereRequest? request]) async {
    if (endErrorToThrow != null) throw endErrorToThrow!;
    await endGate?.future;
    ops.add('end');
    endedCalls.add(request ?? const EndCantiereRequest());
    return const EndCantiereResult();
  }

  @override
  Future<List<CantiereMobileSessionResult>> upsertSessions(
    List<CantiereMobileSessionDto> sessions,
  ) async {
    if (errorToThrow != null) throw errorToThrow!;
    if (shouldThrow) throw Exception('Network error');
    if (sessions.any((s) => s.customerId == refuseCustomer)) throw _serverRefusal(409);
    calls.add(List.of(sessions));
    ops.add('upsert ${sessions.map((s) => s.clientId).join(',')}');
    return sessions
        .map(
          (s) => CantiereMobileSessionResult(
            clientId: s.clientId,
            cantiereWorkLogId: 'wl-${s.clientId}',
            startTime: s.startTime,
            endTime: s.endTime == null ? null : _serverLabel(s.endTime!),
            isActive: s.endTime == null,
            clockDisagreementSeconds: clockDisagreementSeconds,
          ),
        )
        .toList();
  }
}

/// The server answers times as Rome wall-clock on a bare date, not as instants.
DateTime _serverLabel(DateTime instant) {
  final (date, time) = BusinessTime.fallback().legacyLabelOf(instant);
  return date.add(time);
}

// ── Helpers ───────────────────────────────────────────────────────────────────

CantierePunche _cp(
  String id,
  String type,
  DateTime time, {
  String? cantiereId,
  String? customerId,
  String? ticketId,
  String? notes,
  String? description,
  String? safetyNotes,
  double? departureLatitude,
  double? departureLongitude,
  String? workOrderNumber,
  String? equipmentUsed,
  int? teamSize,
  String? weatherConditions,
}) => CantierePunche(
  id: id,
  eventType: type,
  eventTime: time,
  isPendingSync: true,
  cantiereId: cantiereId,
  customerId: customerId,
  ticketId: ticketId,
  notes: notes,
  description: description,
  safetyNotes: safetyNotes,
  departureLatitude: departureLatitude,
  departureLongitude: departureLongitude,
  workOrderNumber: workOrderNumber,
  equipmentUsed: equipmentUsed,
  teamSize: teamSize,
  weatherConditions: weatherConditions,
);

void main() {
  group('manual retry and overlapping runs', () {
    final t = DateTime.now().toUtc().subtract(const Duration(minutes: 30));
    DateTime at(int minutes) => t.add(Duration(minutes: minutes));

    CantierePunche held(CantierePunche e) => e.copyWith(syncError: const Value('rifiutata'));

    test('a refused clock-out with no clock-in is never released or sent', () async {
      // Sent without a time or an id, it would close whatever visit is open now.
      final repo = _FakeRepo([held(_cp('out', 'uscita', at(0)))]);
      final api = _FakeApiClient();
      final service = CantiereTimbraSyncService(repo: repo, apiClient: api);

      await service.syncNow(manual: true);
      await service.syncNow();

      expect(api.endedCalls, isEmpty);
      expect(repo.events.single.syncError, 'rifiutata');
      expect((await service.heldForOffice()).map((e) => e.id), ['out']);
    });

    DioException noSignal() => DioException(
      requestOptions: RequestOptions(path: '/api/cantiereworklog/end'),
      type: DioExceptionType.connectionError,
    );

    var now = DateTime.now();
    CantiereTimbraSyncService clocked(ICantiereSessionRepository repo, _FakeApiClient api) =>
        CantiereTimbraSyncService(repo: repo, apiClient: api, clock: () => now);

    test('after a manual retry offline, the next automatic sync still sends a close', () async {
      final repo = _FakeRepo([_cp('out', 'uscita', at(0))]);
      final api = _FakeApiClient()..endErrorToThrow = noSignal();
      final service = clocked(repo, api);
      await service.syncNow();

      await service.syncNow(manual: true);
      expect(repo.events.single.syncError, isNull);

      api.endErrorToThrow = null;
      now = now.add(const Duration(hours: 1));
      await service.syncNow();

      expect(api.endedCalls, hasLength(1));
      expect(repo.markedSynced, ['out']);
    });

    test('while a close waits, a manual retry leaves the whole site queue alone', () async {
      // Anything sent now could open a visit that the old close would then end.
      final repo = _FakeRepo([_cp('lone', 'uscita', at(0))]);
      final api = _FakeApiClient()..endErrorToThrow = noSignal();
      final service = clocked(_Draining(repo), api);
      await service.syncNow();
      repo.events.add(_cp('in', 'ingresso', at(5), cantiereId: 'c', customerId: 'u'));

      api.endErrorToThrow = null;
      await service.syncNow(manual: true);
      await service.syncNow(manual: true);
      expect(api.ops, isEmpty);
      expect(repo.syncErrors, isEmpty);

      now = now.add(const Duration(hours: 1));
      await service.syncNow();

      expect(api.ops, ['end', 'upsert in']);
    });

    // Two business days; the server refuses the older one.
    List<CantierePunche> twoDays() => [
      _cp('in1', 'ingresso', at(-3000), cantiereId: 'c', customerId: 'bad'),
      _cp('out1', 'uscita', at(-2990)),
      _cp('in2', 'ingresso', at(0), cantiereId: 'c', customerId: 'u'),
    ];

    test('in a manual retry a refused day does not stop the later ones', () async {
      final repo = _FakeRepo(twoDays());
      final api = _FakeApiClient()..refuseCustomer = 'bad';

      await clocked(repo, api).syncNow(manual: true);

      expect(api.ops, ['upsert in2']);
      expect(repo.syncErrors.keys, ['in1', 'out1']);
    });

    test('an automatic run still stops at a refused day', () async {
      final api = _FakeApiClient()..refuseCustomer = 'bad';

      await clocked(_FakeRepo(twoDays()), api).syncNow();

      expect(api.ops, isEmpty);
    });

    test('a later day waits if the refused one still has a close to send', () async {
      // The first close is refused; the second would go later and end the newer visit.
      final repo = _FakeRepo([
        _cp('a', 'uscita', at(-3000)),
        _cp('b', 'uscita', at(-2990)),
        _cp('in2', 'ingresso', at(0), cantiereId: 'c', customerId: 'u'),
      ]);
      final api = _FakeApiClient()..endErrorToThrow = _serverRefusal(409);

      await clocked(repo, api).syncNow(manual: true);

      expect(api.ops, isEmpty);
    });

    test('a refused lone close does not stop the later days of a manual retry', () async {
      final repo = _FakeRepo([
        _cp('a', 'uscita', at(-3000)),
        _cp('in2', 'ingresso', at(0), cantiereId: 'c', customerId: 'u'),
      ]);
      final api = _FakeApiClient()..endErrorToThrow = _serverRefusal(409);

      await clocked(repo, api).syncNow(manual: true);

      expect(api.ops, ['upsert in2']);
    });

    test('one never held is still sent by a manual retry', () async {
      final repo = _FakeRepo([_cp('out', 'uscita', at(0))]);
      final api = _FakeApiClient();

      await CantiereTimbraSyncService(repo: repo, apiClient: api).syncNow(manual: true);

      expect(api.endedCalls, hasLength(1));
    });

    test('it does not hold back a later visit of the same day', () async {
      final repo = _FakeRepo([
        held(_cp('out', 'uscita', at(0))),
        _cp('in2', 'ingresso', at(5), cantiereId: 'c', customerId: 'u'),
        _cp('out2', 'uscita', at(10)),
      ]);
      final api = _FakeApiClient();

      await CantiereTimbraSyncService(repo: repo, apiClient: api).syncNow(manual: true);

      expect(api.endedCalls, isEmpty);
      expect(api.calls.single.single.clientId, 'in2');
      expect(repo.markedSynced, ['in2', 'out2']);
    });

    test('a refused visit that has its clock-in is still released', () async {
      final repo = _FakeRepo([
        held(_cp('in', 'ingresso', at(0), cantiereId: 'c', customerId: 'u')),
        held(_cp('out', 'uscita', at(5))),
      ]);
      final api = _FakeApiClient();

      await CantiereTimbraSyncService(repo: repo, apiClient: api).syncNow(manual: true);

      expect(repo.markedSynced, ['in', 'out']);
    });

    test('a second call while sending waits for the run, and closes only once', () async {
      final repo = _FakeRepo([_cp('out', 'uscita', at(0))]);
      final api = _FakeApiClient()..endGate = Completer<void>();
      final service = CantiereTimbraSyncService(repo: _Draining(repo), apiClient: api);

      final first = service.syncNow();
      await pumpEventQueue();
      var secondDone = false;
      final second = service.syncNow(manual: true).then((_) => secondDone = true);
      await pumpEventQueue();
      expect(secondDone, isFalse);

      api.endGate!.complete();
      await Future.wait([first, second]);
      expect(api.endedCalls, hasLength(1));
    });

    test('a manual request made during an automatic run is not lost', () async {
      final repo = _FakeRepo([
        _cp('out', 'uscita', at(0)),
        held(_cp('in', 'ingresso', at(5), cantiereId: 'c', customerId: 'u')),
        held(_cp('out2', 'uscita', at(10))),
      ]);
      final api = _FakeApiClient()..endGate = Completer<void>();
      final service = CantiereTimbraSyncService(repo: _Draining(repo), apiClient: api);

      final automatic = service.syncNow();
      await pumpEventQueue();
      final manual = service.syncNow(manual: true);
      api.endGate!.complete();
      await Future.wait([automatic, manual]);

      expect(api.calls.single.single.clientId, 'in');
    });

    test('a refused batch does not mark the clock-out already delivered before it', () async {
      final repo = _FakeRepo([
        _cp('out', 'uscita', at(0)),
        _cp('in', 'ingresso', at(5), cantiereId: 'c', customerId: 'u'),
      ]);
      final api = _FakeApiClient()..errorToThrow = _serverRefusal(409);

      await CantiereTimbraSyncService(repo: repo, apiClient: api).syncNow();

      expect(repo.markedSynced, ['out']);
      expect(repo.syncErrors.keys, ['in']);
    });

    test('the real repository keeps a sync error off a row the server already has', () async {
      driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = CantiereSessionRepository(db);
      await repo.addEvent(id: 'out', eventTime: at(0), eventType: 'uscita');
      await repo.markSynced(['out']);

      await repo.markSyncError('out', 'rifiutata');

      expect((await db.select(db.cantierePunches).get()).single.syncError, isNull);
    });
  });

  group('CantiereTimbraSyncService.syncNow', () {
    test('no events → no API call', () async {
      final repo = _FakeRepo([]);
      final api = _FakeApiClient();
      final svc = CantiereTimbraSyncService(repo: repo, apiClient: api);

      await svc.syncNow();

      expect(api.calls, isEmpty);
      expect(repo.markedSynced, isEmpty);
    });

    test('ingresso → uscita: calls upsertSessions with one interval', () async {
      final t1 = DateTime.utc(2026, 6, 23, 8);
      final t2 = DateTime.utc(2026, 6, 23, 17);
      final events = [
        _cp('id-1', 'ingresso', t1, cantiereId: 'cant-1', customerId: 'cust-1'),
        _cp('id-2', 'uscita', t2),
      ];
      final repo = _FakeRepo(events);
      final api = _FakeApiClient();
      final svc = CantiereTimbraSyncService(repo: repo, apiClient: api);

      await svc.syncNow();

      expect(api.calls.length, 1);
      final dtos = api.calls[0];
      expect(dtos.length, 1);
      expect(dtos[0].clientId, 'id-1');
      expect(dtos[0].cantiereId, 'cant-1');
      expect(dtos[0].customerId, 'cust-1');
      expect(dtos[0].startTime, t1);
      expect(dtos[0].endTime, t2);
    });

    test('hands the server\'s clock-disagreement answer to the caller, once per batch', () async {
      final t1 = DateTime.utc(2026, 6, 23, 8);
      final t2 = DateTime.utc(2026, 6, 23, 17);
      final events = [
        _cp('id-1', 'ingresso', t1, cantiereId: 'cant-1', customerId: 'cust-1'),
        _cp('id-2', 'uscita', t2),
      ];
      final repo = _FakeRepo(events);
      final api = _FakeApiClient()..clockDisagreementSeconds = 720;
      final reported = <int>[];
      final svc = CantiereTimbraSyncService(
        repo: repo,
        apiClient: api,
        onClockDisagreement: reported.add,
      );

      await svc.syncNow();

      // One report, not one per session: every session carried the same send-time reading.
      expect(reported, [720]);
    });

    test('says nothing when the server judged the drift ordinary', () async {
      final t1 = DateTime.utc(2026, 6, 23, 8);
      final events = [_cp('id-1', 'ingresso', t1, cantiereId: 'cant-1', customerId: 'cust-1')];
      final repo = _FakeRepo(events);
      // Null is what the server answers for ordinary drift, a client with no clock, and an older
      // backend alike — the service must not invent a gap of its own.
      final api = _FakeApiClient();
      final reported = <int>[];
      final svc = CantiereTimbraSyncService(
        repo: repo,
        apiClient: api,
        onClockDisagreement: reported.add,
      );

      await svc.syncNow();

      expect(reported, isEmpty);
    });

    test('markSynced receives both event ids', () async {
      final t1 = DateTime.utc(2026, 6, 23, 8);
      final t2 = DateTime.utc(2026, 6, 23, 17);
      final events = [
        _cp('id-1', 'ingresso', t1, cantiereId: 'cant-1', customerId: 'cust-1'),
        _cp('id-2', 'uscita', t2),
      ];
      final repo = _FakeRepo(events);
      final api = _FakeApiClient();
      final svc = CantiereTimbraSyncService(repo: repo, apiClient: api);

      await svc.syncNow();

      expect(repo.markedSynced, containsAll(['id-1', 'id-2']));
    });

    /// The clock-out screen's fields must survive the queue. Sending the interval without them
    /// makes an offline clock-out a poorer record than the same visit closed with signal, and the
    /// safety note is the one field on that screen a compliance audit actually asks for.
    test('the clock-out fields ride on the closing DTO', () async {
      final t1 = DateTime.utc(2026, 6, 23, 8);
      final t2 = DateTime.utc(2026, 6, 23, 17);
      final events = [
        _cp('id-1', 'ingresso', t1, cantiereId: 'cant-1', customerId: 'cust-1'),
        _cp(
          'id-2',
          'uscita',
          t2,
          safetyNotes: 'area recintata',
          departureLatitude: 45.4660,
          departureLongitude: 9.1880,
        ),
      ];
      final repo = _FakeRepo(events);
      final api = _FakeApiClient();
      final svc = CantiereTimbraSyncService(repo: repo, apiClient: api);

      await svc.syncNow();

      final dto = api.calls[0][0];
      expect(dto.endTime, t2);
      expect(dto.safetyNotes, 'area recintata');
      expect(dto.departureLatitude, 45.4660);
      expect(dto.departureLongitude, 9.1880);
    });

    /// The clock-in half of the same rule: a technician who clocked in with no signal used to
    /// arrive at the office with no work order, no equipment, no crew size and no weather — the
    /// fields the job is priced from.
    test('the clock-in fields ride on the opening DTO', () async {
      final t1 = DateTime.utc(2026, 6, 23, 8);
      final t2 = DateTime.utc(2026, 6, 23, 17);
      final events = [
        _cp(
          'id-1',
          'ingresso',
          t1,
          cantiereId: 'cant-1',
          customerId: 'cust-1',
          workOrderNumber: 'OL-2026-118',
          equipmentUsed: 'piattaforma aerea',
          teamSize: 3,
          weatherConditions: 'pioggia leggera',
        ),
        _cp('id-2', 'uscita', t2),
      ];
      final repo = _FakeRepo(events);
      final api = _FakeApiClient();
      final svc = CantiereTimbraSyncService(repo: repo, apiClient: api);

      await svc.syncNow();

      final dto = api.calls[0][0];
      expect(dto.workOrderNumber, 'OL-2026-118');
      expect(dto.equipmentUsed, 'piattaforma aerea');
      expect(dto.teamSize, 3);
      expect(dto.weatherConditions, 'pioggia leggera');
      // ...and on the wire, where the server reads them.
      final json = dto.toJson();
      expect(json['workOrderNumber'], 'OL-2026-118');
      expect(json['teamSize'], 3);
    });

    group('a close whose clock-in happened online', () {
      final t1 = DateTime.utc(2026, 6, 23, 8);
      final t2 = DateTime.utc(2026, 6, 23, 17);

      /// Clocked in through the online `start` route (no local row), clocked out with no signal.
      /// The server's visit has no key here, so the batch cannot carry it: upserting would open a
      /// second, empty shift. The row used to stay pending forever while the server kept the visit
      /// open.
      test('is closed through the online end route, not the batch', () async {
        final events = [
          _cp(
            'id-close',
            'uscita',
            t2,
            description: 'finito',
            safetyNotes: 'area recintata',
            departureLatitude: 45.4660,
            departureLongitude: 9.1880,
          ),
        ];
        final repo = _FakeRepo(events);
        final api = _FakeApiClient();
        final svc = CantiereTimbraSyncService(repo: repo, apiClient: api);

        await svc.syncNow();

        expect(api.calls, isEmpty, reason: 'the batch has no opener to pair this close with');
        expect(api.endedCalls.length, 1);
        final ended = api.endedCalls.single;
        expect(ended.description, 'finito');
        expect(ended.safetyNotes, 'area recintata');
        expect(ended.departureLatitude, 45.4660);
        expect(ended.workLogId, 'open');
        expect(ended.deviceUtc, t2);
        expect(repo.markedSynced, contains('id-close'));
        expect(repo.syncErrors['id-close'], isNull);
      });

      /// The visit is named, so a 404 is not "nothing left open": it closed nothing.
      test('a 404 from the end route is held for the office', () async {
        final api = _FakeApiClient()
          ..endErrorToThrow = DioException(
            requestOptions: RequestOptions(path: '/api/cantiereworklog/end'),
            type: DioExceptionType.badResponse,
            response: Response<dynamic>(
              requestOptions: RequestOptions(path: '/api/cantiereworklog/end'),
              statusCode: 404,
            ),
          );
        final repo = _FakeRepo([_cp('id-close', 'uscita', t2)]);
        final svc = CantiereTimbraSyncService(repo: repo, apiClient: api);

        await svc.syncNow();

        expect(repo.markedSynced, isEmpty);
        expect(repo.syncErrors['id-close'], siteVisitUnknownMessage);
      });

      /// Someone who can approve hours can be answered with everybody's visits. Closing one of a
      /// colleague's under this user's name could create a paid visit nobody made.
      for (final (who, user, asks) in [
        ('a colleague, for an approver', 'me', 1),
        ('anybody, with the user unknown', null, 0),
      ]) {
        test('an open visit of $who is never closed; the stop waits', () async {
          final requests = <RequestOptions>[];
          final dio = Dio()
            ..interceptors.add(
              InterceptorsWrapper(
                onRequest: (options, handler) {
                  requests.add(options);
                  handler.resolve(
                    Response<Map<String, dynamic>>(
                      requestOptions: options,
                      statusCode: 200,
                      data: {
                        'items': [
                          {
                            'id': 'theirs',
                            'userId': 'colleague',
                            'clientId': 'their-key',
                            'cantiereId': 'cant-1',
                            'customerId': 'cust-1',
                            'workDate': '2026-06-23T00:00:00Z',
                            'startTime': '08:00:00',
                          },
                        ],
                      },
                    ),
                  );
                },
              ),
            );
          final repo = _FakeRepo([_cp('id-close', 'uscita', t2, cantiereId: 'cant-1')]);
          await CantiereTimbraSyncService(
            repo: repo,
            apiClient: CantiereWorklogApiClient(dio, currentUserId: () async => user),
          ).syncNow();

          expect(requests.map((r) => r.method), List.filled(asks, 'GET'));
          expect(repo.markedSynced, isEmpty);
          expect(repo.syncErrors, isEmpty);
        });
      }

      test('nothing open on the server any more counts as delivered', () async {
        final api = _FakeApiClient()..active = [];
        final repo = _FakeRepo([_cp('id-close', 'uscita', t2)]);
        await CantiereTimbraSyncService(repo: repo, apiClient: api).syncNow();

        expect(api.endedCalls, isEmpty);
        expect(repo.markedSynced, contains('id-close'));
      });

      /// A close the server refuses outright is a decision, not a delivery: held with a message so
      /// the technician can act on it, exactly like a refused batch.
      test('a permanent refusal is held with a message, not marked synced', () async {
        final api = _FakeApiClient()
          ..endErrorToThrow = DioException(
            requestOptions: RequestOptions(path: '/api/cantiereworklog/end'),
            type: DioExceptionType.badResponse,
            response: Response<dynamic>(
              requestOptions: RequestOptions(path: '/api/cantiereworklog/end'),
              statusCode: 400,
              data: 'La timbratura è già stata corretta in ufficio.',
            ),
          );
        final repo = _FakeRepo([_cp('id-close', 'uscita', t2)]);
        final svc = CantiereTimbraSyncService(repo: repo, apiClient: api);

        await svc.syncNow();

        expect(repo.markedSynced, isNot(contains('id-close')));
        expect(repo.syncErrors['id-close'], isNotNull);
      });

      /// The normal shape must not drift onto the end route: a paired visit is one batch call.
      test('a paired visit never calls the end route', () async {
        final repo = _FakeRepo([
          _cp('id-1', 'ingresso', t1, cantiereId: 'cant-1', customerId: 'cust-1'),
          _cp('id-2', 'uscita', t2),
        ]);
        final api = _FakeApiClient();
        final svc = CantiereTimbraSyncService(repo: repo, apiClient: api);

        await svc.syncNow();

        expect(api.calls.length, 1);
        expect(api.endedCalls, isEmpty);
      });
    });

    test('active interval has null endTime in DTO', () async {
      final t1 = DateTime.utc(2026, 6, 23, 8);
      final events = [_cp('id-open', 'ingresso', t1, cantiereId: 'cant-1', customerId: 'cust-1')];
      final repo = _FakeRepo(events);
      final api = _FakeApiClient();
      final svc = CantiereTimbraSyncService(repo: repo, apiClient: api);

      await svc.syncNow();

      expect(api.calls[0][0].endTime, isNull);
    });

    test('API error → swallowed, no rethrow', () async {
      final t1 = DateTime.utc(2026, 6, 23, 8);
      final events = [_cp('id-1', 'ingresso', t1, cantiereId: 'cant-1', customerId: 'cust-1')];
      final repo = _FakeRepo(events);
      final api = _FakeApiClient()..shouldThrow = true;
      final svc = CantiereTimbraSyncService(repo: repo, apiClient: api);

      await expectLater(svc.syncNow(), completes);
      expect(repo.markedSynced, isEmpty);
    });

    test('an orphan-marked open interval is never pushed (resurrection guard)', () async {
      final t1 = DateTime.utc(2026, 8, 24, 8);
      final events = [
        _cp(
          'id-1',
          'ingresso',
          t1,
          cantiereId: 'cant-1',
          customerId: 'cust-1',
          notes: cantiereReconciledOrphanMarker,
        ),
      ];
      final repo = _FakeRepo(events);
      final api = _FakeApiClient();
      final svc = CantiereTimbraSyncService(repo: repo, apiClient: api);

      await svc.syncNow();

      expect(api.calls, isEmpty);
      expect(repo.markedSynced, isEmpty);
    });
  });

  // ── P0-2: the queue is not day-scoped ───────────────────────────────────────
  group('CantiereTimbraSyncService.syncNow — multi-day backlog', () {
    test('a pending event dated yesterday is assembled and POSTed', () async {
      final start = DateTime.utc(2026, 6, 22, 8);
      final end = DateTime.utc(2026, 6, 22, 17);
      final repo = _FakeRepo(
        [],
        pendingBeyondToday: [
          _cp('y-1', 'ingresso', start, cantiereId: 'cant-1', customerId: 'cust-1'),
          _cp('y-2', 'uscita', end),
        ],
      );
      final api = _FakeApiClient();
      final svc = CantiereTimbraSyncService(repo: repo, apiClient: api);

      await svc.syncNow();

      expect(api.calls.length, 1);
      final dto = api.calls.single.single;
      expect(dto.clientId, 'y-1');
      expect(dto.startTime, start);
      expect(dto.endTime, end);
      expect(repo.markedSynced, containsAll(['y-1', 'y-2']));
    });

    test('a multi-day backlog is assembled and sent one day at a time', () async {
      final day1Start = DateTime.utc(2026, 6, 22, 8);
      final day1End = DateTime.utc(2026, 6, 22, 17);
      final day2Start = DateTime.utc(2026, 6, 23, 9);
      final day2End = DateTime.utc(2026, 6, 23, 18);
      final repo = _FakeRepo([], pendingBeyondToday: [
        _cp('d1-in', 'ingresso', day1Start, cantiereId: 'cant-1', customerId: 'cust-1'),
        _cp('d1-out', 'uscita', day1End),
        _cp('d2-in', 'ingresso', day2Start, cantiereId: 'cant-2', customerId: 'cust-1'),
        _cp('d2-out', 'uscita', day2End),
      ]);
      final api = _FakeApiClient();
      final svc = CantiereTimbraSyncService(repo: repo, apiClient: api);

      await svc.syncNow();

      expect(api.calls.length, 2, reason: 'one POST per business day');
      expect(api.calls[0].single.clientId, 'd1-in');
      expect(api.calls[0].single.endTime, day1End);
      expect(api.calls[1].single.clientId, 'd2-in');
      expect(api.calls[1].single.endTime, day2End);
      expect(repo.markedSynced, containsAll(['d1-in', 'd1-out', 'd2-in', 'd2-out']));
    });

    test('an unclosed day is not closed by the next day\'s clock-in', () async {
      final day1Start = DateTime.utc(2026, 6, 22, 8);
      final day2Start = DateTime.utc(2026, 6, 23, 9);
      final day2End = DateTime.utc(2026, 6, 23, 18);
      final repo = _FakeRepo([], pendingBeyondToday: [
        _cp('d1-in', 'ingresso', day1Start, cantiereId: 'cant-1', customerId: 'cust-1'),
        _cp('d2-in', 'ingresso', day2Start, cantiereId: 'cant-1', customerId: 'cust-1'),
        _cp('d2-out', 'uscita', day2End),
      ]);
      final api = _FakeApiClient();
      final svc = CantiereTimbraSyncService(repo: repo, apiClient: api);

      await svc.syncNow();

      expect(api.calls[0].single.endTime, isNull, reason: 'day 1 stays open, not a 25-hour visit');
      expect(api.calls[1].single.endTime, day2End);
    });

    test('an overnight site visit is sent as one closed interval, in the day it began', () async {
      final start = DateTime.utc(2026, 6, 22, 22);
      final end = DateTime.utc(2026, 6, 23, 6);
      final repo = _FakeRepo([], pendingBeyondToday: [
        _cp('n-1', 'ingresso', start, cantiereId: 'cant-1', customerId: 'cust-1'),
        _cp('n-2', 'uscita', end),
      ]);
      final api = _FakeApiClient();
      final svc = CantiereTimbraSyncService(repo: repo, apiClient: api);

      await svc.syncNow();

      expect(api.calls.length, 1);
      expect(api.calls.single.single.clientId, 'n-1');
      expect(api.calls.single.single.endTime, end);
      expect(repo.markedSynced, containsAll(['n-1', 'n-2']));
    });
  });

  // ── P0-3: failures are classified, never swallowed ──────────────────────────
  group('CantiereTimbraSyncService.syncNow — failure classification', () {
    test('a 400 marks the error, keeps the events pending, and stops auto-retrying', () async {
      final t1 = DateTime.utc(2026, 6, 23, 8);
      final repo = _FakeRepo([
        _cp('id-1', 'ingresso', t1, cantiereId: 'cant-1', customerId: 'cust-1'),
      ]);
      final api = _FakeApiClient()..errorToThrow = _serverRefusal(400);
      final svc = CantiereTimbraSyncService(repo: repo, apiClient: api);

      await svc.syncNow();

      expect(repo.syncErrors.keys, ['id-1']);
      expect(repo.syncErrors['id-1'], isNotEmpty);
      expect(repo.markedSynced, isEmpty, reason: 'a refused event is never marked synced');
      expect((await repo.getTodayEvents()).single.isPendingSync, isTrue);
      expect(
        await repo.getPendingCount(),
        1,
        reason: 'it is still unsent work, so the counter must show it',
      );

      // A later automatic run must not hammer the same refused bytes.
      api.errorToThrow = null;
      await svc.syncNow();
      expect(api.calls, isEmpty);
    });

    test('a 500 keeps the events pending and backs off instead of marking an error', () async {
      final t1 = DateTime.utc(2026, 6, 23, 8);
      final repo = _FakeRepo([
        _cp('id-1', 'ingresso', t1, cantiereId: 'cant-1', customerId: 'cust-1'),
      ]);
      final api = _FakeApiClient()..errorToThrow = _serverRefusal(500);
      final svc = CantiereTimbraSyncService(repo: repo, apiClient: api);

      await svc.syncNow();

      expect(repo.syncErrors, isEmpty);
      expect(repo.markedSynced, isEmpty);
      expect((await repo.getTodayEvents()).single.isPendingSync, isTrue);

      // Backed off: an immediate automatic retry does not reach the server.
      api.errorToThrow = null;
      await svc.syncNow();
      expect(api.calls, isEmpty);

      // A manual sync clears the hold and sends.
      await svc.syncNow(manual: true);
      expect(api.calls.length, 1);
    });

    test('a 426 keeps the events pending and unmarked, tells the app, and stops sending until '
        'a manual sync', () async {
      final t1 = DateTime.utc(2026, 6, 23, 8);
      final repo = _FakeRepo([
        _cp('id-1', 'ingresso', t1, cantiereId: 'cant-1', customerId: 'cust-1'),
      ]);
      final api = _FakeApiClient()..errorToThrow = _updateRequired();
      var told = 0;
      final svc = CantiereTimbraSyncService(
        repo: repo,
        apiClient: api,
        onUpdateRequired: () => told++,
      );

      await svc.syncNow();

      expect(told, 1);
      expect(repo.syncErrors, isEmpty, reason: 'a 426 is not a refusal of the punches');
      expect(repo.markedSynced, isEmpty);
      expect((await repo.getTodayEvents()).single.isPendingSync, isTrue);

      // Latched: the next automatic run does not even try.
      api.errorToThrow = null;
      await svc.syncNow();
      expect(api.calls, isEmpty);

      // A manual sync releases the latch and sends.
      await svc.syncNow(manual: true);
      expect(api.calls.length, 1);
      expect(repo.markedSynced, contains('id-1'));
    });

    test('a 426 on an orphan close keeps the close queued and unmarked', () async {
      final t1 = DateTime.utc(2026, 6, 23, 17);
      final repo = _FakeRepo([
        _cp('close-1', 'uscita', t1, cantiereId: 'cant-1', customerId: 'cust-1'),
      ]);
      final api = _FakeApiClient()..endErrorToThrow = _updateRequired();
      final svc = CantiereTimbraSyncService(repo: repo, apiClient: api);

      await svc.syncNow();

      expect(repo.syncErrors, isEmpty);
      expect(repo.markedSynced, isEmpty);
      expect((await repo.getTodayEvents()).single.isPendingSync, isTrue);
    });

    test('a manual sync releases events held by a permanent refusal', () async {
      final t1 = DateTime.utc(2026, 6, 23, 8);
      final repo = _FakeRepo([
        _cp('id-1', 'ingresso', t1, cantiereId: 'cant-1', customerId: 'cust-1'),
      ]);
      final api = _FakeApiClient()..errorToThrow = _serverRefusal(422);
      final svc = CantiereTimbraSyncService(repo: repo, apiClient: api);

      await svc.syncNow();
      expect(repo.syncErrors['id-1'], isNotEmpty);

      api.errorToThrow = null;
      await svc.syncNow(manual: true);

      expect(repo.syncErrors['id-1'], isNull);
      expect(api.calls.length, 1);
      expect(repo.markedSynced, contains('id-1'));
    });
  });
}

/// A real server answer, as `ProblemDetails` (the backend writes `code` at the root).
DioException _serverRefusal(int status) => DioException(
  requestOptions: RequestOptions(path: '/api/cantiereworklog/mobile/sessions'),
  response: Response<Map<String, dynamic>>(
    requestOptions: RequestOptions(path: '/api/cantiereworklog/mobile/sessions'),
    statusCode: status,
    data: {'title': 'Refused', 'code': 'invalid_request'},
  ),
  type: DioExceptionType.badResponse,
);

/// The API's "update the app" answer: HTTP 426 with the flat `app_update_required` body.
DioException _updateRequired() => DioException(
  requestOptions: RequestOptions(path: '/api/cantiereworklog/mobile/sessions'),
  response: Response<Map<String, dynamic>>(
    requestOptions: RequestOptions(path: '/api/cantiereworklog/mobile/sessions'),
    statusCode: 426,
    data: {'code': 'app_update_required'},
  ),
  type: DioExceptionType.badResponse,
);

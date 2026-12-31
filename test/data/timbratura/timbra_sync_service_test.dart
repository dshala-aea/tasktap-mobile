// Unit tests for TimbraSyncService.
//
// Uses fakes for IWorkSessionRepository and WorklogApiClient.
// No network calls are made; WorklogApiClient is subclassed to override
// the methods that hit Dio.
//
// Verifies:
// - syncNow() with no sessions → no API call
// - syncNow() with sessions → calls upsertSessions + markSynced
// - syncNow() on API error → swallows exception (no rethrow)
// - markSynced receives all event ids (not just opener ids)
// - resurrection guard: an opener WorkLogReconciler has flagged as orphaned (server already
//   closed this interval elsewhere) is excluded from the push, so a stale local "still active"
//   event can never re-open or extend a worklog the server has already closed.

import 'package:dio/dio.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tasktap_mobile/data/local/app_database.dart';
import 'package:tasktap_mobile/data/timbratura/remote_shift.dart' show serverErrorMessage;
import 'package:tasktap_mobile/data/timbratura/timbra_sync_service.dart';
import 'package:tasktap_mobile/data/timbratura/work_session_repository.dart';
import 'package:tasktap_mobile/data/timbratura/worklog_api_client.dart';

// ── Fake repo ─────────────────────────────────────────────────────────────────

class _FakeRepo implements IWorkSessionRepository {
  @override
  Stream<List<WorkSession>> watchSyncFailedSessions({
    Duration within = const Duration(days: 7),
  }) => const Stream<List<WorkSession>>.empty();

  @override
  Future<void> markSyncFailed(String id) async {}

  final List<WorkSession> sessions;

  /// Pending rows that are NOT in [sessions] — i.e. a backlog from an earlier business day. The
  /// real repository's `getPendingSessions()` is day-agnostic; this models that.
  final List<WorkSession> pendingBeyondToday;
  final List<String> markedSynced = [];

  _FakeRepo(this.sessions, {this.pendingBeyondToday = const []});

  @override
  Future<void> addEvent({
    required String id,
    required DateTime eventTime,
    required String eventType,
    double? latitude,
    double? longitude,
    double? gpsAccuracyMeters,
  }) async {}

  @override
  Stream<List<WorkSession>> watchTodaySessions() => Stream.value(sessions);

  @override
  Future<List<WorkSession>> getTodaySessions() async => sessions;

  @override
  Stream<List<WorkSession>> watchAllSessions() => Stream.value(sessions);

  @override
  Future<List<WorkSession>> getAllSessions() async => List.of(sessions);

  @override
  Future<List<WorkSession>> getPendingSessions() async => [
    ...sessions.where((s) => s.isPendingSync),
    ...pendingBeyondToday,
  ];

  @override
  Future<int> getPendingCount() async => (await getPendingSessions())
      .where((s) => s.notes != reconciledOrphanMarker)
      .length;

  @override
  Future<void> markSynced(List<String> ids) async {
    markedSynced.addAll(ids);
  }

  @override
  Future<void> clearToday() async {}

  @override
  Future<void> markReconciledOrphan(String id) async {}
}

// ── Fake API client ───────────────────────────────────────────────────────────
// Subclasses WorklogApiClient but overrides the two methods so Dio is never used.

class _FakeApiClient extends WorklogApiClient {
  _FakeApiClient() : super(Dio());

  final List<List<MobileSessionDto>> calls = [];
  final List<List<MobileSessionDto>> breakCalls = [];
  bool shouldThrow = false;

  /// The refusal (or any other error) every send answers with, until set back to null.
  Object? failWith;
  int attempts = 0;

  /// What the server would echo per session: the gap it judged a disagreement, or null.
  int? clockDisagreementSeconds;

  @override
  Future<List<UpsertSessionResponse>> upsertSessions(
    List<MobileSessionDto> sessions, {
    List<MobileSessionDto> breaks = const [],
  }) async {
    attempts++;
    if (failWith != null) throw failWith!;
    if (shouldThrow) throw Exception('Network error');
    calls.add(List.of(sessions));
    if (breaks.isNotEmpty) breakCalls.add(List.of(breaks));
    return sessions
        .map(
          (s) => UpsertSessionResponse(
            clientId: s.clientId,
            workLogId: 'wl-${s.clientId}',
            startTime: Duration.zero,
            endTime: s.endTime == null ? null : Duration.zero,
            isActive: s.endTime == null,
            clockDisagreementSeconds: clockDisagreementSeconds,
          ),
        )
        .toList();
  }

  @override
  Future<List<TodayWorkLogDto>> getToday() async => [];
}

// ── Helpers ───────────────────────────────────────────────────────────────────

WorkSession _ws(
  String id,
  String type,
  DateTime time, {
  String? notes,
  double? gpsAccuracyMeters,
}) => WorkSession(
  id: id,
  eventType: type,
  eventTime: time,
  notes: notes,
  isPendingSync: true,
  gpsAccuracyMeters: gpsAccuracyMeters,
);

DioException _refusal(int status, [Object? data]) => DioException(
  requestOptions: RequestOptions(path: '/api/worklog/mobile/sessions'),
  type: DioExceptionType.badResponse,
  response: Response<dynamic>(
    requestOptions: RequestOptions(path: '/api/worklog/mobile/sessions'),
    statusCode: status,
    data: data,
  ),
);

/// The two answers that mean "the company has no active service", as the API writes them.
final _inactive = <String, DioException>{
  '402': _refusal(402, {'error': 'ModuleNotEntitled', 'code': 'module_not_entitled'}),
  '403 TenantSuspended': _refusal(403, {'error': 'TenantSuspended'}),
};

// ── Tests ─────────────────────────────────────────────────────────────────────

void main() {
  group('TimbraSyncService.syncNow', () {
    test('no sessions → no API call', () async {
      final repo = _FakeRepo([]);
      final api = _FakeApiClient();
      final svc = TimbraSyncService(repo: repo, apiClient: api);

      await svc.syncNow();

      expect(api.calls, isEmpty);
      expect(repo.markedSynced, isEmpty);
    });

    test('ingresso → fine: calls upsertSessions with one interval', () async {
      final t1 = DateTime.utc(2026, 6, 23, 8);
      final t2 = DateTime.utc(2026, 6, 23, 17);
      final sessions = [_ws('id-1', 'ingresso', t1), _ws('id-2', 'fine', t2)];
      final repo = _FakeRepo(sessions);
      final api = _FakeApiClient();
      final svc = TimbraSyncService(repo: repo, apiClient: api);

      await svc.syncNow();

      expect(api.calls.length, 1);
      final dtos = api.calls[0];
      expect(dtos.length, 1);
      expect(dtos[0].clientId, 'id-1');
      expect(dtos[0].startTime, t1);
      expect(dtos[0].endTime, t2);
      expect(dtos[0].latitude, isNull);
      expect(dtos[0].longitude, isNull);
    });

    test(
      'a break is sent in its own array, keyed by the pausa event',
      () async {
        final t1 = DateTime.utc(2026, 6, 23, 8);
        final t2 = DateTime.utc(2026, 6, 23, 12);
        final t3 = DateTime.utc(2026, 6, 23, 13);
        final t4 = DateTime.utc(2026, 6, 23, 17);
        final repo = _FakeRepo([
          _ws('in', 'ingresso', t1),
          _ws('pause', 'pausa', t2),
          _ws('resume', 'ripresa', t3),
          _ws('out', 'fine', t4),
        ]);
        final api = _FakeApiClient();
        final svc = TimbraSyncService(repo: repo, apiClient: api);

        await svc.syncNow();

        // The ordinary intervals are unchanged...
        expect(api.calls.single.map((d) => d.clientId), ['in', 'resume']);
        // ...and the break is additive, with the pausa's own id.
        expect(api.breakCalls.single.single.clientId, 'pause');
        expect(api.breakCalls.single.single.startTime, t2);
        expect(api.breakCalls.single.single.endTime, t3);
      },
    );

    test(
      'hands the server\'s clock-disagreement answer to the caller, once per batch',
      () async {
        final t1 = DateTime.utc(2026, 6, 23, 8);
        final t2 = DateTime.utc(2026, 6, 23, 17);
        final repo = _FakeRepo([
          _ws('id-1', 'ingresso', t1),
          _ws('id-2', 'fine', t2),
        ]);
        final api = _FakeApiClient()..clockDisagreementSeconds = 720;
        final reported = <int>[];
        final svc = TimbraSyncService(
          repo: repo,
          apiClient: api,
          onClockDisagreement: reported.add,
        );

        await svc.syncNow();

        // One report, not one per session: every session carried the same send-time reading.
        expect(reported, [720]);
      },
    );

    test('says nothing when the server judged the drift ordinary', () async {
      final t1 = DateTime.utc(2026, 6, 23, 8);
      final repo = _FakeRepo([_ws('id-1', 'ingresso', t1)]);
      // Null is what the server answers for ordinary drift, a client with no clock, and an older
      // backend alike — the service must not invent a gap of its own.
      final api = _FakeApiClient();
      final reported = <int>[];
      final svc = TimbraSyncService(
        repo: repo,
        apiClient: api,
        onClockDisagreement: reported.add,
      );

      await svc.syncNow();

      expect(reported, isEmpty);
    });

    test('markSynced receives all event ids', () async {
      final t1 = DateTime.utc(2026, 6, 23, 8);
      final t2 = DateTime.utc(2026, 6, 23, 12);
      final t3 = DateTime.utc(2026, 6, 23, 13);
      final sessions = [
        _ws('id-1', 'ingresso', t1),
        _ws('id-2', 'pausa', t2),
        _ws('id-3', 'ripresa', t3),
      ];
      final repo = _FakeRepo(sessions);
      final api = _FakeApiClient();
      final svc = TimbraSyncService(repo: repo, apiClient: api);

      await svc.syncNow();

      // All three event ids should be marked synced
      expect(repo.markedSynced, containsAll(['id-1', 'id-2', 'id-3']));
    });

    test('gpsAccuracyMeters is forwarded to the DTO', () async {
      final t1 = DateTime.utc(2026, 6, 23, 8);
      final sessions = [_ws('id-1', 'ingresso', t1, gpsAccuracyMeters: 15.5)];
      final repo = _FakeRepo(sessions);
      final api = _FakeApiClient();
      final svc = TimbraSyncService(repo: repo, apiClient: api);

      await svc.syncNow();

      expect(api.calls[0][0].gpsAccuracyMeters, 15.5);
    });

    test('active interval has null endTime in DTO', () async {
      final t1 = DateTime.utc(2026, 6, 23, 8);
      final sessions = [_ws('id-open', 'ingresso', t1)];
      final repo = _FakeRepo(sessions);
      final api = _FakeApiClient();
      final svc = TimbraSyncService(repo: repo, apiClient: api);

      await svc.syncNow();

      expect(api.calls[0][0].endTime, isNull);
    });

    test('API error → swallowed, no rethrow', () async {
      final t1 = DateTime.utc(2026, 6, 23, 8);
      final sessions = [_ws('id-1', 'ingresso', t1)];
      final repo = _FakeRepo(sessions);
      final api = _FakeApiClient()..shouldThrow = true;
      final svc = TimbraSyncService(repo: repo, apiClient: api);

      // Must not throw
      await expectLater(svc.syncNow(), completes);
      // markSynced not called on error
      expect(repo.markedSynced, isEmpty);
    });

    test('two-interval session sends two DTOs', () async {
      final t1 = DateTime.utc(2026, 6, 23, 8);
      final t2 = DateTime.utc(2026, 6, 23, 12);
      final t3 = DateTime.utc(2026, 6, 23, 13);
      final t4 = DateTime.utc(2026, 6, 23, 17);
      final sessions = [
        _ws('id-1', 'ingresso', t1),
        _ws('id-2', 'pausa', t2),
        _ws('id-3', 'ripresa', t3),
        _ws('id-4', 'fine', t4),
      ];
      final repo = _FakeRepo(sessions);
      final api = _FakeApiClient();
      final svc = TimbraSyncService(repo: repo, apiClient: api);

      await svc.syncNow();

      expect(api.calls[0].length, 2);
      expect(api.calls[0][0].clientId, 'id-1');
      expect(api.calls[0][1].clientId, 'id-3');
    });
  });

  group('TimbraSyncService.syncNow — resurrection guard', () {
    test('an orphan-marked open interval is never pushed', () async {
      final t1 = DateTime.utc(2026, 8, 24, 8);
      // A stale open shift the reconciler has already determined the server closed elsewhere.
      final sessions = [
        _ws('id-1', 'ingresso', t1, notes: reconciledOrphanMarker),
      ];
      final repo = _FakeRepo(sessions);
      final api = _FakeApiClient();
      final svc = TimbraSyncService(repo: repo, apiClient: api);

      await svc.syncNow();

      expect(api.calls, isEmpty);
      expect(repo.markedSynced, isEmpty);
    });

    test(
      'an orphaned opener does not block a later, legitimate shift from syncing',
      () async {
        final t1 = DateTime.utc(2026, 8, 24, 8);
        final t2 = DateTime.utc(2026, 8, 24, 9);
        final t3 = DateTime.utc(2026, 8, 24, 14);
        final sessions = [
          // Stale shift, closed server-side elsewhere and marked orphaned by the reconciler.
          _ws('id-1', 'ingresso', t1, notes: reconciledOrphanMarker),
          // Local correction closing it for display purposes only.
          _ws('id-2', 'fine', t2),
          // A brand-new shift punched in normally afterwards.
          _ws('id-3', 'ingresso', t3),
        ];
        final repo = _FakeRepo(sessions);
        final api = _FakeApiClient();
        final svc = TimbraSyncService(repo: repo, apiClient: api);

        await svc.syncNow();

        expect(api.calls.length, 1);
        final dtos = api.calls[0];
        expect(dtos.length, 1);
        expect(dtos[0].clientId, 'id-3');
        expect(dtos[0].endTime, isNull);
        expect(repo.markedSynced, contains('id-3'));
        expect(repo.markedSynced, isNot(contains('id-1')));
      },
    );

    test(
      'a normal (non-orphaned) open interval is unaffected — still syncs',
      () async {
        final t1 = DateTime.utc(2026, 8, 24, 8);
        final sessions = [_ws('id-1', 'ingresso', t1)];
        final repo = _FakeRepo(sessions);
        final api = _FakeApiClient();
        final svc = TimbraSyncService(repo: repo, apiClient: api);

        await svc.syncNow();

        expect(api.calls.length, 1);
        expect(api.calls[0][0].clientId, 'id-1');
        expect(repo.markedSynced, contains('id-1'));
      },
    );
  });

  // ── P0-2: the queue is not day-scoped ───────────────────────────────────────
  // A punch recorded offline before midnight used to be dropped: the upload queue was built from
  // getTodaySessions() only, so an event from an earlier business day was never assembled, never
  // sent, and (until the pending count existed) never even counted as unsent work.
  group('TimbraSyncService.syncNow — multi-day backlog', () {
    test('a pending event dated yesterday is assembled and POSTed', () async {
      final start = DateTime.utc(2026, 6, 22, 8);
      final end = DateTime.utc(2026, 6, 22, 17);
      final repo = _FakeRepo(
        [],
        pendingBeyondToday: [
          _ws('y-1', 'ingresso', start),
          _ws('y-2', 'fine', end),
        ],
      );
      final api = _FakeApiClient();
      final svc = TimbraSyncService(repo: repo, apiClient: api);

      await svc.syncNow();

      expect(api.calls.length, 1);
      final dto = api.calls.single.single;
      expect(dto.clientId, 'y-1');
      expect(dto.startTime, start);
      expect(dto.endTime, end);
      expect(repo.markedSynced, containsAll(['y-1', 'y-2']));
    });

    test(
      'a multi-day backlog is assembled and sent one day at a time',
      () async {
        final day1Start = DateTime.utc(2026, 6, 22, 8);
        final day1End = DateTime.utc(2026, 6, 22, 17);
        final day2Start = DateTime.utc(2026, 6, 23, 9);
        final day2End = DateTime.utc(2026, 6, 23, 18);
        final repo = _FakeRepo(
          [],
          pendingBeyondToday: [
            _ws('d1-in', 'ingresso', day1Start),
            _ws('d1-out', 'fine', day1End),
            _ws('d2-in', 'ingresso', day2Start),
            _ws('d2-out', 'fine', day2End),
          ],
        );
        final api = _FakeApiClient();
        final svc = TimbraSyncService(repo: repo, apiClient: api);

        await svc.syncNow();

        expect(api.calls.length, 2, reason: 'one POST per business day');
        expect(api.calls[0].single.clientId, 'd1-in');
        expect(api.calls[0].single.endTime, day1End);
        expect(api.calls[1].single.clientId, 'd2-in');
        expect(api.calls[1].single.endTime, day2End);
        expect(
          repo.markedSynced,
          containsAll(['d1-in', 'd1-out', 'd2-in', 'd2-out']),
        );
      },
    );

    test('an unclosed day is not closed by the next day\'s clock-in', () async {
      final day1Start = DateTime.utc(2026, 6, 22, 8);
      final day2Start = DateTime.utc(2026, 6, 23, 9);
      final day2End = DateTime.utc(2026, 6, 23, 18);
      final repo = _FakeRepo(
        [],
        pendingBeyondToday: [
          _ws('d1-in', 'ingresso', day1Start),
          _ws('d2-in', 'ingresso', day2Start),
          _ws('d2-out', 'fine', day2End),
        ],
      );
      final api = _FakeApiClient();
      final svc = TimbraSyncService(repo: repo, apiClient: api);

      await svc.syncNow();

      // The day-agnostic assembler used to "defensively close" an unmatched opener with the next
      // event of any day: a forgot-to-clock-out day would become a 25-hour paid shift.
      expect(
        api.calls[0].single.endTime,
        isNull,
        reason: 'day 1 stays open, not a 25-hour shift',
      );
      expect(api.calls[1].single.endTime, day2End);
    });

    test(
      'an overnight shift is sent as one closed interval, in the day it began',
      () async {
        // 22:00 → 06:00 next day. The 'fine' belongs to the interval that started on day 1, so it is
        // sent with it, closed. Grouping by each event's own day would leave the 'fine' alone in day
        // 2 (ignored by the assembler) and pending forever.
        final start = DateTime.utc(2026, 6, 22, 22);
        final end = DateTime.utc(2026, 6, 23, 6);
        final repo = _FakeRepo(
          [],
          pendingBeyondToday: [
            _ws('n-1', 'ingresso', start),
            _ws('n-2', 'fine', end),
          ],
        );
        final api = _FakeApiClient();
        final svc = TimbraSyncService(repo: repo, apiClient: api);

        await svc.syncNow();

        expect(api.calls.length, 1);
        expect(api.calls.single.single.clientId, 'n-1');
        expect(api.calls.single.single.endTime, end);
        expect(repo.markedSynced, containsAll(['n-1', 'n-2']));
      },
    );
  });

  group('service not active: the punches are kept', () {
    // The real Drift repository, so "still pending" and "sent later" are what the queue really does.
    late AppDatabase db;
    late WorkSessionRepository repo;
    late _FakeApiClient api;
    late List<String> notices;
    late DateTime now;
    late TimbraSyncService svc;

    final day1In = DateTime.utc(2026, 6, 22, 8);
    final day1Out = DateTime.utc(2026, 6, 22, 17);
    final day2In = DateTime.utc(2026, 6, 23, 8);

    Future<void> punch(String id, String type, DateTime t) =>
        repo.addEvent(id: id, eventTime: t, eventType: type);
    Future<List<String>> pending() async =>
        (await repo.getPendingSessions()).map((s) => s.id).toList();
    Future<List<String>> visible() async => (await repo.getAllSessions()).map((s) => s.id).toList();

    setUp(() {
      driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
      db = AppDatabase(NativeDatabase.memory());
      repo = WorkSessionRepository(db);
      api = _FakeApiClient();
      notices = [];
      now = DateTime.utc(2026, 6, 23, 12);
      svc = TimbraSyncService(
        repo: repo,
        apiClient: api,
        onNotice: notices.add,
        clock: () => now,
      );
    });

    tearDown(() => db.close());

    for (final MapEntry(key: name, value: refusal) in _inactive.entries) {
      test('$name leaves the events pending and a later sync sends them', () async {
        await punch('in', 'ingresso', day1In);
        await punch('out', 'fine', day1Out);
        api.failWith = refusal;

        await svc.syncNow();

        expect(await pending(), ['in', 'out']);
        expect(await visible(), ['in', 'out'], reason: 'not retired');
        expect(notices, ['Timbrature in attesa: il servizio non è attivo per l\'azienda.']);

        api.failWith = null;
        now = now.add(const Duration(minutes: 1));
        await svc.syncNow();

        expect(api.calls.single.single.clientId, 'in');
        expect(await pending(), isEmpty);
      });
    }

    test('it backs off, tells the user once and never gives up', () async {
      await punch('in', 'ingresso', day1In);
      api.failWith = _inactive['402'];

      await svc.syncNow();
      await svc.syncNow();
      now = now.add(const Duration(seconds: 29));
      await svc.syncNow();
      expect(api.attempts, 1, reason: 'held: nothing is sent inside the backoff');

      for (var i = 0; i < 10; i++) {
        now = now.add(const Duration(hours: 1));
        await svc.syncNow();
      }
      expect(api.attempts, 11);
      expect(notices, hasLength(1));
      expect(await pending(), ['in']);
    });

    test('a manual sync does not wait for the backoff', () async {
      await punch('in', 'ingresso', day1In);
      api.failWith = _inactive['403 TenantSuspended'];
      await svc.syncNow();

      api.failWith = null;
      await svc.syncNow(manual: true);

      expect(await pending(), isEmpty);
    });

    test('later punches wait behind the held ones and go out in order', () async {
      await punch('d1-in', 'ingresso', day1In);
      await punch('d1-out', 'fine', day1Out);
      api.failWith = _inactive['402'];
      await svc.syncNow();

      await punch('d2-in', 'ingresso', day2In);
      await svc.syncNow();
      expect(api.attempts, 1, reason: 'the newer day must not overtake the held one');

      api.failWith = null;
      await svc.syncNow(manual: true);

      expect(api.calls.map((c) => c.single.clientId), ['d1-in', 'd2-in']);
      expect(await pending(), isEmpty);
    });

    test('a held fine whose ingresso was already sent on an earlier day closes that shift', () async {
      await punch('in', 'ingresso', day1In);
      await svc.syncNow();

      await punch('out', 'fine', day1Out);
      api.failWith = _inactive['403 TenantSuspended'];
      await svc.syncNow();
      expect(await pending(), ['out']);

      api.failWith = null;
      await svc.syncNow(manual: true);

      final sent = api.calls.last.single;
      expect(sent.clientId, 'in');
      expect(sent.endTime!.isAtSameMomentAs(day1Out), isTrue);
      expect(await pending(), isEmpty);
    });

    test('a held pausa and ripresa keep their break when the ingresso was already sent', () async {
      await punch('in', 'ingresso', day1In);
      await svc.syncNow();

      await punch('pause', 'pausa', DateTime.utc(2026, 6, 22, 12));
      await punch('resume', 'ripresa', DateTime.utc(2026, 6, 22, 13));
      await svc.syncNow();

      expect(api.calls.last.map((d) => d.clientId), ['in', 'resume']);
      expect(api.breakCalls.single.single.clientId, 'pause');
      expect(await pending(), isEmpty);
    });

    test('a 403 without TenantSuspended still retires the events', () async {
      await punch('in', 'ingresso', day1In);
      api.failWith = _refusal(403, {'error': 'Forbidden'});

      await svc.syncNow();

      expect(await pending(), isEmpty);
      expect(await visible(), isEmpty, reason: 'retired, hidden from the log');
      expect(notices, [serverErrorMessage]);
    });
  });

  group('events that can never form an interval', () {
    // The upload queue carries only the PENDING rows of an earlier day. When that day's opener
    // already reached the server, its later pausa/fine arrive without it; the assembler has nothing
    // to close and emits no interval. Such a row can never be sent, and left pending it is counted
    // by the "in coda" banner and freezes the reconciler forever.
    test('a past-day pausa/fine whose opener is already synced is drained, not stuck', () async {
      final repo = _FakeRepo(
        [],
        pendingBeyondToday: [
          _ws('late-pause', 'pausa', DateTime.utc(2026, 6, 20, 12)),
          _ws('late-out', 'fine', DateTime.utc(2026, 6, 20, 17)),
        ],
      );
      final api = _FakeApiClient();
      final svc = TimbraSyncService(repo: repo, apiClient: api);

      await svc.syncNow();

      expect(repo.markedSynced, containsAll(['late-pause', 'late-out']));
    });
  });
}

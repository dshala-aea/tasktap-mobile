// dart format width=100
// Fine / Pausa / Ripresa on a shift that was started on ANOTHER device (backfilled locally by the
// reconciler, orphan-marked). The mobile batch POST /worklog/mobile/sessions matches by ClientId
// and can never find that remote row, so these taps must act on the server shift through the
// plain REST endpoints (end, break/start, break/end). The local event row is the persisted
// command: pending until the call is accepted (or permanently refused), so an offline tap is not
// lost and is retried on reconnect.
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tasktap_mobile/data/local/app_database.dart';
import 'package:tasktap_mobile/data/timbratura/remote_shift.dart';
import 'package:tasktap_mobile/data/timbratura/timbra_sync_service.dart';
import 'package:tasktap_mobile/data/timbratura/work_session_repository.dart';
import 'package:tasktap_mobile/data/timbratura/worklog_api_client.dart';
import 'package:tasktap_mobile/data/worklogs/active_tracker_api_client.dart';

class _Repo implements IWorkSessionRepository {
  _Repo(this.sessions);
  final List<WorkSession> sessions;

  bool isPending(String id) => sessions.firstWhere((s) => s.id == id).isPendingSync;

  @override
  Future<void> addEvent({
    required String id,
    required DateTime eventTime,
    required String eventType,
    double? latitude,
    double? longitude,
    double? gpsAccuracyMeters,
  }) async {
    sessions.add(
      WorkSession(id: id, eventTime: eventTime, eventType: eventType, isPendingSync: true),
    );
  }

  @override
  Future<void> markSynced(List<String> ids) async {
    for (final id in ids) {
      final i = sessions.indexWhere((s) => s.id == id);
      final s = sessions[i];
      sessions[i] = WorkSession(
        id: s.id,
        eventTime: s.eventTime,
        eventType: s.eventType,
        notes: s.notes,
        isPendingSync: false,
      );
    }
  }

  @override
  Future<List<WorkSession>> getTodaySessions() async => List.of(sessions);
  @override
  Stream<List<WorkSession>> watchAllSessions() => Stream.value(sessions);
  @override
  Future<List<WorkSession>> getAllSessions() async => List.of(sessions);
  @override
  Future<List<WorkSession>> getPendingSessions() async =>
      sessions.where((s) => s.isPendingSync).toList();
  @override
  Future<int> getPendingCount() async =>
      sessions.where((s) => s.isPendingSync && s.notes != reconciledOrphanMarker).length;
  @override
  Stream<List<WorkSession>> watchTodaySessions() => Stream.value(sessions);
  @override
  Future<void> clearToday() async {}
  @override
  Stream<List<WorkSession>> watchSyncFailedSessions({Duration within = const Duration(days: 7)}) =>
      const Stream<List<WorkSession>>.empty();

  @override
  Future<void> markSyncFailed(String id) async {
    final i = sessions.indexWhere((s) => s.id == id);
    final s = sessions[i];
    sessions[i] = WorkSession(
      id: s.id,
      eventTime: s.eventTime,
      eventType: s.eventType,
      notes: syncFailedMarker,
      isPendingSync: false,
    );
  }

  @override
  Future<void> markReconciledOrphan(String id) async {
    final i = sessions.indexWhere((s) => s.id == id);
    final s = sessions[i];
    sessions[i] = WorkSession(
      id: s.id,
      eventTime: s.eventTime,
      eventType: s.eventType,
      notes: reconciledOrphanMarker,
      isPendingSync: s.isPendingSync,
    );
  }
}

class _Api extends WorklogApiClient {
  _Api() : super(Dio());
  final calls = <String>[];
  final batches = <List<MobileSessionDto>>[];
  Object? error;

  Future<void> _rest(String name) async {
    calls.add(name);
    if (error != null) throw error!;
  }

  @override
  Future<int?> endWork({DateTime? deviceUtc}) async {
    await _rest('end');
    return null;
  }

  /// The instant each break punch told the server the tap happened, in call order.
  final breakInstants = <DateTime?>[];

  @override
  Future<void> startBreak({DateTime? occurredAtUtc}) {
    breakInstants.add(occurredAtUtc);
    return _rest('break/start');
  }

  @override
  Future<void> endBreak({DateTime? occurredAtUtc}) {
    breakInstants.add(occurredAtUtc);
    return _rest('break/end');
  }

  @override
  Future<List<UpsertSessionResponse>> upsertSessions(
    List<MobileSessionDto> sessions, {
    List<MobileSessionDto> breaks = const [],
  }) async {
    batches.add(sessions);
    return [];
  }
}

DioException _status(int code) => DioException(
  requestOptions: RequestOptions(),
  type: DioExceptionType.badResponse,
  response: Response(requestOptions: RequestOptions(), statusCode: code),
);

DioException _problem(int code, String? errCode, {String? detail}) => DioException(
  requestOptions: RequestOptions(),
  type: DioExceptionType.badResponse,
  response: Response(
    requestOptions: RequestOptions(),
    statusCode: code,
    data: {'status': code, 'code': ?errCode, 'detail': ?detail},
  ),
);

DioException get _offline =>
    DioException(requestOptions: RequestOptions(), type: DioExceptionType.connectionError);

// The clock the service sees. Taps are stamped just before it (TTL is 2 minutes, state checks kick
// in after 20 seconds), the shift opener long before.
final _now = DateTime.utc(2026, 9, 30, 10);
final _t0 = DateTime.utc(2026, 9, 30, 8);
DateTime _ago(int seconds) => _now.subtract(Duration(seconds: seconds));
WorkSession _remoteIngresso() => WorkSession(
  id: 'remote-i',
  eventTime: _t0,
  eventType: 'ingresso',
  notes: reconciledOrphanMarker,
  isPendingSync: true,
);
WorkSession _remoteMarked(String id, String type, DateTime t) => WorkSession(
  id: id,
  eventTime: t,
  eventType: type,
  notes: reconciledOrphanMarker,
  isPendingSync: true,
);
ActiveTracker _srv(ActiveTrackerState? state, DateTime shiftStart, {DateTime? startedAt}) =>
    ActiveTracker(
      kind: ActiveTrackerKind.attendance,
      id: 'wl-web',
      startedAtUtc: startedAt ?? shiftStart,
      state: state,
      shiftStartedAtUtc: shiftStart,
    );

WorkSession _cmd(String id, String type, DateTime t) =>
    WorkSession(id: id, eventTime: t, eventType: type, isPendingSync: true);

void main() {
  late _Api api;
  var applied = 0;
  final notices = <String>[];
  var clock = _now;
  List<ActiveTracker>? active; // what GET /worklog/active answers; null => request fails
  TimbraSyncService svc(_Repo r) => TimbraSyncService(
    repo: r,
    apiClient: api,
    onRemoteCommandsApplied: () => applied++,
    onNotice: notices.add,
    clock: () => clock,
    fetchActive: () async => active ?? (throw _offline),
  );

  setUp(() {
    api = _Api();
    applied = 0;
    notices.clear();
    clock = _now;
    active = [_srv(ActiveTrackerState.working, _t0)];
  });

  test(
    'Fine on a backfilled shift => POST /worklog/end, event synced, refresh requested',
    () async {
      final repo = _Repo([_remoteIngresso(), _cmd('f', 'fine', _ago(2))]);
      await svc(repo).syncNow();

      expect(api.calls, ['end']);
      expect(
        api.batches,
        isEmpty,
        reason: 'the batch matches by ClientId and cannot see this shift',
      );
      expect(repo.isPending('f'), isFalse);
      expect(applied, 1);
    },
  );

  test('Pausa alone => break/start', () async {
    final tapped = _ago(3);
    final repo = _Repo([_remoteIngresso(), _cmd('p', 'pausa', tapped)]);
    await svc(repo).syncNow();
    expect(api.calls, ['break/start']);
    expect(repo.isPending('p'), isFalse);
    // The tap's own instant travels with it: without it the break would start when the queue
    // drained, and its duration — which decides paid vs unpaid — would be the queue's latency.
    expect(api.breakInstants, [tapped]);
  });

  test('a Pausa and a Ripresa queued together are never sent (they cancel out)', () async {
    final repo = _Repo([
      _remoteIngresso(),
      _cmd('p', 'pausa', _ago(8)),
      _cmd('r', 'ripresa', _ago(3)),
    ]);
    await svc(repo).syncNow();

    expect(api.calls, isEmpty, reason: 'a zero-length paid break must never reach the server');
    expect(repo.isPending('p') || repo.isPending('r'), isFalse);
    expect(applied, 1, reason: 'reconcile converges to whatever the server actually holds');
  });

  test('a backfilled (marked) pausa is not a command; only the tap after it is', () async {
    final tapped = _ago(3);
    final repo = _Repo([
      _remoteIngresso(),
      _remoteMarked('bp', 'pausa', _t0.add(const Duration(hours: 1))),
      _cmd('r', 'ripresa', tapped),
    ]);
    active = [_srv(ActiveTrackerState.onBreak, _t0, startedAt: _ago(3000))];
    await svc(repo).syncNow();
    expect(api.calls, ['break/end']);
    // The ripresa closes the break at the instant it was tapped, so the break measures the rest the
    // technician actually took rather than the time it spent queued.
    expect(api.breakInstants, [tapped]);
  });

  test('offline tap stays queued, then executes once on the next sync', () async {
    final repo = _Repo([_remoteIngresso(), _cmd('f', 'fine', _ago(2))]);
    final service = svc(repo);
    api.error = _offline;
    await service.syncNow();

    expect(repo.isPending('f'), isTrue);
    expect(applied, 0);

    api.error = null;
    active = [_srv(ActiveTrackerState.working, _t0)]; // the retry re-checks server state first
    await service.syncNow();
    expect(api.calls, ['end', 'end']); // first attempt failed, second succeeded
    expect(repo.isPending('f'), isFalse);
    await service.syncNow();
    expect(api.calls, hasLength(2), reason: 'a synced command is never replayed');
  });

  for (final code in [500, 503, 401, 408, 429]) {
    test('HTTP $code is transient: stays queued and later commands wait behind it', () async {
      final repo = _Repo([
        _remoteIngresso(),
        _cmd('p', 'pausa', _ago(8)),
        _cmd('r', 'fine', _ago(3)),
      ]);
      api.error = _status(code);
      await svc(repo).syncNow();

      expect(api.calls, [
        'break/start',
      ], reason: 'order matters: stop at the first transient failure');
      expect(repo.isPending('p'), isTrue);
      expect(repo.isPending('r'), isTrue);
    });
  }

  for (final code in [400, 404, 409, 422]) {
    test(
      'HTTP $code is permanent: dropped (not looped) and the reconciler is asked to converge',
      () async {
        final repo = _Repo([_remoteIngresso(), _cmd('f', 'fine', _ago(2))]);
        api.error = _status(code);
        await svc(repo).syncNow();

        expect(repo.isPending('f'), isFalse);
        expect(applied, 1);

        await svc(repo).syncNow();
        expect(api.calls, ['end'], reason: 'no retry loop');
      },
    );
  }

  test('a locally started shift keeps using the mobile batch, never the REST endpoints', () async {
    final repo = _Repo([
      _cmd('i', 'ingresso', _t0),
      _cmd('p', 'pausa', _ago(8)),
      _cmd('f', 'fine', _ago(2)),
    ]);
    await svc(repo).syncNow();

    expect(api.calls, isEmpty);
    expect(api.batches, hasLength(1));
    expect(applied, 0);
  });

  test(
    'remote shift ended by a tap, then a NEW local shift: REST for the first, batch for the second',
    () async {
      final repo = _Repo([
        _remoteIngresso(),
        _cmd('f', 'fine', _ago(2)),
        _cmd('i2', 'ingresso', _ago(1)),
      ]);
      await svc(repo).syncNow();

      expect(api.calls, ['end']);
      expect(api.batches.single.single.clientId, 'i2');
    },
  );

  test('a still-queued remote command is not marked synced by the batch path', () async {
    final repo = _Repo([
      _remoteIngresso(),
      _cmd('f', 'fine', _ago(2)),
      _cmd('i2', 'ingresso', _ago(1)),
    ]);
    api.error = _offline;
    await svc(repo).syncNow();

    expect(repo.isPending('f'), isTrue, reason: 'the offline Fine must survive the batch pass');
  });

  group('command TTL (2 minutes from the tap)', () {
    test('a command still inside the TTL is retried', () async {
      final repo = _Repo([_remoteIngresso(), _cmd('f', 'fine', _ago(100))]);
      api.error = _offline;
      final service = svc(repo);
      await service.syncNow();
      expect(repo.isPending('f'), isTrue);
      expect(notices, isEmpty);
    });

    test(
      'past the TTL it is dropped with a visible message and the reconciler is asked to converge',
      () async {
        final repo = _Repo([_remoteIngresso(), _cmd('f', 'fine', _ago(121))]);
        await svc(repo).syncNow();

        expect(api.calls, isEmpty, reason: 'the server clock would stamp a stale tap with "now"');
        expect(repo.isPending('f'), isFalse);
        expect(notices, ['Timbratura non inviata, riprova']);
        expect(applied, 1);
      },
    );
  });

  group('state check before a retry (lost response must not double-deliver)', () {
    test('a newer shift started elsewhere is NOT ended by a retried Fine', () async {
      final repo = _Repo([_remoteIngresso(), _cmd('f', 'fine', _ago(2))]);
      final service = svc(repo);
      api.error = _offline; // response lost: unknown whether the server applied it
      await service.syncNow();
      expect(api.calls, ['end']);

      api.error = null;
      // Meanwhile our shift was ended (by that first call) and ANOTHER one began on the web.
      active = [_srv(ActiveTrackerState.working, _t0.add(const Duration(hours: 2)))];
      await service.syncNow();

      expect(api.calls, ['end'], reason: 'must not end the newer shift');
      expect(repo.isPending('f'), isFalse);
      expect(applied, 1);
    });

    test('Fine whose server shift is already gone counts as done', () async {
      final repo = _Repo([_remoteIngresso(), _cmd('f', 'fine', _ago(30))]); // older than 20s
      active = const [];
      await svc(repo).syncNow();
      expect(api.calls, isEmpty);
      expect(repo.isPending('f'), isFalse);
      expect(applied, 1);
    });

    test('a command older than 20s is sent only when the state matches', () async {
      final repo = _Repo([_remoteIngresso(), _cmd('p', 'pausa', _ago(30))]);
      active = [_srv(ActiveTrackerState.working, _t0)];
      await svc(repo).syncNow();
      expect(api.calls, ['break/start']);
    });

    test('Pausa when the server is already OnBreak is done, not repeated', () async {
      final repo = _Repo([_remoteIngresso(), _cmd('p', 'pausa', _ago(30))]);
      active = [_srv(ActiveTrackerState.onBreak, _t0, startedAt: _ago(40))];
      await svc(repo).syncNow();
      expect(api.calls, isEmpty);
      expect(repo.isPending('p'), isFalse);
    });

    test('Ripresa needs the server OnBreak; already Working means done', () async {
      final base = [
        _remoteIngresso(),
        _remoteMarked('bp', 'pausa', _t0.add(const Duration(hours: 1))),
        _cmd('r', 'ripresa', _ago(30)),
      ];
      final sendRepo = _Repo(List.of(base));
      active = [_srv(ActiveTrackerState.onBreak, _t0, startedAt: _ago(3000))];
      await svc(sendRepo).syncNow();
      expect(api.calls, ['break/end']);

      final doneRepo = _Repo(List.of(base));
      active = [_srv(ActiveTrackerState.working, _t0)];
      await svc(doneRepo).syncNow();
      expect(api.calls, ['break/end'], reason: 'second run sent nothing');
      expect(doneRepo.isPending('r'), isFalse);
    });

    test('if the state cannot be read the command stays queued (never sent blind)', () async {
      final repo = _Repo([_remoteIngresso(), _cmd('f', 'fine', _ago(30))]);
      active = null; // GET /worklog/active fails
      await svc(repo).syncNow();
      expect(api.calls, isEmpty);
      expect(repo.isPending('f'), isTrue);
    });
  });

  group('restart safety: state check first, always', () {
    test(
      'a fresh service instance (restart) never resends blind a tap that is not brand new',
      () async {
        final repo = _Repo([_remoteIngresso(), _cmd('f', 'fine', _ago(10))]);
        // The previous process sent it (response lost); ANOTHER shift has begun since.
        active = [_srv(ActiveTrackerState.working, _t0.add(const Duration(hours: 2)))];
        await svc(repo).syncNow();

        expect(api.calls, isEmpty, reason: 'must not end the newer shift');
        expect(repo.isPending('f'), isFalse);
      },
    );

    test(
      'the first send of an instance on a tap younger than 3s skips the check; the next one does not',
      () async {
        var fetches = 0;
        final repo = _Repo([_remoteIngresso(), _cmd('p', 'pausa', _ago(2))]);
        final s = TimbraSyncService(
          repo: repo,
          apiClient: api,
          clock: () => _now,
          fetchActive: () async {
            fetches++;
            return active!;
          },
        );
        await s.syncNow();
        expect(api.calls, ['break/start']);
        expect(fetches, 0);

        repo.sessions.add(_cmd('f', 'fine', _ago(1)));
        await s.syncNow();
        expect(api.calls, ['break/start', 'end']);
        expect(fetches, 1, reason: 'not the first send any more: verify before sending');
      },
    );
  });

  group('batch refused with a permanent 4xx: the server decides, the queue drains', () {
    final refused = <(String, DioException, String)>[
      ('403', _problem(403, null), serverErrorMessage),
      ('400', _problem(400, null), serverErrorMessage),
      ('404', _problem(404, null), serverErrorMessage),
      ('413', _problem(413, null), serverErrorMessage),
      ('422', _problem(422, 'validation_error'), serverErrorMessage),
      ('409 other code', _problem(409, 'already_closed'), serverErrorMessage),
      (
        'payroll_period_locked (server detail)',
        _problem(409, 'payroll_period_locked', detail: 'Il periodo di settembre è chiuso.'),
        'Il periodo di settembre è chiuso.',
      ),
      (
        'payroll_period_locked (no detail)',
        _problem(400, 'payroll_period_locked'),
        payrollLockedMessage,
      ),
    ];

    for (final (name, error, message) in refused) {
      test('$name: retired (kept for support), not pending, one message, sent once', () async {
        final repo = _Repo([_cmd('i', 'ingresso', _ago(10)), _cmd('f', 'fine', _ago(5))]);
        final failing = _FailingBatchApi(error);
        final s = TimbraSyncService(
          repo: repo,
          apiClient: failing,
          onRemoteCommandsApplied: () => applied++,
          onNotice: notices.add,
          clock: () => clock,
        );

        for (var i = 0; i < 6; i++) {
          await s.syncNow();
          clock = clock.add(const Duration(hours: 1));
        }

        expect(failing.batchCalls, 1, reason: 'refused once, never retried: nothing is pending');
        expect(repo.isPending('i') || repo.isPending('f'), isFalse);
        expect(repo.sessions.map((e) => e.notes), [syncFailedMarker, syncFailedMarker]);
        expect(applied, 1, reason: 'the reconciler is told to adopt the server\'s view');
        expect(notices, [message], reason: 'ONE message per failure kind');
      });
    }

    test('401 stays transient: no message, nothing retired, retried', () async {
      final repo = _Repo([_cmd('i', 'ingresso', _ago(10))]);
      final failing = _FailingBatchApi(_status(401));
      final s = TimbraSyncService(
        repo: repo,
        apiClient: failing,
        onNotice: notices.add,
        clock: () => clock,
      );
      await s.syncNow();
      await s.syncNow();
      expect(failing.batchCalls, 2);
      expect(repo.isPending('i'), isTrue);
      expect(notices, isEmpty);
    });
  });

  group('a permanently failing batch (e.g. 409 active_session_exists)', () {
    test('is retired, the user is told how many events were kept, the server view wins', () async {
      final repo = _Repo([_cmd('i', 'ingresso', _ago(10))]);
      final failing = _FailingBatchApi(_problem(409, 'active_session_exists'));
      final service = TimbraSyncService(
        repo: repo,
        apiClient: failing,
        onRemoteCommandsApplied: () => applied++,
        onNotice: notices.add,
        clock: () => _now,
      );
      await service.syncNow();

      // The phone only suggests; the server already holds an open row, so the queue drains and the
      // office resolves it. The event stays on the device under a support-only marker.
      expect(repo.isPending('i'), isFalse);
      expect(repo.sessions.single.notes, syncFailedMarker);
      expect(notices.single, startsWith(batchConflictMessage));
      expect(notices.single, contains('1 evento conservato'));
      expect(applied, 1);

      await service.syncNow();
      expect(failing.batchCalls, 1, reason: 'nothing left to send');
    });

    test('a transient batch failure (no response) is untouched', () async {
      final repo = _Repo([_cmd('i', 'ingresso', _ago(10))]);
      final failing = _FailingBatchApi(_offline);
      await TimbraSyncService(repo: repo, apiClient: failing, onNotice: notices.add).syncNow();
      expect(repo.isPending('i'), isTrue);
      expect(notices, isEmpty);
    });
  });

  group('service not active on a shift started elsewhere', () {
    final refusals = <String, DioException>{
      '402': _problem(402, 'module_not_entitled'),
      '403 TenantSuspended': DioException(
        requestOptions: RequestOptions(),
        type: DioExceptionType.badResponse,
        response: Response(
          requestOptions: RequestOptions(),
          statusCode: 403,
          data: {'error': 'TenantSuspended'},
        ),
      ),
    };

    for (final MapEntry(key: name, value: refusal) in refusals.entries) {
      test('$name: the tap stays queued and the user is told once', () async {
        api.error = refusal;
        final repo = _Repo([_remoteIngresso(), _cmd('f', 'fine', _ago(2))]);
        final service = svc(repo);

        await service.syncNow();
        await service.syncNow();

        expect(repo.isPending('f'), isTrue, reason: 'not a verdict on the tap');
        expect(notices, [serviceInactiveMessage]);
        expect(applied, 0);

        api.error = null;
        await service.syncNow();

        expect(api.calls.last, 'end');
        expect(repo.isPending('f'), isFalse);
      });
    }
  });

  group('a 426 (build below the minimum) is not a refusal of the taps', () {
    test('batch: events stay pending and unmarked, no notice, sending stops until a manual '
        'sync', () async {
      final repo = _Repo([_cmd('i', 'ingresso', _ago(10)), _cmd('f', 'fine', _ago(5))]);
      final failing = _FailingBatchApi(_problem(426, 'app_update_required'));
      var told = 0;
      final s = TimbraSyncService(
        repo: repo,
        apiClient: failing,
        onRemoteCommandsApplied: () => applied++,
        onNotice: notices.add,
        clock: () => clock,
        onUpdateRequired: () => told++,
      );

      await s.syncNow();
      await s.syncNow();
      await s.syncNow();

      expect(told, 1);
      expect(failing.batchCalls, 1, reason: 'latched after the first 426: no tight loop');
      expect(repo.isPending('i') && repo.isPending('f'), isTrue);
      expect(repo.sessions.map((e) => e.notes), [null, null], reason: 'nothing retired');
      expect(notices, isEmpty);
      expect(applied, 0);

      await s.syncNow(manual: true);
      expect(failing.batchCalls, 2, reason: 'a manual sync tries again');
      expect(repo.isPending('i') && repo.isPending('f'), isTrue);
    });

    test('remote command: the tap stays queued (not retired), and the run stops', () async {
      api.error = _problem(426, 'app_update_required');
      final repo = _Repo([_remoteIngresso(), _cmd('f', 'fine', _ago(2))]);
      var told = 0;
      final s = TimbraSyncService(
        repo: repo,
        apiClient: api,
        onRemoteCommandsApplied: () => applied++,
        onNotice: notices.add,
        clock: () => clock,
        fetchActive: () async => active ?? (throw _offline),
        onUpdateRequired: () => told++,
      );

      await s.syncNow();
      await s.syncNow();

      expect(told, 1);
      expect(api.calls, ['end'], reason: 'sent once; the latch holds the second run back');
      expect(repo.isPending('f'), isTrue, reason: 'a 426 must not retire the Fine tap');
      expect(repo.sessions.map((e) => e.notes), [reconciledOrphanMarker, null]);
      expect(applied, 0);
      expect(notices, isEmpty);
      expect(api.batches, isEmpty);
    });
  });
}

class _FailingBatchApi extends WorklogApiClient {
  _FailingBatchApi(this.error) : super(Dio());
  final Object error;
  int batchCalls = 0;
  @override
  Future<List<UpsertSessionResponse>> upsertSessions(
    List<MobileSessionDto> s, {
    List<MobileSessionDto> breaks = const [],
  }) async {
    batchCalls++;
    throw error;
  }
}

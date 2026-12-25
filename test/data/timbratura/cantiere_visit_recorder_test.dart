// dart format width=100
//
// CantiereVisitRecorder against the real Drift log, the real sync service and a small stand-in for
// the server that keeps rows the way CantiereWorkLogController does: `start` recognises a clientId
// it already has and refuses a second open visit, `end` closes whatever is open at the time of the
// call, and the batch finds a row by clientId and only ever fills in its end.

import 'dart:async';

import 'package:dio/dio.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tasktap_mobile/core/time/business_time.dart';
import 'package:tasktap_mobile/data/local/app_database.dart';
import 'package:tasktap_mobile/data/timbratura/cantiere_session_repository.dart';
import 'package:tasktap_mobile/data/timbratura/cantiere_timbra_sync_service.dart';
import 'package:tasktap_mobile/data/timbratura/cantiere_visit_recorder.dart';
import 'package:tasktap_mobile/data/timbratura/cantiere_worklog_api_client.dart';

class _Row {
  _Row(this.clientId, this.cantiereId, this.start, [this.end]);
  final String? clientId;
  final String cantiereId;
  final DateTime start;
  DateTime? end;
}

class _Server extends CantiereWorklogApiClient {
  _Server(this.clock) : super(Dio());

  final DateTime Function() clock;
  final List<_Row> rows = [];
  final List<String> ops = [];

  /// Nothing reaches the server.
  bool offline = false;

  /// The next request is carried out, but its reply never arrives.
  bool loseNextReply = false;

  /// Refuses every start with this status.
  int? refuseStart;

  /// Refuses a batch holding a visit on this site.
  String? refuseSite;

  /// Holds a start until completed.
  Completer<void>? startGate;

  _Row? get open => rows.where((r) => r.end == null).firstOrNull;

  DioException _fail(DioExceptionType type, [int? status, Object? body]) {
    final options = RequestOptions(path: '/api/cantiereworklog');
    return DioException(
      requestOptions: options,
      type: type,
      response: status == null
          ? null
          : Response<Object?>(requestOptions: options, statusCode: status, data: body),
    );
  }

  void _reach() {
    if (offline) throw _fail(DioExceptionType.connectionError);
  }

  void _reply() {
    if (!loseNextReply) return;
    loseNextReply = false;
    throw _fail(DioExceptionType.receiveTimeout);
  }

  @override
  Future<int?> startCantiere(StartCantiereRequest request) async {
    await startGate?.future;
    _reach();
    ops.add('start');
    if (refuseStart case final status?) throw _fail(DioExceptionType.badResponse, status);
    final known = rows.any((r) => r.clientId != null && r.clientId == request.clientId);
    if (!known) {
      if (open != null) {
        throw _fail(
          DioExceptionType.badResponse,
          400,
          'You already have an active cantiere work log entry. Please end it first.',
        );
      }
      rows.add(_Row(request.clientId, request.cantiereId, request.deviceUtc ?? clock()));
    }
    _reply();
    return null;
  }

  @override
  Future<List<CantiereWorkLogDto>> getActive() async => [
    for (final r in rows)
      if (r.end == null)
        CantiereWorkLogDto(
          id: 'row',
          clientId: r.clientId,
          cantiereId: r.cantiereId,
          customerId: 'customer',
          workDate: r.start,
          startTime: '08:00:00',
        ),
  ];

  @override
  Future<int?> endCantiere([EndCantiereRequest? request]) async {
    _reach();
    ops.add('end');
    final row = open;
    if (row == null) throw _fail(DioExceptionType.badResponse, 404);
    row.end = request?.deviceUtc ?? clock();
    _reply();
    return null;
  }

  @override
  Future<List<CantiereMobileSessionResult>> upsertSessions(
    List<CantiereMobileSessionDto> sessions,
  ) async {
    _reach();
    ops.add('batch');
    if (sessions.any((s) => s.cantiereId == refuseSite)) {
      throw _fail(DioExceptionType.badResponse, 409);
    }
    for (final s in sessions) {
      final row = rows.where((r) => r.clientId == s.clientId).firstOrNull;
      if (row == null) {
        rows.add(_Row(s.clientId, s.cantiereId, s.startTime.toUtc(), s.endTime?.toUtc()));
      } else {
        row.end ??= s.endTime?.toUtc();
      }
    }
    _reply();
    return const [];
  }
}

void main() {
  late AppDatabase db;
  late DateTime now;
  late _Server server;
  late CantiereSessionRepository repo;
  late CantiereTimbraSyncService sync;
  late CantiereVisitRecorder recorder;

  DateTime clock() => now;

  /// The app's objects, as built on a launch: the database is all that survives.
  void launch() {
    final businessTime = BusinessTime.fallback(clock: clock);
    repo = CantiereSessionRepository(db, businessTime: businessTime);
    sync = CantiereTimbraSyncService(
      repo: repo,
      apiClient: server,
      clock: clock,
      businessTime: businessTime,
    );
    recorder = CantiereVisitRecorder(repo: repo, apiClient: server, sync: sync);
  }

  setUp(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    db = AppDatabase(NativeDatabase.memory());
    now = DateTime.utc(2026, 11, 10, 7);
    server = _Server(clock);
    launch();
  });
  tearDown(() => db.close());

  Future<SiteVisitOutcome> start(String id, {String site = 'site-a'}) => recorder.start(
    visitId: id,
    tappedAt: now,
    cantiereId: site,
    customerId: 'customer',
  );

  Future<SiteVisitOutcome> stop({DateTime? visitStart, String site = 'site-a'}) => recorder.stop(
    tappedAt: now,
    visitStart: visitStart ?? now.subtract(const Duration(hours: 1)),
    cantiereId: site,
  );

  Future<List<CantierePunche>> pending() => repo.getPendingEvents();

  /// Lets the syncs nobody awaits finish.
  Future<void> settle() async {
    await pumpEventQueue();
    await sync.syncNow();
  }

  test('clock in online, clock out offline: the visit ends when the worker stopped', () async {
    expect((await start('v1')).delivery, SiteVisitDelivery.sent);

    now = DateTime.utc(2026, 11, 10, 15, 30);
    server.offline = true;
    expect((await stop()).delivery, SiteVisitDelivery.queued);
    expect(server.open, isNotNull);

    now = DateTime.utc(2026, 11, 10, 19);
    server.offline = false;
    await sync.syncNow();

    expect(server.rows, hasLength(1));
    expect(server.rows.single.start, DateTime.utc(2026, 11, 10, 7));
    expect(server.rows.single.end, DateTime.utc(2026, 11, 10, 15, 30));
    expect(server.ops, isNot(contains('end')));
    expect(await pending(), isEmpty);
  });

  test('clock in and out online: one visit, both times', () async {
    await start('v1');
    now = DateTime.utc(2026, 11, 10, 15, 30);

    expect((await stop()).delivery, SiteVisitDelivery.sent);

    expect(server.rows.single.end, now);
    expect(await pending(), isEmpty);
  });

  test('a start whose reply was lost does not open a second visit', () async {
    server.loseNextReply = true;
    expect((await start('v1')).delivery, SiteVisitDelivery.queued);
    await settle();

    expect(server.rows, hasLength(1));
    expect(await pending(), isEmpty);

    now = DateTime.utc(2026, 11, 10, 15);
    await stop();
    expect(server.rows, hasLength(1));
    expect(server.rows.single.end, now);
  });

  test('the same start sent twice through the online route is one visit', () async {
    final request = StartCantiereRequest(
      cantiereId: 'site-a',
      customerId: 'customer',
      clientId: 'v1',
      deviceUtc: now,
    );
    await server.startCantiere(request);
    await server.startCantiere(request);
    expect(request.toJson()['clientId'], 'v1');
    expect(server.rows, hasLength(1));
  });

  test('a server fault on the start keeps the punch', () async {
    server.refuseStart = 503;
    expect((await start('v1')).delivery, SiteVisitDelivery.queued);
    await settle();
    expect(server.rows.single.start, DateTime.utc(2026, 11, 10, 7));
  });

  test('a refused start leaves nothing behind', () async {
    server.refuseStart = 403;
    await expectLater(start('v1'), throwsA(isA<DioException>()));
    await settle();
    expect(server.rows, isEmpty);
    expect(await repo.getLatestPunch(), isNull);
  });

  test('a background sync does not carry a start the server may still refuse', () async {
    server
      ..startGate = Completer<void>()
      ..refuseStart = 403;
    final starting = start('v1');
    final refused = expectLater(starting, throwsA(isA<DioException>()));
    await pumpEventQueue();

    await sync.syncNow();
    expect(server.ops, isEmpty);

    server.startGate!.complete();
    await refused;
    await settle();
    expect(server.rows, isEmpty);
  });

  test('a stop tapped while its start is being refused ends no other visit', () async {
    server
      ..rows.add(_Row(null, 'site-b', now.subtract(const Duration(hours: 2))))
      ..startGate = Completer<void>();
    final refused = expectLater(start('v1'), throwsA(isA<DioException>()));
    await pumpEventQueue();
    final stopped = expectLater(stop(), throwsA(isA<DioException>()));

    server.startGate!.complete();
    await refused;
    await stopped;
    expect(server.open?.cantiereId, 'site-b');
  });

  test('a second start on a phone with a visit open is not recorded', () async {
    await start('v1');
    now = now.add(const Duration(minutes: 5));
    await expectLater(start('v2'), throwsA(isA<SiteVisitAlreadyOpen>()));
    expect(server.rows, hasLength(1));
  });

  group('an old close still queued while a newer visit is started', () {
    test('of a visit this phone opened: both keep their own times', () async {
      await start('v1');
      now = DateTime.utc(2026, 11, 10, 10);
      server.offline = true;
      await stop();

      now = DateTime.utc(2026, 11, 10, 11);
      server.offline = false;
      expect((await start('v2', site: 'site-b')).delivery, SiteVisitDelivery.sent);

      expect(server.rows.map((r) => r.clientId), ['v1', 'v2']);
      expect(server.rows.first.end, DateTime.utc(2026, 11, 10, 10));
      expect(server.open?.start, DateTime.utc(2026, 11, 10, 11));
      expect(server.ops, isNot(contains('end')));
    });

    test('with no clock-in on this phone: it goes first, and the new visit stays open', () async {
      server.rows.add(_Row(null, 'site-a', DateTime.utc(2026, 11, 10, 6)));
      now = DateTime.utc(2026, 11, 10, 10);
      server.offline = true;
      expect((await stop()).delivery, SiteVisitDelivery.queued);
      await pumpEventQueue();
      now = DateTime.utc(2026, 11, 10, 11);
      expect((await start('v2', site: 'site-b')).delivery, SiteVisitDelivery.queued);
      await pumpEventQueue();

      now = DateTime.utc(2026, 11, 10, 12);
      server.offline = false;
      await sync.syncNow();

      expect(server.ops, ['end', 'batch']);
      expect(server.rows.first.end, isNotNull);
      expect(server.open?.clientId, 'v2');
    });

    test('with no clock-in on this phone, overtaken by a visit the server has open: held', () async {
      await repo.addEvent(
        id: 'old-out',
        eventTime: DateTime.utc(2026, 11, 9, 16),
        eventType: 'uscita',
      );
      await repo.addEvent(
        id: 'v2',
        eventTime: DateTime.utc(2026, 11, 10, 6),
        eventType: 'ingresso',
        cantiereId: 'site-b',
        customerId: 'customer',
      );
      await repo.markSynced(['v2']);
      server.rows.add(_Row('v2', 'site-b', DateTime.utc(2026, 11, 10, 6)));

      await sync.syncNow();
      await sync.syncNow(manual: true);

      expect(server.ops, isEmpty);
      expect(server.open?.clientId, 'v2');
      expect((await sync.heldForOffice()).map((e) => e.id), ['old-out']);

      // The newer visit still closes, at its own time.
      await stop(site: 'site-b');
      expect(server.rows.single.end, now);
      expect(server.ops, ['batch']);
    });
  });

  group('app restart', () {
    test('between start and stop: the visit is still open here and closes by its own id', () async {
      await start('v1');
      launch();
      expect((await repo.getLatestPunch())?.id, 'v1');

      now = DateTime.utc(2026, 11, 10, 15);
      server.offline = true;
      await stop();
      launch();
      now = DateTime.utc(2026, 11, 10, 18);
      server.offline = false;
      await sync.syncNow();

      expect(server.rows.single.end, DateTime.utc(2026, 11, 10, 15));
      expect(server.ops, isNot(contains('end')));
    });

    test('while the start was being sent: the punch is not lost, nor doubled', () async {
      server.startGate = Completer<void>();
      final abandoned = start('v1');
      await pumpEventQueue();

      launch();
      await sync.syncNow();
      expect(server.rows.single.clientId, 'v1');

      server.startGate!.complete();
      await abandoned;
      expect(server.rows, hasLength(1));
    });
  });

  test('an overnight visit started online and stopped offline is one closed visit', () async {
    now = DateTime.utc(2026, 11, 10, 21);
    await start('v1');

    now = DateTime.utc(2026, 11, 11, 5);
    server.offline = true;
    await stop(visitStart: DateTime.utc(2026, 11, 10, 21));
    now = DateTime.utc(2026, 11, 11, 9);
    server.offline = false;
    await sync.syncNow();

    expect(server.rows, hasLength(1));
    expect(server.rows.single.start, DateTime.utc(2026, 11, 10, 21));
    expect(server.rows.single.end, DateTime.utc(2026, 11, 11, 5));
    expect(server.ops, ['start', 'batch']);
    expect(await pending(), isEmpty);
  });

  test('stopping twice keeps the first time', () async {
    await start('v1');
    now = DateTime.utc(2026, 11, 10, 15);
    server.offline = true;
    await stop();

    now = DateTime.utc(2026, 11, 10, 16);
    server.offline = false;
    await stop(visitStart: DateTime.utc(2026, 11, 10, 7));

    expect(server.rows.single.end, DateTime.utc(2026, 11, 10, 15));
    expect(server.ops, isNot(contains('end')));
  });

  test('a visit only the server has is ended online with the time of the tap', () async {
    server.rows.add(_Row(null, 'site-a', DateTime.utc(2026, 11, 10, 6)));
    expect((await stop()).delivery, SiteVisitDelivery.sent);
    expect(server.rows.single.end, now);
    expect(await pending(), isEmpty);
  });

  test('stopping another site does not close the visit open on this phone', () async {
    await start('v1');
    now = now.add(const Duration(hours: 1));
    server.offline = true;
    await expectLater(stop(site: 'site-b'), throwsA(isA<DioException>()));
    expect((await repo.getLatestPunch())?.id, 'v1');
  });

  test('a clock-out is sent at once even after the automatic retries gave up', () async {
    await start('v1');
    server.offline = true;
    now = DateTime.utc(2026, 11, 10, 15);
    await stop();
    for (var i = 0; i < 6; i++) {
      now = now.add(const Duration(hours: 1));
      await sync.syncNow();
    }
    server.offline = false;
    await sync.syncNow();
    expect(server.open, isNotNull, reason: 'the automatic sweep is spent');

    now = now.add(const Duration(minutes: 1));
    expect((await start('v2')).delivery, SiteVisitDelivery.sent);
    expect(server.rows.first.end, DateTime.utc(2026, 11, 10, 15));
  });

  test('a refused visit sent together with a good one holds only itself', () async {
    server
      ..offline = true
      ..refuseSite = 'site-bad';
    final times = <DateTime>[];
    for (final site in ['site-bad', 'site-good']) {
      await start(site, site: site);
      await pumpEventQueue();
      now = now.add(const Duration(hours: 1));
      await stop(site: site);
      times.add(now);
      now = now.add(const Duration(hours: 1));
    }
    server.offline = false;

    await sync.syncNow(manual: true);
    await sync.syncNow(manual: true);

    expect(server.rows.single.cantiereId, 'site-good');
    expect(server.rows.single.end, times.last);
    expect((await pending()).map((e) => e.syncError), everyElement(isNotNull));
    expect(await pending(), hasLength(2));
  });

  group('a start refused because a visit is already open', () {
    /// This phone's visit 'v1', stopped here, whose clock-out the server has refused.
    Future<void> refusedStop() async {
      await start('v1');
      now = now.add(const Duration(hours: 1));
      server.refuseSite = 'site-a';
      await stop();
      server.refuseSite = null;
      now = now.add(const Duration(hours: 1));
    }

    test('is kept when that visit is one already stopped here', () async {
      await refusedStop();
      expect((await start('v2', site: 'site-b')).delivery, SiteVisitDelivery.queued);
    });

    test('is refused when it is another one', () async {
      await refusedStop();
      server.rows.single.end = now;
      server.rows.add(_Row(null, 'site-c', now));
      await expectLater(start('v2', site: 'site-b'), throwsA(isA<DioException>()));
      await settle();
      expect(server.rows, hasLength(2));
    });
  });

  test('a refused visit does not hold back the clock-out of a later one', () async {
    server
      ..offline = true
      ..refuseSite = 'site-bad';
    await start('bad', site: 'site-bad');
    await pumpEventQueue();
    now = now.add(const Duration(hours: 1));
    await stop(site: 'site-bad');
    server.offline = false;
    now = now.add(const Duration(hours: 1));
    await sync.syncNow();
    expect((await pending()).every((e) => e.syncError != null), isTrue);

    await start('good');
    now = now.add(const Duration(hours: 1));
    expect((await stop()).delivery, SiteVisitDelivery.sent);
    expect(server.rows.single.clientId, 'good');
    expect(server.rows.single.end, now);
    expect((await pending()).map((e) => e.id), contains('bad'));
  });
}

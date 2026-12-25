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
import 'package:tasktap_mobile/core/time/work_time.dart' show formatTimeSpan;
import 'package:tasktap_mobile/data/auth/unsent_work_counter.dart';
import 'package:tasktap_mobile/data/local/app_database.dart';
import 'package:tasktap_mobile/data/timbratura/cantiere_session_repository.dart';
import 'package:tasktap_mobile/data/timbratura/cantiere_timbra_sync_service.dart';
import 'package:tasktap_mobile/data/timbratura/cantiere_visit_recorder.dart';
import 'package:tasktap_mobile/data/timbratura/cantiere_work_log_reconciler.dart';
import 'package:tasktap_mobile/data/timbratura/cantiere_worklog_api_client.dart';
import 'package:tasktap_mobile/data/timbratura/site_stop_notice.dart';

class _Row {
  _Row(this.clientId, this.cantiereId, this.start, [this.end, this.description]);
  final String? clientId;
  final String cantiereId;
  final DateTime start;
  late final id = 'row-${identityHashCode(this)}';
  DateTime? end;
  String? description;
}

/// Who is signed in on the phone.
String? _signedIn;

class _Server extends CantiereWorklogApiClient {
  _Server(this.clock) : super(Dio(), currentUserId: () async => _signedIn);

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

  /// Fails every batch holding a visit on this site, as a text too long for its column does.
  String? breakSite;

  /// What happens on the server right after it has said what is open.
  void Function()? afterQuestion;

  /// Refuses to say what is open.
  bool refuseQuestions = false;

  /// A ticket deleted since.
  String? deletedTicket;

  /// What the next `end` answers instead of closing anything.
  (int, Object?)? endAnswer;

  /// Whether `end` tells that the visit was closed before, and when. An older server does not.
  bool saysAlreadyClosed = true;

  final List<CantiereMobileSessionDto> sent = [];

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
  Future<List<CantiereWorkLogDto>> getActive() async {
    _reach();
    if (refuseQuestions) throw _fail(DioExceptionType.badResponse, 403);
    final answer = [
      for (final r in rows)
        if (r.end == null)
          CantiereWorkLogDto(
            id: r.id,
            userId: 'me',
            clientId: r.clientId,
            cantiereId: r.cantiereId,
            customerId: 'customer',
            workDate: _label(r.start).$1,
            startTime: formatTimeSpan(_label(r.start).$2),
          ),
    ];
    afterQuestion?.call();
    return answer;
  }

  /// The server keeps and answers Rome wall-clock times.
  (DateTime, Duration) _label(DateTime t) => BusinessTime.fallback().legacyLabelOf(t);

  @override
  Future<EndCantiereResult> endCantiere([EndCantiereRequest? request]) async {
    _reach();
    ops.add('end');
    if (endAnswer case (final status, final body)) {
      throw _fail(DioExceptionType.badResponse, status, body);
    }
    final id = request?.workLogId;
    final row = id == null ? open : rows.where((r) => r.id == id).firstOrNull;
    if (row == null) throw _fail(DioExceptionType.badResponse, 404);
    if (row.end case final end?) {
      return saysAlreadyClosed
          ? EndCantiereResult(alreadyClosedAt: _label(end).$2)
          : const EndCantiereResult();
    }
    row.end = (request?.deviceUtc ?? clock()).toUtc();
    row.description = request?.description ?? row.description;
    _reply();
    // Measured from the receipt, so a close that waited looks like a wrong clock.
    final gap = row.end!.difference(clock()).inSeconds;
    return EndCantiereResult(clockDisagreementSeconds: gap.abs() > 600 ? gap : null);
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
    if (sessions.any((s) => s.cantiereId == breakSite)) {
      throw _fail(DioExceptionType.badResponse, 500);
    }
    if (deletedTicket != null && sessions.any((s) => s.ticketId == deletedTicket)) {
      throw _fail(DioExceptionType.badResponse, 404);
    }
    sent.addAll(sessions);
    for (final s in sessions) {
      final row = rows.where((r) => r.clientId == s.clientId).firstOrNull;
      if (row == null) {
        rows.add(
          _Row(s.clientId, s.cantiereId, s.startTime.toUtc(), s.endTime?.toUtc(), s.description),
        );
      } else if (row.end == null && s.endTime != null) {
        row.end = s.endTime!.toUtc();
        row.description = s.description ?? row.description;
      }
    }
    _reply();
    return [
      for (final s in sessions)
        for (final r in rows.where((r) => r.clientId == s.clientId))
          CantiereMobileSessionResult(
            clientId: s.clientId,
            cantiereWorkLogId: 'row',
            startTime: _label(r.start).$1.add(_label(r.start).$2),
            // The start's day, whenever the visit ended.
            endTime: r.end == null ? null : _label(r.start).$1.add(_label(r.end!).$2),
            isActive: r.end == null,
          ),
    ];
  }
}

void main() {
  late AppDatabase db;
  late DateTime now;
  late _Server server;
  late CantiereSessionRepository repo;
  late CantiereTimbraSyncService sync;
  late CantiereVisitRecorder recorder;
  late List<int> clockWarnings;

  DateTime clock() => now;

  /// The app's objects, as built on a launch: the database is all that survives.
  void launch({Duration positionTimeout = const Duration(seconds: 30)}) {
    final businessTime = BusinessTime.fallback(clock: clock);
    repo = CantiereSessionRepository(db, businessTime: businessTime);
    sync = CantiereTimbraSyncService(
      repo: repo,
      apiClient: server,
      clock: clock,
      businessTime: businessTime,
      onClockDisagreement: clockWarnings.add,
    );
    recorder = CantiereVisitRecorder(
      repo: repo,
      apiClient: server,
      sync: sync,
      onClockDisagreement: clockWarnings.add,
      positionTimeout: positionTimeout,
    );
  }

  setUp(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    db = AppDatabase(NativeDatabase.memory());
    now = DateTime.utc(2026, 11, 10, 7);
    server = _Server(clock);
    clockWarnings = [];
    _signedIn = 'me';
    launch();
  });
  tearDown(() => db.close());

  Future<SiteVisitOutcome> start(
    String id, {
    String site = 'site-a',
    String? ticketId,
    String? description,
    Future<SitePosition?>? position,
  }) => recorder.start(
    visitId: id,
    tappedAt: now,
    cantiereId: site,
    customerId: 'customer',
    ticketId: ticketId,
    description: description,
    position: position,
  );

  Future<SiteVisitOutcome> stop({
    DateTime? visitStart,
    String site = 'site-a',
    _Row? visit,
    String? description,
    Future<SitePosition?>? position,
  }) => recorder.stop(
    tappedAt: now,
    visitStart: visitStart ?? visit?.start ?? now.subtract(const Duration(hours: 1)),
    cantiereId: visit?.cantiereId ?? site,
    workLogId: visit?.id,
    description: description,
    position: position,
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
      expect(server.rows.first.end, DateTime.utc(2026, 11, 10, 10));
      expect(server.open?.clientId, 'v2');
      expect(clockWarnings, isEmpty, reason: 'the close waited, the clock is right');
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

  group('a visit opened by somebody else is ended by name', () {
    final began = DateTime.utc(2026, 11, 10, 6);

    test('with a key (a lead), at the time of the tap', () async {
      server.rows.add(_Row('lead-key', 'site-a', began));
      expect((await stop()).delivery, SiteVisitDelivery.sent);
      // Never the batch: it creates a visit for a key it does not find.
      expect(server.ops, ['end']);
      expect(server.rows.single.end, now);
      expect(await pending(), isEmpty);
    });

    test('with a key, stopped without signal: still the time of the tap, no warning', () async {
      server
        ..rows.add(_Row('lead-key', 'site-a', began))
        ..offline = true;
      final tapped = now;
      expect((await stop()).delivery, SiteVisitDelivery.queued);
      await settle();
      now = now.add(const Duration(hours: 5));
      server.offline = false;
      await sync.syncNow();
      expect(server.ops, ['end']);
      expect(server.rows.single.end, tapped);
      expect(clockWarnings, isEmpty);
      expect(await pending(), isEmpty);
    });

    test('without a key (a badge), by its row', () async {
      server.rows.add(_Row(null, 'site-a', began));
      expect((await stop()).delivery, SiteVisitDelivery.sent);
      expect(server.ops, ['end']);
      expect(server.rows.single.end, now);
    });

    for (final key in [null, 'lead-key']) {
      test('closed and replaced while being asked about: the new one stays open '
          '(key: $key)', () async {
        final old = _Row(key, 'site-a', began);
        final closed = now.subtract(const Duration(minutes: 30));
        server
          ..rows.add(old)
          ..afterQuestion = () {
            server.afterQuestion = null;
            old.end = closed;
            server.rows.add(_Row('new', 'site-b', now.subtract(const Duration(minutes: 20))));
          };
        await stop();
        expect(old.end, closed);
        expect(server.open?.clientId, 'new');
        expect(await pending(), isEmpty);
      });
    }

    test('not while the user is unknown, nor for one who has just signed in instead', () async {
      server.rows.add(_Row('lead-key', 'site-a', began));
      server.afterQuestion = () => _signedIn = 'other';
      expect((await stop()).delivery, SiteVisitDelivery.queued);
      _signedIn = null;
      await settle();
      expect(server.ops, isEmpty);
      expect((await pending()).single.syncError, isNull);

      server.afterQuestion = null;
      _signedIn = 'me';
      final tapped = now;
      now = now.add(const Duration(minutes: 10));
      await sync.syncNow();
      expect(server.rows.single.end, tapped);
      expect(await pending(), isEmpty);
    });

    test('gone meanwhile (404): the tap is kept for the office, nothing else closed', () async {
      final old = _Row(null, 'site-a', began);
      server
        ..rows.add(old)
        ..afterQuestion = () {
          server.rows
            ..remove(old)
            ..add(_Row('new', 'site-b', began));
        };
      final outcome = await stop();
      expect(outcome.delivery, SiteVisitDelivery.refused);
      expect(outcome.refusal, siteVisitUnknownMessage);
      expect((await pending()).single.eventTime.toUtc(), now);
      expect(server.open?.clientId, 'new');
    });

    test('gone meanwhile (404), from the queue: not taken as delivered', () async {
      server
        ..rows.add(_Row(null, 'site-a', began))
        ..offline = true;
      await stop();
      await settle();
      now = now.add(const Duration(hours: 1));
      server
        ..offline = false
        ..endAnswer = (404, null);
      await sync.syncNow();
      expect((await pending()).single.syncError, siteVisitUnknownMessage);
    });
  });

  group('a stop that names its visit', () {
    late _Row theirs;
    setUp(() {
      theirs = _Row(null, 'site-b', DateTime.utc(2026, 11, 10, 6));
      server.rows.add(theirs);
    });

    /// A visit of this phone's own, begun before the server had the other one.
    Future<_Row> startMine() async {
      server.rows.clear();
      await start('v1');
      server.rows.add(theirs);
      return server.rows.first;
    }

    test('ends that one and leaves the visit open on this phone running', () async {
      final mine = await startMine();
      now = now.add(const Duration(hours: 1));
      expect((await stop(visit: theirs)).delivery, SiteVisitDelivery.sent);
      expect(theirs.end, now);
      expect(server.open?.clientId, 'v1');
      expect((await repo.getLatestPunch())?.id, 'v1');

      now = now.add(const Duration(hours: 1));
      expect((await stop()).delivery, SiteVisitDelivery.sent);
      expect(mine.end, now);
    });

    test('the same without signal: kept, and both end at their own time', () async {
      final mine = await startMine();
      server.offline = true;
      final first = now = now.add(const Duration(hours: 1));
      expect((await stop(visit: theirs)).delivery, SiteVisitDelivery.queued);
      expect((await repo.getLatestPunch())?.id, 'v1');
      final second = now = now.add(const Duration(hours: 1));
      expect((await stop()).delivery, SiteVisitDelivery.queued);
      await pumpEventQueue();

      server.offline = false;
      now = now.add(const Duration(hours: 3));
      await sync.syncNow();
      expect(theirs.end, first);
      expect(mine.end, second);
      expect(server.rows, hasLength(2));
      expect(await pending(), isEmpty);
      expect(clockWarnings, isEmpty);
    });

    test('on the site of an own visit still waiting to be sent whole: it ends too', () async {
      server
        ..rows.clear()
        ..offline = true;
      await start('v1');
      final first = now = now.add(const Duration(hours: 1));
      await stop();
      await pumpEventQueue();

      // The lead's, on the same site and begun before that stop.
      theirs = _Row(null, 'site-a', DateTime.utc(2026, 11, 10, 6));
      server.rows.add(theirs);
      final second = now = now.add(const Duration(hours: 1));
      expect((await stop(visit: theirs)).delivery, SiteVisitDelivery.queued);
      expect(await pending(), hasLength(3));
      await pumpEventQueue();

      server.offline = false;
      now = now.add(const Duration(hours: 1));
      await sync.syncNow();
      expect(theirs.end, second);
      expect(server.rows.singleWhere((r) => r.clientId == 'v1').end, first);
      expect(await pending(), isEmpty);
    });

    test('several others open: only the one named ends', () async {
      final other = _Row('k', 'site-b', DateTime.utc(2026, 11, 10, 6, 30));
      server.rows.add(other);
      expect((await stop(visit: theirs)).delivery, SiteVisitDelivery.sent);
      expect(theirs.end, now);
      expect(other.end, isNull);
    });

    test('closed meanwhile and only a newer one open: delivered, not stuck', () async {
      server.offline = true;
      await stop(visit: theirs);
      await pumpEventQueue();
      final closed = theirs.end = now.add(const Duration(minutes: 5));
      server
        ..offline = false
        ..rows.add(_Row(null, 'site-b', now.add(const Duration(minutes: 10))));
      now = now.add(const Duration(hours: 1));
      await sync.syncNow();
      expect(await pending(), isEmpty);
      expect(theirs.end, closed);
      expect(server.open, isNotNull);
    });

    test('a lost reply is repeated by the same name', () async {
      server.loseNextReply = true;
      final tapped = now;
      expect((await stop(visit: theirs)).delivery, SiteVisitDelivery.queued);
      server.rows.add(_Row(null, 'site-b', now.add(const Duration(minutes: 1))));
      now = now.add(const Duration(hours: 1));
      await sync.syncNow();
      expect(theirs.end, tapped);
      expect(server.open, isNotNull);
      expect(await pending(), isEmpty);
    });

    test('a waiting stop of another visit on the same site keeps its own name', () async {
      final other = _Row('k', 'site-b', DateTime.utc(2026, 11, 10, 6, 30));
      server.rows.add(other);
      final first = now;
      await repo.addEvent(
        id: 'out',
        eventTime: now,
        eventType: 'uscita',
        cantiereId: 'site-b',
        workLogId: other.id,
      );
      now = now.add(const Duration(minutes: 5));
      expect((await stop(visit: theirs)).delivery, SiteVisitDelivery.sent);
      expect(other.end, first);
      expect(theirs.end, now);
    });

    test('already closed when tapped: said, not reported as recorded', () async {
      theirs.end = now.subtract(const Duration(minutes: 5));
      expect((await stop(visit: theirs)).delivery, SiteVisitDelivery.closedElsewhere);
      expect(await pending(), isEmpty);
    });

    test('needs neither the list of open visits nor to know the user', () async {
      _signedIn = null;
      expect((await stop(visit: theirs)).delivery, SiteVisitDelivery.sent);
      expect(theirs.end, now);
    });

    test('tapped again after a refusal: sent with the first time and the last note', () async {
      server.endAnswer = (400, null);
      final tapped = now;
      expect((await stop(visit: theirs)).delivery, SiteVisitDelivery.refused);
      expect(theirs.end, isNull);

      server.endAnswer = null;
      now = now.add(const Duration(hours: 1));
      expect((await stop(visit: theirs, description: 'fine')).delivery, SiteVisitDelivery.sent);
      expect(theirs.end, tapped);
      expect(theirs.description, 'fine');
      expect(await pending(), isEmpty);
    });

    test('a refused one goes out with a manual sync', () async {
      server.endAnswer = (400, null);
      final tapped = now;
      await stop(visit: theirs);
      server.endAnswer = null;
      now = now.add(const Duration(hours: 1));
      await sync.syncNow();
      expect(theirs.end, isNull);
      await sync.syncNow(manual: true);
      expect(theirs.end, tapped);
    });

    test('on a phone running behind the server, never ends before the start', () async {
      theirs = _Row(null, 'site-b', now.add(const Duration(minutes: 3)));
      server.rows
        ..clear()
        ..add(theirs);
      await stop(visit: theirs);
      expect(theirs.end, theirs.start.add(const Duration(seconds: 1)));
    });

    test('a clock-in made while it waits goes after it', () async {
      server.offline = true;
      await stop(visit: theirs);
      await pumpEventQueue();
      server.offline = false;
      now = now.add(const Duration(hours: 1));
      expect((await start('v1')).delivery, SiteVisitDelivery.sent);
      expect(theirs.end, isNotNull);
      expect(server.open?.clientId, 'v1');
      expect(server.ops, ['end', 'start']);
    });
  });

  test('without the name, another site is still found with both open, and kept offline', () async {
    await start('v1');
    final theirs = _Row(null, 'site-b', now);
    server.rows.add(theirs);
    now = now.add(const Duration(hours: 1));
    server.offline = true;
    expect((await stop(site: 'site-b')).delivery, SiteVisitDelivery.queued);
    expect((await repo.getLatestPunch())?.id, 'v1');
    await pumpEventQueue();
    server.offline = false;
    final tapped = now;
    now = now.add(const Duration(hours: 1));
    await sync.syncNow();
    expect(theirs.end, tapped);
    expect(server.open?.clientId, 'v1');
  });

  test('hours without signal do not use up the automatic retries', () async {
    await start('v1');
    server.offline = true;
    now = DateTime.utc(2026, 11, 10, 15);
    await stop();
    for (var i = 0; i < 60; i++) {
      now = now.add(const Duration(minutes: 1));
      await sync.syncNow();
    }
    server.offline = false;
    now = now.add(const Duration(minutes: 1));
    await sync.syncNow();
    expect(server.rows.single.end, DateTime.utc(2026, 11, 10, 15));
  });

  test('a clock-out is sent at once by the next tap, whatever the backoff', () async {
    await start('v1');
    server.breakSite = 'site-a';
    now = DateTime.utc(2026, 11, 10, 15);
    await stop();
    server.breakSite = null;
    await sync.syncNow();
    expect(server.open, isNotNull, reason: 'the automatic sweep is waiting');

    now = now.add(const Duration(seconds: 1));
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

  group('a visit somebody else has already closed', () {
    final closed = DateTime.utc(2026, 11, 10, 9);

    test('and opened another: the stop ends the one the technician is on', () async {
      await start('v1');
      server.rows.single.end = closed;
      server.rows.add(_Row(null, 'site-b', closed));
      now = DateTime.utc(2026, 11, 10, 15);

      expect((await stop()).delivery, SiteVisitDelivery.sent);

      expect(server.rows.first.end, closed);
      expect(server.rows.last.end, now);
      expect(await pending(), isEmpty);
    });

    test('the same, sent hours later and after a failure in between', () async {
      await start('v1');
      server.offline = true;
      now = DateTime.utc(2026, 11, 10, 15);
      await stop();
      server
        ..offline = false
        ..rows.single.end = closed
        ..rows.add(_Row(null, 'site-b', closed))
        ..endAnswer = (503, null);
      now = DateTime.utc(2026, 11, 10, 18);
      await sync.syncNow();
      expect(await pending(), hasLength(1));

      server.endAnswer = null;
      now = DateTime.utc(2026, 11, 10, 19);
      await sync.syncNow();
      expect(server.rows.last.end, DateTime.utc(2026, 11, 10, 15));
      expect(clockWarnings, isEmpty);
      expect(await pending(), isEmpty);
    });

    test('and nothing else open: not reported as recorded', () async {
      await start('v1');
      server.rows.single.end = closed;
      now = DateTime.utc(2026, 11, 10, 15);
      final outcome = await stop();
      expect(outcome.delivery, SiteVisitDelivery.closedElsewhere);
      expect(outcome.closedAt, '10:00');
      expect(server.rows.single.end, closed);
    });

    test('a visit begun after the tap is left open', () async {
      await start('v1');
      server.offline = true;
      now = DateTime.utc(2026, 11, 10, 15);
      await stop();
      server
        ..offline = false
        ..rows.single.end = closed
        ..rows.add(_Row(null, 'site-b', DateTime.utc(2026, 11, 10, 16)));
      now = DateTime.utc(2026, 11, 10, 17);
      await sync.syncNow();
      expect(server.open?.cantiereId, 'site-b');
      expect(await pending(), isEmpty);
    });

    test('several still open: none is guessed at, and the tap is kept', () async {
      await start('v1');
      server
        ..rows.single.end = closed
        ..rows.add(_Row(null, 'site-b', closed))
        ..rows.add(_Row(null, 'site-c', closed));
      now = DateTime.utc(2026, 11, 10, 15);
      final outcome = await stop();
      expect(outcome.delivery, SiteVisitDelivery.refused);
      expect(outcome.refusal, siteStopForOfficeMessage);
      expect(server.rows.where((r) => r.end == null), hasLength(2));
      expect((await pending()).single.eventTime.toUtc(), now);
    });

    test('an older one and a newer one open: the older is not taken for the one meant', () async {
      await start('v1');
      server.offline = true;
      now = DateTime.utc(2026, 11, 10, 15);
      final tapped = now;
      await stop();
      server
        ..offline = false
        ..rows.single.end = closed
        ..rows.add(_Row(null, 'site-b', closed))
        ..rows.add(_Row(null, 'site-c', DateTime.utc(2026, 11, 10, 16)));
      now = DateTime.utc(2026, 11, 10, 17);
      await sync.syncNow();
      expect(server.rows.where((r) => r.end == null), hasLength(2));
      expect((await pending()).single.syncError, siteStopForOfficeMessage);
      expect((await pending()).single.eventTime.toUtc(), tapped);
    });

    test('an overnight visit closed by this phone is not taken for one', () async {
      now = DateTime.utc(2026, 11, 10, 21);
      await start('v1');
      now = DateTime.utc(2026, 11, 11, 5);
      final outcome = await stop(visitStart: DateTime.utc(2026, 11, 10, 21));
      expect(outcome.delivery, SiteVisitDelivery.sent);
      expect(server.ops, ['start', 'batch']);
    });

    test('the phone lets go of it even while another visit is open', () async {
      await start('v1');
      server.rows.single.end = closed;
      server.rows.add(_Row('other', 'site-b', closed));
      await CantiereWorkLogReconciler(repo: repo, apiClient: server).reconcile();
      expect(await repo.getLatestPunch(), isNull);
    });
  });

  group('the notice that a stop was not used', () {
    final tapped = DateTime.utc(2026, 11, 10, 16);
    final closed = DateTime.utc(2026, 11, 10, 11);
    late _Row theirs;

    setUp(() {
      theirs = _Row(null, 'site-b', DateTime.utc(2026, 11, 10, 6));
      server.rows.add(theirs);
    });

    /// Read through a new object, as after a restart.
    Future<List<SiteStopNotice>> notices() =>
        SiteStopNotices(db, repo, BusinessTime.fallback()).watch().first;

    Future<void> addSite(String id) => db
        .into(db.cantieri)
        .insert(
          CantieriCompanion.insert(id: id, tenantId: 't', createdAt: tapped, name: 'Via Roma'),
        );

    /// Stops [visit] with no signal; it is sent an hour later.
    Future<void> stopOffline(_Row visit) async {
      server.offline = true;
      now = tapped;
      await stop(visit: visit);
      await pumpEventQueue();
      server.offline = false;
      now = tapped.add(const Duration(hours: 1));
    }

    test('is kept when a queued stop finds the visit closed, and blocks nothing', () async {
      await addSite('site-b');
      await stopOffline(theirs);
      theirs.end = closed;
      await sync.syncNow();

      expect(await pending(), isEmpty);
      expect(await sync.hasUnsent(), isFalse);
      final unsent = UnsentWorkCounter(db: db, countVoiceRecordings: () async => 0);
      expect((await unsent.count()).total, 0);
      final notice = (await notices()).single;
      expect(notice.site, 'Via Roma');
      expect(notice.day, DateTime.utc(2026, 11, 10));
      expect((notice.tappedAt, notice.serverEnd), ('17:00', '12:00'));
      expect((await start('v1')).delivery, SiteVisitDelivery.sent);
      expect(await notices(), hasLength(1));

      await SiteStopNotices(db, repo, BusinessTime.fallback()).dismiss(notice.id);
      expect(await notices(), isEmpty);
      await sync.syncNow(manual: true);
      expect(await notices(), isEmpty);
    });

    test('also when the visit was closed between the question and the stop', () async {
      server.afterQuestion = () => theirs.end = closed;
      now = tapped;
      final outcome = await stop(visit: theirs);
      expect(outcome.delivery, SiteVisitDelivery.closedElsewhere);
      expect(outcome.closedAt, '12:00');
      expect((await notices()).single.serverEnd, '12:00');
      expect((await notices()).single.site, isNull, reason: 'this phone does not have the site');
    });

    test('is not raised by the same stop sent twice', () async {
      server.loseNextReply = true;
      now = tapped;
      await stop(visit: theirs);
      expect(theirs.end, tapped);
      now = tapped.add(const Duration(hours: 1));
      expect((await stop(visit: theirs)).delivery, SiteVisitDelivery.sent);
      expect(await pending(), isEmpty);
      expect(await notices(), isEmpty);
    });

    test('is not raised within the same minute, nor when the server does not say', () async {
      await stopOffline(theirs);
      theirs.end = tapped.add(const Duration(seconds: 40));
      await sync.syncNow();
      expect(await pending(), isEmpty);
      expect(await notices(), isEmpty);

      final older = _Row(null, 'site-c', DateTime.utc(2026, 11, 10, 6), closed);
      server
        ..saysAlreadyClosed = false
        ..rows.add(older);
      now = tapped;
      expect((await stop(visit: older)).delivery, SiteVisitDelivery.closedElsewhere);
      expect(await notices(), isEmpty);
    });

    test('is kept for a visit of this phone, on the site it was opened on', () async {
      await addSite('site-a');
      server.rows.clear();
      await start('v1');
      server.offline = true;
      now = tapped;
      await stop();
      await pumpEventQueue();
      server
        ..offline = false
        ..rows.single.end = closed;
      now = tapped.add(const Duration(hours: 1));
      await sync.syncNow();
      expect(await pending(), isEmpty);
      final notice = (await notices()).single;
      expect((notice.tappedAt, notice.serverEnd), ('17:00', '12:00'));
      expect(notice.site, 'Via Roma');
    });

    test('is not raised when the time was used for the visit opened since', () async {
      server.rows.clear();
      await start('v1');
      server.rows.single.end = closed;
      server.rows.add(_Row(null, 'site-b', closed));
      now = tapped;
      expect((await stop()).delivery, SiteVisitDelivery.sent);
      expect(server.rows.last.end, tapped);
      expect(await notices(), isEmpty);
    });
  });

  group('a stop with no clock-in on this phone', () {
    /// Tapped at 10:00 with no signal, for a visit the lead opened at 06:00.
    Future<void> queued() async {
      server.rows.add(_Row(null, 'site-a', DateTime.utc(2026, 11, 10, 6)));
      server.offline = true;
      now = DateTime.utc(2026, 11, 10, 10);
      await stop();
      await pumpEventQueue();
      server.offline = false;
      now = DateTime.utc(2026, 11, 10, 18);
    }

    test('is held when the server only has a visit begun after it', () async {
      await queued();
      server.rows.single.end = DateTime.utc(2026, 11, 10, 11);
      server.rows.add(_Row(null, 'site-a', DateTime.utc(2026, 11, 10, 12)));
      await sync.syncNow();
      expect(server.ops, isNot(contains('end')));
      expect(server.open, isNotNull);
      final kept = (await pending()).single;
      expect(kept.eventTime.toUtc(), DateTime.utc(2026, 11, 10, 10));
      expect(kept.syncError, siteStopForOfficeMessage);
    });

    test('is held when the visit open is on another site', () async {
      await queued();
      server.rows.single.end = DateTime.utc(2026, 11, 10, 9);
      server.rows.add(_Row(null, 'site-b', DateTime.utc(2026, 11, 10, 9)));
      await sync.syncNow();
      expect(server.open?.cantiereId, 'site-b');
      expect((await pending()).single.syncError, siteStopForOfficeMessage);
    });

    test('ends the one begun before it, not a newer one on the same site', () async {
      await queued();
      server.rows.add(_Row(null, 'site-a', DateTime.utc(2026, 11, 10, 12)));
      await sync.syncNow();
      expect(server.rows.first.end, DateTime.utc(2026, 11, 10, 10));
      expect(server.rows.last.end, isNull);
      expect(await pending(), isEmpty);
    });

    test('keeps the visit it was matched to, when the reply is lost', () async {
      await queued();
      server.loseNextReply = true;
      await sync.syncNow();
      expect((await pending()).single.workLogId, server.rows.single.id);

      server.rows.add(_Row(null, 'site-a', DateTime.utc(2026, 11, 10, 12)));
      now = now.add(const Duration(hours: 1));
      await sync.syncNow();
      expect(await pending(), isEmpty);
      expect(server.open, isNotNull);
    });

    test('an old row that says no site is held when more than one visit is open', () async {
      server.rows
        ..add(_Row(null, 'site-a', DateTime.utc(2026, 11, 10, 6)))
        ..add(_Row(null, 'site-b', DateTime.utc(2026, 11, 10, 12)));
      await repo.addEvent(
        id: 'out',
        eventTime: DateTime.utc(2026, 11, 10, 10),
        eventType: 'uscita',
      );
      now = DateTime.utc(2026, 11, 10, 18);
      await sync.syncNow();
      expect(server.ops, isNot(contains('end')));
      expect((await pending()).single.syncError, siteStopForOfficeMessage);
    });

    test('two on the same site: nothing is guessed at, and the time is kept', () async {
      server.rows
        ..add(_Row(null, 'site-a', DateTime.utc(2026, 11, 10, 6)))
        ..add(_Row(null, 'site-a', DateTime.utc(2026, 11, 10, 7)));
      now = DateTime.utc(2026, 11, 10, 10);
      expect((await stop()).delivery, SiteVisitDelivery.refused);
      expect(server.ops, isEmpty);
      expect((await pending()).single.eventTime.toUtc(), now);

      // One is closed: the next tap still ends the other at the first time.
      server.rows.last.end = now;
      now = DateTime.utc(2026, 11, 10, 11);
      expect((await stop()).delivery, SiteVisitDelivery.sent);
      expect(server.rows.first.end, DateTime.utc(2026, 11, 10, 10));
      expect(await pending(), isEmpty);
    });

    test('online: already closed by somebody else is said, and leaves nothing behind', () async {
      expect((await stop()).delivery, SiteVisitDelivery.closedElsewhere);
      expect(await repo.getLatestPunch(), isNull);
    });

    test('online: the stop is kept when only the question before it is refused', () async {
      server
        ..rows.add(_Row(null, 'site-a', DateTime.utc(2026, 11, 10, 6)))
        ..refuseQuestions = true;
      expect((await stop()).delivery, isNot(SiteVisitDelivery.sent));
      await pumpEventQueue();
      expect((await pending()).single.eventTime.toUtc(), now);
      expect((await pending()).single.syncError, isNull);
      expect(server.open, isNotNull);
    });

    test('online: a refusal is said, and the time is kept', () async {
      server
        ..rows.add(_Row(null, 'site-a', DateTime.utc(2026, 11, 10, 6)))
        ..endAnswer = (409, <String, dynamic>{'code': 'payroll_period_locked'});
      expect((await stop()).delivery, SiteVisitDelivery.refused);
      expect((await pending()).single.eventTime.toUtc(), now);
      expect((await pending()).single.syncError, isNotNull);
    });

    for (final legacy in [false, true]) {
      test('a question the server refuses marks nothing (legacy row: $legacy)', () async {
        server
          ..rows.add(_Row(null, 'site-a', DateTime.utc(2026, 11, 10, 6)))
          ..refuseQuestions = true;
        await repo.addEvent(
          id: 'out',
          eventTime: now,
          eventType: legacy ? 'uscita' : siteStopEvent,
          cantiereId: 'site-a',
        );
        final tapped = now;
        await sync.syncNow();
        await sync.syncNow();
        expect((await pending()).single.syncError, isNull);

        server.refuseQuestions = false;
        now = now.add(const Duration(minutes: 1));
        await sync.syncNow();
        expect(server.rows.single.end, tapped);
        expect(await pending(), isEmpty);
      });
    }

    test('online: the row is there before the server is asked', () async {
      server.rows.add(_Row(null, 'site-a', DateTime.utc(2026, 11, 10, 6)));
      final fix = Completer<SitePosition?>();
      final abandoned = stop(position: fix.future);
      await pumpEventQueue();
      expect((await pending()).single.eventTime.toUtc(), now);

      // The app is killed here and opened again an hour later.
      launch();
      final tapped = now;
      now = now.add(const Duration(hours: 1));
      await sync.syncNow();
      expect(server.rows.single.end, tapped);
      fix.complete(null);
      await abandoned;
    });
  });

  test('two writes at once (409 concurrency_conflict) are tried again', () async {
    server
      ..rows.add(_Row(null, 'site-a', DateTime.utc(2026, 11, 10, 6)))
      ..endAnswer = (409, <String, dynamic>{'code': 'concurrency_conflict'});
    expect((await stop()).delivery, SiteVisitDelivery.queued);
    await pumpEventQueue();
    server.endAnswer = null;
    final tapped = now;
    now = now.add(const Duration(hours: 1));
    await sync.syncNow();
    expect(server.rows.single.end, tapped);
  });

  test('a visit the server keeps failing on does not hold back the others', () async {
    server
      ..offline = true
      ..breakSite = 'site-bad';
    for (final site in ['site-bad', 'site-good']) {
      await start(site, site: site);
      await pumpEventQueue();
      now = now.add(const Duration(hours: 1));
      await stop(site: site);
      now = now.add(const Duration(hours: 1));
    }
    server.offline = false;

    for (var i = 0; i < 4; i++) {
      await sync.syncNow();
      now = now.add(const Duration(minutes: 5));
    }
    expect(server.rows.single.cantiereId, 'site-good');
    expect((await pending()).map((e) => e.syncError), [null, null]);

    // Nor is it given up.
    server.breakSite = null;
    now = now.add(const Duration(hours: 1));
    await sync.syncNow();
    expect(server.rows, hasLength(2));
    expect(await pending(), isEmpty);
  });

  test('a ticket deleted during the visit does not block its clock-out', () async {
    await start('v1', ticketId: 't1');
    server.deletedTicket = 't1';
    now = now.add(const Duration(hours: 1));
    expect((await stop()).delivery, SiteVisitDelivery.sent);
    expect(server.rows.single.end, now);
  });

  group('the arrival note', () {
    test('is not sent again as the closing one', () async {
      await start('v1', description: 'arrivo');
      server.rows.single.description = 'corretta in ufficio';
      now = now.add(const Duration(hours: 1));
      await stop();
      expect(server.rows.single.description, 'corretta in ufficio');
    });

    test('is sent when the server has not seen the clock-in', () async {
      server.offline = true;
      await start('v1', description: 'arrivo');
      await pumpEventQueue();
      now = now.add(const Duration(hours: 1));
      await stop();
      server.offline = false;
      now = now.add(const Duration(hours: 1));
      await sync.syncNow();
      expect(server.rows.single.description, 'arrivo');
    });
  });

  group('while the position is being found', () {
    test('both taps are already on this phone, and the position is added after', () async {
      final arrival = Completer<SitePosition?>();
      final starting = start('v1', position: arrival.future);
      await pumpEventQueue();
      expect((await pending()).single.id, 'v1');
      await sync.syncNow();
      expect(server.ops, isEmpty);
      arrival.complete((lat: 45.0, lng: 9.0));
      await starting;

      now = now.add(const Duration(hours: 1));
      final departure = Completer<SitePosition?>();
      final stopping = stop(position: departure.future);
      await pumpEventQueue();
      expect((await pending()).single.eventTime.toUtc(), now);
      departure.complete((lat: 46.0, lng: 10.0));
      await stopping;

      expect((server.sent.single.latitude, server.sent.single.departureLatitude), (45, 46));
      expect(server.rows.single.end, now);
    });

    test('a position that never comes holds up neither tap', () async {
      launch(positionTimeout: const Duration(milliseconds: 20));
      final never = Completer<SitePosition?>().future;
      expect((await start('v1', position: never)).delivery, SiteVisitDelivery.sent);
      now = now.add(const Duration(hours: 1));
      expect((await stop(position: never)).delivery, SiteVisitDelivery.sent);
      expect(server.rows.single.end, now);
    });

    test('a position that fails does not cost the punch', () async {
      final outcome = await start('v1', position: Future.error(StateError('gps')));
      expect(outcome.delivery, SiteVisitDelivery.sent);
    });
  });

  group('a stop tapped while its clock-in is still being sent', () {
    test('is on this phone at once, with its own time', () async {
      server.startGate = Completer<void>();
      final starting = start('v1');
      await pumpEventQueue();
      now = now.add(const Duration(minutes: 1));
      final stopping = stop();
      await pumpEventQueue();
      expect((await pending()).map((e) => e.eventType), ['ingresso', 'uscita']);

      server.startGate!.complete();
      await starting;
      expect((await stopping).delivery, SiteVisitDelivery.sent);
      expect(server.rows.single.end, now);
    });

    test('goes with it when it is refused', () async {
      server
        ..startGate = Completer<void>()
        ..refuseStart = 403;
      final refused = expectLater(start('v1'), throwsA(isA<DioException>()));
      await pumpEventQueue();
      now = now.add(const Duration(minutes: 1));
      final stopped = expectLater(stop(), throwsA(isA<DioException>()));
      await pumpEventQueue();
      server.startGate!.complete();
      await refused;
      await stopped;
      await settle();
      expect(await repo.getLatestPunch(), isNull);
      expect(server.ops, ['start']);
    });
  });

  test('a stop held with its refused clock-in is reported as refused', () async {
    server
      ..offline = true
      ..refuseSite = 'site-a';
    await start('v1');
    await pumpEventQueue();
    server.offline = false;
    now = now.add(const Duration(hours: 1));
    await sync.syncNow();
    expect((await pending()).single.syncError, isNotNull);

    final outcome = await stop();
    expect(outcome.delivery, SiteVisitDelivery.refused);
    expect(outcome.refusal, isNotNull);
  });
}

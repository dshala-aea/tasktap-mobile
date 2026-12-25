// dart format width=100
import 'dart:async';

import 'package:drift/drift.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/api/dio_client.dart';
import '../../data/local/app_database.dart' show CantierePunche, WorkSession;
import '../../data/sync/sync_service.dart' show appDatabaseProvider;
import '../../data/timbratura/cantiere_session_repository.dart'
    show cantiereReconciledOrphanMarker, siteStopCovers, siteStopEvent;
import '../../data/timbratura/cantiere_visit_recorder.dart' show unsentSiteStopsProvider;
import '../../data/timbratura/work_session_repository.dart' show reconciledOrphanMarker;
import '../../data/worklogs/active_tracker_api_client.dart';
import '../timbra/timbra_providers.dart';

/// What the signed-in user is currently tracking.
///
/// Polled rather than pushed, and only once a minute: the elapsed time is computed on the device
/// from `startedAtUtc`, so the display stays correct between fetches without asking anything. What
/// a refetch actually catches is a *stop* performed elsewhere — the office web, another device.
/// A minute of showing a timer that has already stopped is a small wrong; a request per second to
/// avoid it, from a phone on mobile data in a basement, is not.
/// autoDispose with an explicit cancel, rather than a bare `Stream.periodic`: a poll that outlives
/// the screen keeps a timer — and a request — alive after the user has left, and in a widget test
/// it fails the tree teardown outright ("A Timer is still pending even after the widget tree was
/// disposed"). The dashboard is the only listener; when it goes, so does the polling.
final activeTrackersProvider = StreamProvider.autoDispose<List<ActiveTracker>>((ref) {
  final client = ActiveTrackerApiClient(ref.watch(dioProvider));
  final controller = StreamController<List<ActiveTracker>>();
  Timer? timer;
  var answered = false;

  Future<void> poll() async {
    try {
      final trackers = await client.getActive();
      if (!controller.isClosed) {
        answered = true;
        controller.add(trackers);
      }
    } catch (_) {
      // A LATER failure is not worth blanking a running timer over: the elapsed time on screen is
      // computed locally and stays right, so keep the last answer and try again next minute.
      //
      // The FIRST failure is different. Saying nothing leaves the provider loading forever, and
      // the dashboard shows a spinner that never resolves — which is what a technician with no
      // signal would stare at. An empty list falls through to the calendar view instead.
      if (!answered && !controller.isClosed) {
        answered = true;
        controller.add(const []);
      }
    }
  }

  unawaited(poll());
  timer = Timer.periodic(const Duration(minutes: 1), (_) => unawaited(poll()));

  ref.onDispose(() {
    timer?.cancel();
    controller.close();
  });

  return controller.stream;
});

/// A clock that ticks once a second, for widgets showing a running duration.
///
/// One timer for the whole screen rather than one per card, and it stops the moment nothing is
/// listening — an idle dashboard does no work.
final nowProvider = StreamProvider.autoDispose<DateTime>((ref) {
  final controller = StreamController<DateTime>();

  controller.add(DateTime.now().toUtc());
  final timer = Timer.periodic(const Duration(seconds: 1), (_) {
    if (!controller.isClosed) controller.add(DateTime.now().toUtc());
  });

  ref.onDispose(() {
    timer.cancel();
    controller.close();
  });

  return controller.stream;
});

/// `H:MM:SS`, or `MM:SS` under an hour — a leading `0:` on a five-minute job is noise.
String formatElapsed(Duration elapsed) {
  final total = elapsed.inSeconds;
  final h = total ~/ 3600;
  final m = (total % 3600) ~/ 60;
  final s = total % 60;
  final mm = m.toString().padLeft(2, '0');
  final ss = s.toString().padLeft(2, '0');
  return h > 0 ? '$h:$mm:$ss' : '$mm:$ss';
}

/// What to show as running: the server's list, corrected by what this device knows for certain.
///
/// Attendance has two sources and they answer different questions:
///
/// - The SERVER's row is the authority for a clock started, paused or stopped on ANOTHER device
///   (the office web, a second handset). It also carries `state` (Working | OnBreak).
/// - The LOCAL timbratura state is instant and correct offline, and knows about punches the server
///   has not received yet.
///
/// The rule: local wins only while it holds events the server has not seen (pending sync) — that
/// is the technician's own fresh punch, which must show at once and must not be overwritten by a
/// stale server view. Otherwise the server's row wins, so a clock started elsewhere appears here
/// even though this phone never punched. With no server row (offline, or nothing running) a
/// locally running shift is still shown.
///
/// One more guard closes a race: right after a local, already-synced clock-out the server list can
/// still show the old shift until the next refetch. A server row that began at or before this
/// device's last local 'fine' is that stale view and is hidden; a shift that began AFTER the
/// stop is a new one, started elsewhere, and is shown.
///
/// The local row reuses the server's id when there is one, so the two never render as two clocks.
/// Ticket clocks come from the server **and** from the ticket timer mirror; cantiere clocks come
/// from the server **and** from the site punch log, deduplicated by cantiere rather than by id.
/// Ticket timers running on this device, in the dashboard's own shape.
///
/// The ticket timer has a Drift mirror (O-9), so a clock the technician started with no signal is
/// a real running session whether or not the server has heard of it — and the dashboard used to
/// state the opposite by rendering only what `GET /api/worklog/active` returned. The mirror is
/// watched rather than fetched so a start/stop taken on the ticket screen shows up here without
/// waiting for the next poll.
///
/// A row whose start instant was never recorded cannot be turned into a timer without inventing
/// one (see `ActiveTracker.startedAtUtc`'s own doc comment), so it is left out rather than drawn
/// with a wrong elapsed time.
final localTicketTimersProvider = StreamProvider.autoDispose<List<ActiveTracker>>((ref) {
  final db = ref.watch(appDatabaseProvider);
  final query = db.select(db.ticketTimers).join([
    leftOuterJoin(db.tickets, db.tickets.id.equalsExp(db.ticketTimers.ticketId)),
  ])..where(db.ticketTimers.endUtc.isNull() & db.ticketTimers.endSeconds.isNull());

  return query.watch().map(
    (rows) => [
      for (final row in rows)
        if (row.readTable(db.ticketTimers).startUtc case final start?)
          ActiveTracker(
            kind: ActiveTrackerKind.ticket,
            id: row.readTable(db.ticketTimers).id,
            // Re-stamped to UTC: the column documents UTC instants and Drift hands a
            // `DateTimeColumn` back as a LOCAL-kind `DateTime` for the same moment.
            startedAtUtc: start.toUtc(),
            label: row.readTableOrNull(db.tickets)?.title,
            entityId: row.readTable(db.ticketTimers).ticketId,
          ),
    ],
  );
});

/// Cantiere sessions this device logged and has not closed yet, in the dashboard's shape.
///
/// `cantiere_punches` is the durable record of a site session checked into (or out of) with no
/// signal — the same log the Timbra screen derives its own state from. The dashboard used to read
/// only `GET /api/worklog/active`, so a session started offline was not drawn here at all and
/// could not be stopped from here either, although it was running and would be paid for.
///
/// Deliberately not `watchTodayEvents`: a shift that crosses midnight keeps its opener on
/// yesterday, and a today-scoped query would drop it — leaving the technician unable to close a
/// session that is still, factually, open. The whole local log is read instead; it is one
/// person's punches on one device, so it stays small.
///
/// Pairing is the same sequential rule the Timbra screen applies
/// (`activeCantiereSessionFromLatestPunch`): an 'ingresso' opens the interval and an 'uscita'
/// closes it. Only a remaining open interval is drawn, and only one — site punches are sequential
/// by construction (the Timbra screen refuses a second check-in while one is open).
final localCantiereTimersProvider = StreamProvider.autoDispose<List<ActiveTracker>>((ref) {
  final db = ref.watch(appDatabaseProvider);
  final query = db.select(db.cantierePunches).join([
    leftOuterJoin(db.cantieri, db.cantieri.id.equalsExp(db.cantierePunches.cantiereId)),
  ])..orderBy([OrderingTerm.asc(db.cantierePunches.eventTime)]);

  return query.watch().map((rows) {
    CantierePunche? opener;
    String? openerLabel;
    for (final row in rows) {
      final punch = row.readTable(db.cantierePunches);
      switch (punch.eventType) {
        case 'ingresso':
          opener = punch;
          openerLabel = row.readTableOrNull(db.cantieri)?.name;
        case 'uscita':
          opener = null;
          openerLabel = null;
      }
    }

    // An 'ingresso' with no cantiere id names no site: it cannot be labelled or reopened from a
    // tap, and it is not a session anything can be billed against.
    if (opener == null || opener.cantiereId == null) return const <ActiveTracker>[];

    return [
      ActiveTracker(
        kind: ActiveTrackerKind.cantiere,
        id: opener.id,
        onThisPhone: true,
        // Re-stamped to UTC, as for the ticket mirror: Drift hands a `DateTimeColumn` back as a
        // LOCAL-kind `DateTime` for the same moment.
        startedAtUtc: opener.eventTime.toUtc(),
        label: openerLabel,
        entityId: opener.cantiereId,
      ),
    ];
  });
});

/// When this device last stopped its own site visit and the server has not been told yet, or null.
///
/// Until that stop arrives the server goes on listing the visit as running. A stop the server
/// refused does not count: the visit really is still open there.
final unsentCantiereStopProvider = StreamProvider.autoDispose<DateTime?>((ref) {
  final db = ref.watch(appDatabaseProvider);
  final query = db.select(db.cantierePunches)
    ..where(
      (p) =>
          p.eventType.equals(siteStopEvent).not() &
          (p.notes.isNull() | p.notes.equals(cantiereReconciledOrphanMarker).not()),
    )
    ..orderBy([(p) => OrderingTerm.desc(p.eventTime), (p) => OrderingTerm.desc(p.id)])
    ..limit(1);
  return query.watchSingleOrNull().map(
    (p) => p != null && p.eventType == 'uscita' && p.isPendingSync && p.syncError == null
        ? p.eventTime
        : null,
  );
});

final visibleTrackersProvider = Provider.autoDispose<List<ActiveTracker>>((ref) {
  final remote = ref.watch(activeTrackersProvider).value ?? const <ActiveTracker>[];
  final timbra = ref.watch(timbraStateProvider);
  final sessions = ref.watch(todaySessionsProvider).value ?? const <WorkSession>[];
  final localTicketTimers = ref.watch(localTicketTimersProvider).value ?? const <ActiveTracker>[];
  final localCantiereTimers =
      ref.watch(localCantiereTimersProvider).value ?? const <ActiveTracker>[];

  // A ticket clock the server already reports is in `remote`; the mirror holds the same session
  // under the id the server gave it after its upload, so deduplicating by id keeps it from being
  // drawn twice.
  final remoteIds = {for (final t in remote) t.id};
  // A cantiere is deduplicated by SITE instead, because the local opener is a punch uuid the
  // server never saw and the two rows cannot share an id. An open local interval is this device's
  // own record of being on that site at this moment, and it is the row the stop control has to
  // close — so it wins over the server's row for the same cantiere rather than hiding behind it.
  final localCantiereIds = {for (final t in localCantiereTimers) ?t.entityId};
  final unsentStop = ref.watch(unsentCantiereStopProvider).value;
  final siteStops = ref.watch(unsentSiteStopsProvider).value ?? const <CantierePunche>[];
  final others = [
    ...remote.where(
      (t) =>
          t.kind != ActiveTrackerKind.attendance &&
          !(t.kind == ActiveTrackerKind.cantiere &&
              (localCantiereIds.contains(t.entityId) ||
                  (unsentStop != null && !t.startedAtUtc.isAfter(unsentStop)) ||
                  siteStops.any(
                    (stop) => siteStopCovers(
                      stop,
                      workLogId: t.id,
                      cantiereId: t.entityId,
                      start: t.startedAtUtc,
                    ),
                  ))),
    ),
    ...localTicketTimers.where((t) => !remoteIds.contains(t.id)),
    ...localCantiereTimers,
  ];
  final serverAttendance = remote.where((t) => t.kind == ActiveTrackerKind.attendance).firstOrNull;

  final hasUnsynced = sessions.any((s) => s.isPendingSync && s.notes != reconciledOrphanMarker);

  ActiveTracker? localRow() {
    if (!timbra.isOnShift || timbra.shiftStartTime == null) return null;
    final onBreak = timbra.isOnPause;
    return ActiveTracker(
      kind: ActiveTrackerKind.attendance,
      id: serverAttendance?.id ?? 'local-attendance',
      // Same convention as the server row: on a break the timer counts the break.
      startedAtUtc:
          (onBreak ? timbra.pauseStartTime ?? timbra.shiftStartTime! : timbra.shiftStartTime!)
              .toUtc(),
      shiftStartedAtUtc: timbra.shiftStartTime!.toUtc(),
      state: onBreak ? ActiveTrackerState.onBreak : ActiveTrackerState.working,
      label: serverAttendance?.label,
      entityId: serverAttendance?.entityId,
    );
  }

  ActiveTracker? attendance;
  if (hasUnsynced) {
    attendance = localRow();
  } else if (serverAttendance != null &&
      (timbra.isOnShift || !_supersededByLocalStop(serverAttendance, sessions))) {
    attendance = serverAttendance;
  } else {
    attendance = localRow();
  }

  return [?attendance, ...others];
});

/// True when this device stopped the day AFTER the server's open shift began — the server row is
/// then a stale view that has not caught up with the local clock-out yet.
bool _supersededByLocalStop(ActiveTracker server, List<WorkSession> sessions) {
  DateTime? lastFine;
  for (final s in sessions) {
    if (s.eventType == 'fine') lastFine = s.eventTime;
  }
  if (lastFine == null) return false;
  final shiftStart = server.shiftStartedAtUtc ?? server.startedAtUtc;
  return !shiftStart.isAfter(lastFine);
}

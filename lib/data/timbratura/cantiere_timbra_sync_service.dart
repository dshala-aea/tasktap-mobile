// dart format width=100
// ══════════════════════════════════════════════════════════════════════════════
// CantiereTimbraSyncService
//
// Assembles the cantiere intervals this device still owes the server from its local
// events, sends them to the backend via CantiereWorklogApiClient's batch upsert, and
// marks the synced events locally. Mirrors timbra_sync_service.dart.
//
// Design:
// - syncNow() is idempotent: the server upserts by clientId, so re-sending is
//   always safe even if a previous sync already succeeded.
// - The queue is NOT day-scoped: today's events plus EVERY pending event from any
//   earlier day, one POST per business day (see _byBusinessDay). A site check-in
//   recorded offline before midnight used to be dropped on the floor.
// - Failures are classified, never swallowed blindly:
//     * transient (no response, timeout, 5xx, 401, 408, 429, a write conflict) →
//       the events stay pending and the next attempt backs off in memory (30s, 60s,
//       120s… up to 32 minutes; a flat 30s while there is no signal, or none at all
//       after a tap or a manual sync). It never gives up: these are paid hours.
//       A visit the server keeps failing on by itself waits alone (see [_setAside]).
//     * any other 4xx is PERMANENT: the server has answered and will answer the
//       same way to the same bytes. The day's events stay `isPendingSync` (so they
//       still count as unsent, still show the pending indicator, and the reconciler
//       still leaves the phone's own view in charge) and get a human-readable
//       `syncError` via markSyncError, which holds them out of the automatic sweep.
//       Nothing is discarded and nothing is orphan-marked.
//
// Resurrection guard: an 'ingresso' CantiereWorkLogReconciler has flagged with
// `cantiereReconciledOrphanMarker` is excluded before assembling intervals — see
// cantiere_work_log_reconciler.dart and work_log_reconciler.dart (the personal-timbra
// equivalent) for why.
//
// Every clock-in made on this device leaves a local 'ingresso' whose id the server stores as the
// visit's clientId, whichever route carried it. So a close is normally sent through the batch: it
// names its visit and carries the time the technician stopped.
//
// A stop of a visit this device did not open (a lead's batch start, a badge scan, another phone) is
// a [siteStopEvent] row that carries the server's id of the visit. It is sent to the `end` route by
// that name (see [_pushStop]), apart from this device's own visits.
//
// Orphan closes: an 'uscita' with no local 'ingresso' in front of it, from an app version that had
// neither the row nor the name. This phone does not know which visit that is on the server, so it
// asks what is open (see [openVisitAt]). It does so before the batch, while the visit the close
// belongs to is still the one the server has open.
// ══════════════════════════════════════════════════════════════════════════════

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/time/business_time.dart';
import '../../core/time/business_time_providers.dart' show businessTimeProvider;
import '../../core/time/work_time.dart' show formatHoursMinutes;
import '../../core/update/update_required_state.dart';
import '../../core/utils/error_message.dart';
import '../../presentation/providers/clock_disagreement_provider.dart'
    show cantiereClockDisagreementProvider;
import '../api/problem_details.dart' show ProblemDetails;
import '../local/app_database.dart' show CantierePunche;
import '../sync/sync_service.dart' show appDatabaseProvider;
import 'cantiere_session_assembler.dart';
import 'cantiere_session_repository.dart';
import 'cantiere_worklog_api_client.dart';

// ── Provider ──────────────────────────────────────────────────────────────────

final cantiereSessionRepositoryProvider = Provider<ICantiereSessionRepository>((ref) {
  return CantiereSessionRepository(
    ref.watch(appDatabaseProvider),
    businessTime: ref.watch(businessTimeProvider),
  );
});

final cantiereTimbraSyncServiceProvider = Provider<CantiereTimbraSyncService>((ref) {
  final repo = ref.watch(cantiereSessionRepositoryProvider);
  final client = ref.watch(cantiereWorklogApiClientProvider);
  return CantiereTimbraSyncService(
    repo: repo,
    apiClient: client,
    businessTime: ref.watch(businessTimeProvider),
    onClockDisagreement: (seconds) =>
        ref.read(cantiereClockDisagreementProvider.notifier).record(seconds),
    onUpdateRequired: () => ref.read(updateRequiredProvider.notifier).markRequired(),
    isUpdateRequired: () => ref.read(updateRequiredProvider),
  );
});

// ── Service ───────────────────────────────────────────────────────────────────

/// Which of the visits open on the server a stop made at a given time can be for.
enum SiteOpenVisit {
  /// Just one.
  theOne,

  /// Nothing: the visit has already been closed elsewhere.
  none,

  /// Only visits begun after the stop. Closing one with an end before its start would record
  /// almost 24 hours.
  onlyNewer,

  /// Several, or only visits on other sites, or no site to tell them apart by.
  unclear,
}

/// Said when the office has to close a visit because the phone cannot name it to the server.
const siteStopForOfficeMessage =
    'Sul server risulta aperta un\'altra visita. Chiedi in ufficio.';

/// Said when the server does not have the visit a clock-out names.
const siteVisitUnknownMessage = 'Il server non trova la visita da chiudere. Chiedi in ufficio.';

/// How sending one day or one close ended. [stop]: no answer, or something left unsent that must
/// stay ahead of the later days. [refused]: the server said no to all it was asked.
enum _Push { ok, stop, refused }

class CantiereTimbraSyncService {
  CantiereTimbraSyncService({
    required ICantiereSessionRepository repo,
    required CantiereWorklogApiClient apiClient,
    DateTime Function()? clock,
    BusinessTime? businessTime,
    void Function(int seconds)? onClockDisagreement,
    void Function()? onUpdateRequired,
    bool Function()? isUpdateRequired,
  }) : _updateLatch = UpdateRequiredLatch(
         markRequired: onUpdateRequired,
         isRequired: isUpdateRequired,
       ),
       _repo = repo,
       _apiClient = apiClient,
       _clock = clock ?? DateTime.now,
       _businessTime = businessTime ?? BusinessTime.fallback(clock: clock),
       _onClockDisagreement = onClockDisagreement;

  final ICantiereSessionRepository _repo;
  final CantiereWorklogApiClient _apiClient;
  final DateTime Function() _clock;

  /// Told once per batch that the server judged this phone's clock off by [seconds].
  ///
  /// The batch response is the only place the phone can hear it: the server compares the reading
  /// the batch carried with its own receipt instant and answers only when the two disagreed by
  /// more than its threshold. This service therefore reports; it never decides.
  final void Function(int seconds)? _onClockDisagreement;

  /// The tenant's business calendar: decides which events belong to the same day when the batch
  /// carries a backlog from more than one (see [_byBusinessDay]).
  final BusinessTime _businessTime;

  // ── Backoff ─────────────────────────────────────────────────────────────────
  // A refused batch may carry the technician's only record of a site visit, so it is never
  // discarded. To avoid hammering the server we back off in memory. There is no last attempt: the
  // sync also runs every minute, and would use up any fixed number in one stretch without signal.
  int _batchFailures = 0;
  DateTime? _batchRetryAt;

  /// Visits (by the id of their first row) the server answers with a fault: how many times in this
  /// session, and until when each is left out of the queue. See [_setAside].
  final Map<String, int> _faults = {};
  final Map<String, DateTime> _asideUntil = {};

  /// Clock-outs the server had no use for, because the visit was already closed: the time of day
  /// it has instead. Read once, by whoever recorded the tap. See [takeClosedElsewhere].
  final Map<String, String?> _closedElsewhere = {};

  /// Trips on a 426 (this build is below the minimum). A 426 is the server refusing the BUILD, not
  /// the punches: nothing is marked refused, no backoff slot is spent, and sending stops until the
  /// app restarts, the app-wide state clears, or a manual sync.
  final UpdateRequiredLatch _updateLatch;

  // ── One run at a time ───────────────────────────────────────────────────────
  // Two runs side by side would call the end route twice, and the second call could close a visit
  // opened in between.
  Future<void>? _inFlight;
  bool _rerun = false;
  bool _manualPending = false;
  bool _tapPending = false;

  // ── Taps being recorded right now ───────────────────────────────────────────
  // CantiereVisitRecorder writes a row at the tap, then waits for the GPS fix and asks the online
  // routes itself: `start` can still refuse a clock-in (the batch has none of its checks), and two
  // calls to `end` could close two visits. So the row, and whatever follows it, stays out of the
  // queue until then. In memory only: after a restart nobody is waiting any more and the queue is
  // the right way to send it.
  final Set<String> _held = {};

  void hold(String id) => _held.add(id);

  void release(String id) => _held.remove(id);

  /// What the server says is open, for a stop made at [at] on [cantiereId] (null when not known).
  /// The visit comes with [SiteOpenVisit.theOne] only.
  Future<(SiteOpenVisit, CantiereWorkLogDto?)> openVisitAt(
    DateTime at, {
    String? cantiereId,
  }) async {
    final open = await _apiClient.getActive();
    if (open.isEmpty) return (SiteOpenVisit.none, null);
    bool isNewer(CantiereWorkLogDto log) => log.startedAt(_businessTime)?.isAfter(at) ?? false;
    if (open.every(isNewer)) return (SiteOpenVisit.onlyNewer, null);
    final fits = open.where(
      (log) =>
          log.startedAt(_businessTime) != null &&
          !isNewer(log) &&
          // With no site to go by, only when there is nothing else it could be.
          (cantiereId == null ? open.length == 1 : log.cantiereId == cantiereId),
    );
    return fits.length == 1
        ? (SiteOpenVisit.theOne, fits.single)
        : (SiteOpenVisit.unclear, null);
  }

  /// Finds the visit [close] is for among those open, and writes its id on the row: from then on
  /// the close is sent by that name, however often, whatever else is opened or closed meanwhile.
  Future<(SiteOpenVisit, String?)> _nameVisitOf(CantierePunche close, {String? cantiereId}) async {
    final (open, visit) = await openVisitAt(close.eventTime, cantiereId: cantiereId);
    if (visit == null) return (open, null);
    // Asked again: the account can change between the question and this.
    if (!await _apiClient.isOwn(visit)) throw StateError('visita di un\'altra persona');
    await _repo.amendStop(close.id, workLogId: visit.id);
    return (open, visit.id);
  }

  /// Whether visit [id] is still open, as far as the server says. Only for telling the technician:
  /// anything but a clear no counts as yes, and no signal is thrown.
  Future<bool> _seemsOpen(String id) async {
    try {
      return (await _apiClient.getActive()).any((log) => log.id == id);
    } on DioException catch (e) {
      if (e.response == null) rethrow;
      return true;
    } on StateError {
      return true;
    }
  }

  /// [serverEnd] as "HH:mm" when it is not [end], the one that was sent; null when it is. Time of
  /// day only: the server's end carries the day the visit began.
  String? _otherEnd(DateTime end, Duration? serverEnd) {
    if (serverEnd == null) return null;
    final ours = _businessTime.legacyLabelOf(end).$2;
    if ((ours - serverEnd).abs() <= const Duration(seconds: 1)) return null;
    return formatHoursMinutes(serverEnd);
  }

  /// Takes [close] out of the queue. When the server has [serverEnd] instead of its time, the
  /// technician is told, for as long as it takes: the row keeps it (see site_stop_notice.dart).
  Future<void> _delivered(CantierePunche close, {String? serverEnd}) {
    // Within the same minute there is nothing to tell.
    final told = formatHoursMinutes(_businessTime.legacyLabelOf(close.eventTime).$2);
    return serverEnd == null || serverEnd == told
        ? _repo.markSynced([close.id])
        : _repo.markOverruled(close.id, serverEnd);
  }

  /// Not null when the visit that clock-out [id] was meant to end had already been closed. `at` is
  /// the time ("HH:mm") the server has instead, if known.
  ({String? at})? takeClosedElsewhere(String id) =>
      _closedElsewhere.containsKey(id) ? (at: _closedElsewhere.remove(id)) : null;

  /// Pushes every cantiere event this device still owes the server.
  ///
  /// [manual] (a user-initiated sync) clears the backoff and releases the rows held back by a
  /// previous permanent refusal, so they are tried again, except those of [heldForOffice].
  ///
  /// While a clock-out with no clock-in is waiting behind a backoff, a manual sync does nothing:
  /// this phone knows the visit it ends only as the one the server has open, so a newer visit sent
  /// ahead of that close would leave it with no way to say which one it ends. The automatic sweep
  /// retries in order, as it would have.
  ///
  /// A permanent refusal stops an automatic run; a manual one, or the one after a tap (see
  /// [syncAfterTap]), goes on to the later days, unless the refused day still has a close that a
  /// later run would send through `end`.
  ///
  /// A call arriving mid-run schedules one more pass and completes when that pass has finished, so
  /// a caller that recounts afterwards sees the result.
  Future<void> syncNow({bool manual = false}) {
    if (manual) _manualPending = true;
    final running = _inFlight;
    if (running != null) {
      _rerun = true;
      return running;
    }
    return _inFlight = _run();
  }

  /// The sync that follows a clock-in or clock-out tap. The technician is there and probably has
  /// signal, so an earlier backoff does not make this punch wait. Refused rows stay held, and a
  /// clock-out with no clock-in keeps its turn, for the reason given on [syncNow].
  Future<void> syncAfterTap() {
    _tapPending = true;
    return syncNow();
  }

  /// Whether something recorded before a clock-in being sent now would still go out by itself.
  /// While it would, that clock-in must queue behind it rather than reach the server first.
  Future<bool> hasUnsent() async {
    final queue = await _openUploadQueue();
    final office = {for (final e in _officeCloses(queue)) e.id};
    final events = queue.where((e) => !office.contains(e.id)).toList();
    return _byBusinessDay(events).any((day) => _sendable(day).isNotEmpty) ||
        (await _siteStops()).isNotEmpty;
  }

  /// The [siteStopEvent] rows to send now. Each names its visit, so they need no order among
  /// themselves nor with this phone's own visits.
  Future<List<CantierePunche>> _siteStops() async => [
    for (final e in await _repo.getPendingEvents())
      if (e.eventType == siteStopEvent &&
          e.syncError == null &&
          !_held.contains(e.id) &&
          !_isAside(e.id))
        e,
  ];

  bool _isAside(String id) => _asideUntil[id]?.isAfter(_clock()) ?? false;

  Future<void> _run() async {
    try {
      do {
        _rerun = false;
        await _syncOnce();
      } while (_rerun);
    } finally {
      _inFlight = null;
    }
  }

  Future<void> _syncOnce() async {
    final manual = _manualPending;
    _manualPending = false;
    final tap = _tapPending;
    _tapPending = false;
    if (!manual && _updateLatch.blocked) return;
    try {
      if (manual) {
        if (_batchFailures > 0 && await _hasWaitingOrphan()) return;
        _batchFailures = 0;
        _batchRetryAt = null;
        _asideUntil.clear();
        _updateLatch.release();
        await _clearSyncErrors();
      } else if (tap && _batchFailures > 0 && !await _hasWaitingOrphan()) {
        _batchFailures = 0;
        _batchRetryAt = null;
      }
      if (tap) _asideUntil.clear();
      // First: the server refuses a clock-in while another visit is open.
      for (final stop in await _siteStops()) {
        if (_batchHeld()) return;
        if (await _pushStop(stop) == _Push.stop) return;
      }
      await _holdOvertakenCloses();
      final queue = await _openUploadQueue();
      // Left out altogether, so that they do not hold back the rest of their day.
      final office = {for (final e in _officeCloses(queue)) e.id};
      final events = queue.where((e) => !office.contains(e.id)).toList();
      if (events.isEmpty) return;

      for (final day in _byBusinessDay(events)) {
        if (_batchHeld()) return;
        final outcome = await _pushDay(_sendable(day));
        if (outcome == _Push.stop || (outcome == _Push.refused && !manual && !tap)) return;
      }
    } catch (_) {
      // Swallow: keeps isPendingSync = true for the next attempt.
    }
  }

  /// Whether an 'uscita' with no clock-in and no name is waiting its turn.
  Future<bool> _hasWaitingOrphan() async => _orphanCloses(
    await _openUploadQueue(),
  ).any((e) => e.syncError == null && e.workLogId == null);

  /// The visits of [day] that have something to send: not the ones the server already has whole,
  /// and not the ones holding a permanent refusal, which wait for a human (a manual sync re-arms
  /// them), and not the ones set aside for now. A visit is kept or left out as one piece, so half
  /// of one is never posted.
  List<CantierePunche> _sendable(List<CantierePunche> day) => [
    for (final visit in _visits(day))
      if (visit.any((e) => e.isPendingSync) &&
          visit.every((e) => e.syncError == null) &&
          !_isAside(visit.first.id))
        ...visit,
  ];

  /// [events] split into visits: a clock-in with the clock-out that follows it, or either alone.
  static List<List<CantierePunche>> _visits(List<CantierePunche> events) {
    final visits = <List<CantierePunche>>[];
    var open = false;
    for (final e in events) {
      if (e.eventType == 'uscita' && open) {
        visits.last.add(e);
      } else {
        visits.add([e]);
      }
      open = e.eventType == 'ingresso';
    }
    return visits;
  }

  /// Holds for the office every clock-out with no clock-in that a newer visit has overtaken: the
  /// server has that newer visit open, and it would be taken for the one to close.
  Future<void> _holdOvertakenCloses() async {
    final queue = await _openUploadQueue();
    for (final close in _orphanCloses(queue)) {
      if (close.syncError != null || close.workLogId != null) continue;
      CantierePunche? opener;
      var overtaken = false;
      for (final e in queue.skip(queue.indexOf(close) + 1)) {
        if (e.eventType == 'ingresso') {
          opener = e;
        } else if (e.eventType == 'uscita') {
          if (opener != null && !opener.isPendingSync && e.isPendingSync) overtaken = true;
          opener = null;
        }
      }
      if (overtaken || (opener != null && !opener.isPendingSync)) {
        await _repo.markSyncError(
          close.id,
          'Uscita non inviata: sul server è già aperta una visita più recente. Chiedi in ufficio.',
        );
      }
    }
  }

  /// Refused 'uscita' rows with no clock-in and no name in this phone's queue, all from an earlier
  /// version of the app. They are not released by a manual sync, only by stopping the visit again.
  Future<List<CantierePunche>> heldForOffice() async => _officeCloses(await _openUploadQueue());

  List<CantierePunche> _officeCloses(List<CantierePunche> queue) =>
      _orphanCloses(queue).where((e) => e.syncError != null && e.workLogId == null).toList();

  /// Everything this device has to show the server about, in chronological order: today's events
  /// (the display day) plus every still-pending event from ANY day (the upload backlog), the
  /// clock-in each pending clock-out ends, and the visit still open. Without the [siteStopEvent]
  /// rows, which belong to no visit of this phone.
  ///
  /// The clock-in matters when it is an earlier day's and already synced: without it an overnight
  /// clock-out looks like one with no clock-in, and would go out with no time of its own.
  Future<List<CantierePunche>> _openUploadQueue() async {
    final byId = <String, CantierePunche>{};
    for (final e in await _repo.getTodayEvents()) {
      byId[e.id] = e;
    }
    for (final e in await _repo.getPendingEvents()) {
      byId[e.id] = e;
      if (e.eventType == 'uscita' && e.notes != cantiereReconciledOrphanMarker) {
        final opener = await _repo.getOpenerOf(e);
        if (opener != null) byId[opener.id] = opener;
      }
    }
    final latest = await _repo.getLatestPunch();
    if (latest != null && latest.eventType == 'ingresso') byId[latest.id] = latest;
    // Resurrection guard — see class doc comment above.
    final queue =
        byId.values
            .where(
              (e) => e.notes != cantiereReconciledOrphanMarker && e.eventType != siteStopEvent,
            )
            .toList()
          ..sort((a, b) => a.eventTime.compareTo(b.eventTime));
    final held = queue.indexWhere((e) => _held.contains(e.id));
    return held == -1 ? queue : queue.sublist(0, held);
  }

  /// [events] (chronological) grouped by the business day the interval they belong to STARTED on,
  /// days ascending. Same rule as TimbraSyncService: a close belongs to the day of the interval it
  /// closes, so an overnight site visit is sent closed, in the day it began — not split so that its
  /// 'uscita' sits alone in the next day's group (where the assembler ignores it and it stays
  /// pending forever).
  List<List<CantierePunche>> _byBusinessDay(List<CantierePunche> events) {
    final days = <DateTime, List<CantierePunche>>{};
    DateTime? openStart;
    for (final e in events) {
      final DateTime day;
      if (e.eventType == 'ingresso') {
        day = _businessTime.businessDateOf(e.eventTime);
        openStart = e.eventTime;
      } else if (e.eventType == 'uscita') {
        day = _businessTime.businessDateOf(openStart ?? e.eventTime);
        openStart = null;
      } else {
        day = _businessTime.businessDateOf(e.eventTime);
      }
      (days[day] ??= <CantierePunche>[]).add(e);
    }
    return days.values.toList();
  }

  bool _batchHeld() {
    final at = _batchRetryAt;
    return at != null && _clock().isBefore(at);
  }

  static Duration _backoffAfter(int failures) =>
      Duration(seconds: 30 * (1 << (failures - 1).clamp(0, 6)));

  void _backOff(Object error, String what) {
    // No signal, or the user's id not known yet, says nothing about the server, and must not make
    // the return of either wait.
    final offline = error is! DioException || error.response == null;
    _batchFailures = offline ? 1 : _batchFailures + 1;
    _batchRetryAt = _clock().add(_backoffAfter(_batchFailures));
    debugPrint(
      'CantiereTimbraSyncService: transient failure (${_describe(error)}); $what, '
      'attempt $_batchFailures',
    );
  }

  /// Whether the visit starting with row [id], just answered with a fault while sent alone, is to
  /// be left out of the queue for a while instead of holding up everything behind it.
  ///
  /// Only from the third time: until then the fault is as likely the server's as the visit's, and
  /// the whole queue waits. Never marked refused, because nothing was decided. Nor is it when the
  /// server refuses the question before a close (not [asked] yet), which waits the same way.
  bool _setAside(String id, Object error, {bool asked = true}) {
    if (error is! DioException || error.response == null) return false;
    if (error.response!.statusCode! < 500 && asked) return false;
    final faults = _faults[id] = (_faults[id] ?? 0) + 1;
    if (faults < 3) return false;
    _asideUntil[id] = _clock().add(_backoffAfter(faults));
    return true;
  }

  /// Assembles and POSTs one business day's events. See [_Push] for what the caller does next.
  Future<_Push> _pushDay(List<CantierePunche> day) async {
    // Days already fully synced are common (today's events are always in the read).
    if (!day.any((e) => e.isPendingSync)) return _Push.ok;

    // Closes whose opening event this device never recorded — see [_orphanCloses]. They are
    // drained by [_pushStop], not by the batch.
    final orphanCloses = _orphanCloses(day);
    final orphanIds = {for (final c in orphanCloses) c.id};

    // BEFORE the batch, deliberately. The visit such a close ends is the one the server has open,
    // and the batch below may open a newer one: draining this first means the end lands on the
    // shift it belongs to instead of the one just created.
    for (final close in orphanCloses) {
      final outcome = await _pushStop(close);
      if (outcome == _Push.ok) continue;
      // A close of this day not tried yet would still be sent by a later run, after whatever the
      // following days had opened by then.
      return close == orphanCloses.last ? outcome : _Push.stop;
    }

    final intervals = assembleCantiereIntervals(day, businessDateOf: _businessTime.businessDateOf);
    if (intervals.isNotEmpty) {
      // Clock-ins the server already has, so what goes out is only the close. It checks a ticket
      // even then, and one deleted since would block the close for good; and it takes a
      // description as the closing note, so the arrival's would overwrite an office correction.
      final known = {
        for (final e in day)
          if (e.eventType == 'ingresso' && !e.isPendingSync) e.id: e,
      };
      final dtos = intervals
          .map(
            (i) => CantiereMobileSessionDto(
              clientId: i.clientId,
              cantiereId: i.cantiereId,
              customerId: i.customerId,
              ticketId: known.containsKey(i.clientId) ? null : i.ticketId,
              description: i.description == known[i.clientId]?.description ? null : i.description,
              startTime: i.startTime,
              endTime: i.endTime,
              latitude: i.latitude,
              longitude: i.longitude,
              departureLatitude: i.departureLatitude,
              departureLongitude: i.departureLongitude,
              safetyNotes: i.safetyNotes,
              workOrderNumber: i.workOrderNumber,
              equipmentUsed: i.equipmentUsed,
              teamSize: i.teamSize,
              weatherConditions: i.weatherConditions,
              // Read once per batch, at send time — see TimbraSyncService._pushDay's same field.
              deviceUtc: _clock().toUtc(),
            ),
          )
          .toList();

      // Without the orphan closes, which landed above; the in-memory rows still read pending.
      final visits = _visits(day.where((p) => !orphanIds.contains(p.id)).toList());
      final List<CantiereMobileSessionResult> results;
      try {
        results = await _apiClient.upsertSessions(dtos);
        // The server answers per session, already filtered: it only fills the field in when the
        // two clocks actually disagreed. One report per batch — every session in it carried the
        // same device reading (see the `deviceUtc` above), so repeating it would say the same
        // thing several times.
        for (final result in results) {
          final seconds = result.clockDisagreementSeconds;
          if (seconds != null) {
            _onClockDisagreement?.call(seconds);
            break;
          }
        }
        _batchFailures = 0;
        _batchRetryAt = null;
      } catch (e) {
        // Before the permanent branch: a 426 is not a refusal of these events. They stay pending,
        // unmarked, and the run stops without touching the backoff counters.
        if (_updateLatch.trip(e)) return _Push.stop;
        if (_isPermanent(e)) {
          if (visits.length > 1) return _pushOneByOne(visits);
          await _handleRefusedBatch(visits.single, e);
          return _Push.refused;
        }
        if (visits.length > 1 && e is DioException && (e.response?.statusCode ?? 0) >= 500) {
          return _pushOneByOne(visits);
        }
        if (visits.length == 1 && _setAside(visits.single.first.id, e)) return _Push.ok;
        _backOff(e, '${day.where((p) => p.isPendingSync).length} pending event(s) held');
        return _Push.stop;
      }
      for (final visit in visits) {
        _faults.remove(visit.first.id);
      }

      final overruled = _overruledCloses(day, intervals, results);
      // Mark every local event of this day as synced (by event id, which is the clientId of the
      // interval it opened; the matching 'uscita' event shares the interval and is marked too).
      // The orphan closes are excluded: they were marked by [_pushStop] when their own
      // call landed, and the in-memory rows still read `isPendingSync`.
      await _repo.markSynced([
        for (final e in day)
          if (e.isPendingSync && !orphanIds.contains(e.id) && !overruled.containsKey(e)) e.id,
      ]);
      for (final MapEntry(key: close, value: serverEnd) in overruled.entries) {
        final outcome = await _settleOverruled(close, serverEnd);
        if (outcome != _Push.ok) return outcome;
      }
    }

    return _Push.ok;
  }

  /// The clock-outs in [day] the server ignored, each with the end it has ("HH:mm"). It answers 200
  /// for a visit that is already closed and leaves it as it is.
  Map<CantierePunche, String> _overruledCloses(
    List<CantierePunche> day,
    List<CantiereWorkInterval> intervals,
    List<CantiereMobileSessionResult> results,
  ) {
    final overruled = <CantierePunche, String>{};
    for (final i in intervals) {
      final serverEnd = results.where((r) => r.clientId == i.clientId).firstOrNull?.endTime;
      final end = i.endTime;
      if (serverEnd == null || end == null) continue;
      final close = day
          .where((e) => e.eventType == 'uscita' && e.isPendingSync && e.eventTime == end)
          .firstOrNull;
      final other = _otherEnd(
        end,
        Duration(hours: serverEnd.hour, minutes: serverEnd.minute, seconds: serverEnd.second),
      );
      if (close != null && other != null) overruled[close] = other;
    }
    return overruled;
  }

  /// [close] ended a visit that somebody else (a lead, the badge) had already closed at
  /// [serverEnd]. If they opened another one before the tap, that is the visit the technician was
  /// on and meant to stop, so it is ended with the time of the tap. Otherwise the server's end
  /// stands.
  ///
  /// Until this is settled the row stays pending: the next run sends the visit again, gets the same
  /// answer and comes back here.
  Future<_Push> _settleOverruled(CantierePunche close, String serverEnd) async {
    final String? kept;
    try {
      var name = close.workLogId;
      if (name == null) {
        final SiteOpenVisit open;
        (open, name) = await _nameVisitOf(close);
        if (open == SiteOpenVisit.unclear) {
          await _repo.markSyncError(close.id, siteStopForOfficeMessage);
          return _Push.ok;
        }
      }
      if (name == null) {
        kept = serverEnd;
      } else {
        final result = await _apiClient.endCantiere(_endRequestFor(close, name));
        kept = _otherEnd(close.eventTime, result.alreadyClosedAt);
      }
      if (kept != null) _closedElsewhere[close.id] = kept;
    } catch (e) {
      if (_updateLatch.trip(e)) return _Push.stop;
      if (_isPermanent(e)) {
        await _repo.markSyncError(close.id, _refusedStopMessage(e));
        return _Push.refused;
      }
      _backOff(e, 'a clock-out of a visit closed elsewhere held');
      return _Push.stop;
    }
    await _delivered(close, serverEnd: kept);
    return _Push.ok;
  }

  static EndCantiereRequest _endRequestFor(CantierePunche close, String name) => EndCantiereRequest(
    workLogId: name,
    description: close.description,
    departureLatitude: close.departureLatitude,
    departureLongitude: close.departureLongitude,
    safetyNotes: close.safetyNotes,
    deviceUtc: close.eventTime,
  );

  /// The server refuses a batch whole for the sake of one visit in it, or fails on it, so then each
  /// is sent alone: only the one at fault is held, and the others' hours go through.
  Future<_Push> _pushOneByOne(List<List<CantierePunche>> visits) async {
    var outcome = _Push.ok;
    for (final visit in visits) {
      switch (await _pushDay(visit)) {
        case _Push.stop:
          return _Push.stop;
        case _Push.refused:
          outcome = _Push.refused;
        case _Push.ok:
          break;
      }
    }
    return outcome;
  }

  /// The 'uscita' rows in [day] that no local opening event closes in front of.
  ///
  /// The normal case is a clock-in this phone recorded: the pair folds into one interval and the
  /// batch carries it. An 'uscita' with nothing open before it closes a visit this device has no
  /// row for (see the header) and was recorded with no signal. The assembler can only pair events
  /// it has, so such a row used to be invisible to the upload: it stayed pending forever while the
  /// server kept the shift open, and the hours were lost at payroll. It cannot simply be batched
  /// with the rest: this phone does not know the visit's key, and with one of its own the batch
  /// would open a second, empty shift.
  List<CantierePunche> _orphanCloses(List<CantierePunche> day) {
    final orphans = <CantierePunche>[];
    var open = false;
    for (final e in day) {
      switch (e.eventType) {
        case 'ingresso':
          open = true;
        case 'uscita':
          if (open) {
            open = false;
          } else if (e.isPendingSync) {
            // Only the queued ones: a close already delivered must not be re-sent on every sweep.
            orphans.add(e);
          }
        default:
          break;
      }
    }
    return orphans;
  }

  /// Ends the visit [close] names, at its time. One with no name yet (recorded before the app kept
  /// it, or with nothing on screen to take it from) is first matched to the visits open; when that
  /// settles nothing, it is held.
  ///
  /// A visit already closed is the desired end state: the row is marked synced like a success. A
  /// visit the server does not have is not: that closed nothing.
  Future<_Push> _pushStop(CantierePunche close) async {
    var name = close.workLogId;
    var asked = name != null;
    String? serverEnd;
    try {
      final bool wasOpen;
      if (name == null) {
        final SiteOpenVisit open;
        (open, name) = await _nameVisitOf(close, cantiereId: close.cantiereId);
        if (open == SiteOpenVisit.onlyNewer || open == SiteOpenVisit.unclear) {
          await _repo.markSyncError(close.id, siteStopForOfficeMessage);
          return _Push.ok;
        }
        wasOpen = name != null;
        asked = true;
      } else {
        wasOpen = await _seemsOpen(name);
      }
      Duration? closedAt;
      if (name != null) {
        final result = await _apiClient.endCantiere(_endRequestFor(close, name));
        closedAt = result.alreadyClosedAt;
        final seconds = result.clockDisagreementSeconds;
        // For a close that waited, this is how long, not how wrong the phone's clock is.
        final waited = _clock().difference(close.eventTime);
        if (seconds != null && waited < const Duration(minutes: 2)) {
          _onClockDisagreement?.call(seconds);
        }
      }
      serverEnd = _otherEnd(close.eventTime, closedAt);
      // Closed at this very time means by this very stop, whose reply was lost.
      if (serverEnd != null || (closedAt == null && !wasOpen)) {
        _closedElsewhere[close.id] = serverEnd;
      }
    } catch (e) {
      if (_updateLatch.trip(e)) {
        return _Push.stop; // the close stays queued and unmarked (see the batch catch above)
      } else if (asked && _isPermanent(e)) {
        await _repo.markSyncError(close.id, _refusedStopMessage(e));
        return _Push.refused;
      } else {
        // A refusal of the question decides nothing about the close: it waits, unmarked.
        //
        // An 'uscita' lets a later visit pass only once the server has answered the question: its
        // turn in the queue is part of how it finds its visit. The others need no turn.
        if ((asked || close.eventType == siteStopEvent) && _setAside(close.id, e, asked: asked)) {
          return _Push.ok;
        }
        _backOff(e, 'a clock-out of a visit not opened here held');
        return _Push.stop;
      }
    }

    _faults.remove(close.id);
    _batchFailures = 0;
    _batchRetryAt = null;
    await _delivered(close, serverEnd: serverEnd);
    return _Push.ok;
  }

  static String _refusedStopMessage(Object e) =>
      e is DioException && e.response?.statusCode == 404
          ? siteVisitUnknownMessage
          : humanErrorMessage(e, azione: 'chiudere la timbratura cantiere');

  /// The server answered and refused: this exact request will never be accepted, so retrying it
  /// unattended is pointless and hiding it is worse. Every still-pending event of the day gets the
  /// sentence the technician can act on, through [ICantiereSessionRepository.markSyncError], which
  /// also takes it out of the automatic sweep. Nothing is deleted, nothing is orphan-marked.
  Future<void> _handleRefusedBatch(List<CantierePunche> day, Object error) async {
    final message = humanErrorMessage(error, azione: 'inviare la timbratura cantiere');
    final held = day.where((e) => e.isPendingSync).toList();
    for (final e in held) {
      await _repo.markSyncError(e.id, message);
    }
    debugPrint(
      'CantiereTimbraSyncService: batch refused (${_describe(error)}); marked '
      '${held.length} event(s) with a sync error (${held.map((e) => e.id).join(', ')})',
    );
  }

  /// Releases rows held by a permanent refusal so a user-initiated sync tries them again. The
  /// events stay pending either way — only the hold (the message) is dropped.
  Future<void> _clearSyncErrors() async {
    final office = {for (final e in await heldForOffice()) e.id};
    for (final e in await _repo.getPendingEvents()) {
      if (e.syncError != null && !office.contains(e.id)) await _repo.markSyncError(e.id, null);
    }
  }

  static String _describe(Object e) =>
      e is DioException ? '${e.response?.statusCode ?? e.type.name}' : e.runtimeType.toString();

  /// Whether the server ANSWERED and refused in a way retrying cannot fix: any non-transient
  /// response. Anything with no response at all (radio down, timeout, a programming error) is not
  /// permanent — nothing was decided server-side, and marking the technician's punch refused on the
  /// strength of it would be a lie. Mirrors timbra_sync_service.dart's `_handleRefusedBatch` gate.
  static bool _isPermanent(Object e) => e is DioException && e.response != null && !_isTransient(e);

  /// Whether retrying the same request unattended could plausibly succeed: no response at all
  /// (radio/timeout), a server fault (5xx), explicit back-pressure (408/429), or two writes of one
  /// row at once (409 `concurrency_conflict`, unlike the 409 of a rule). 401 counts too: the auth
  /// interceptor's silent refresh can leave the original 401 surfacing when the refresh failed for
  /// a non-definitive reason. Mirrors timbra_sync_service.dart / submission_queue.dart.
  static bool _isTransient(Object e) {
    if (e is! DioException) return false;
    final status = e.response?.statusCode;
    if (status == null) return e.type != DioExceptionType.badResponse;
    if (status == 409) return ProblemDetails.bodyOf(e)?['code'] == 'concurrency_conflict';
    return status >= 500 || status == 401 || status == 408 || status == 429;
  }

  /// Whether [e] is the server saying no to the punch itself. Not a 426, which refuses the build.
  static bool isRefusal(Object e) =>
      _isPermanent(e) && (e as DioException).response?.statusCode != 426;
}

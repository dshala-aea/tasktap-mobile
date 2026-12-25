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
//     * transient (no response, timeout, 5xx, 401, 408, 429) → the events stay
//       pending and the next attempt backs off in memory (30s, 60s, 120s…, capped
//       at _maxBatchAttempts per app session, or immediately after a manual sync).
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
// Orphan closes: an 'uscita' with no local 'ingresso' in front of it closes a visit this device
// did not open (a lead's batch start, another phone) or opened with an app version that kept no
// local row. The batch cannot carry it — the server's visit has no clientId to match — so it is
// drained through the online `end` route instead, before the batch, while the session it belongs
// to is still the one the server has open. That route takes no time and no visit id, so the
// server records the moment it is SENT. See [_pushOrphanClose].
// ══════════════════════════════════════════════════════════════════════════════

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/time/business_time.dart';
import '../../core/time/business_time_providers.dart' show businessTimeProvider;
import '../../core/update/update_required_state.dart';
import '../../core/utils/error_message.dart';
import '../../presentation/providers/clock_disagreement_provider.dart'
    show cantiereClockDisagreementProvider;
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
  // discarded. To avoid hammering the server we back off in memory and stop after
  // [_maxBatchAttempts] until the next app start or a manual sync.
  static const _maxBatchAttempts = 5;
  int _batchFailures = 0;
  DateTime? _batchRetryAt;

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

  // ── Clock-ins being sent right now ──────────────────────────────────────────
  // CantiereVisitRecorder writes the 'ingresso' before it asks the online `start` route, which can
  // still refuse it. The batch has none of that route's checks, so the row, and whatever follows
  // it, stays out of the queue until the answer is in. In memory only: after a restart nobody is
  // waiting for the answer any more and the batch is the right way to send it.
  final Set<String> _heldStarts = {};

  void holdStart(String id) => _heldStarts.add(id);

  void releaseStart(String id) => _heldStarts.remove(id);

  /// Pushes every cantiere event this device still owes the server.
  ///
  /// [manual] (a user-initiated sync) clears the backoff and releases the rows held back by a
  /// previous permanent refusal, so they are tried again, except those of [heldForOffice].
  ///
  /// While a clock-out with no clock-in is waiting behind a backoff, a manual sync does nothing:
  /// `end` takes no visit id, so sending that close now, or a newer visit ahead of it, could end
  /// the wrong one. The automatic sweep retries in order, as it would have.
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
    return _byBusinessDay(events).any((day) => _sendable(day).isNotEmpty);
  }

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
        if (_batchFailures > 0 &&
            _orphanCloses(await _openUploadQueue()).any((e) => e.syncError == null)) {
          return;
        }
        _batchFailures = 0;
        _batchRetryAt = null;
        _updateLatch.release();
        await _clearSyncErrors();
      } else if (tap &&
          _batchFailures > 0 &&
          !_orphanCloses(await _openUploadQueue()).any((e) => e.syncError == null)) {
        _batchFailures = 0;
        _batchRetryAt = null;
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

  /// The visits of [day] that have something to send: not the ones the server already has whole,
  /// and not the ones holding a permanent refusal, which wait for a human (a manual sync re-arms
  /// them). A visit is kept or left out as one piece, so half of one is never posted.
  List<CantierePunche> _sendable(List<CantierePunche> day) => [
    for (final visit in _visits(day))
      if (visit.any((e) => e.isPendingSync) && visit.every((e) => e.syncError == null)) ...visit,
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
  /// server has that newer visit open, and the end route would close it instead.
  Future<void> _holdOvertakenCloses() async {
    final queue = await _openUploadQueue();
    for (final close in _orphanCloses(queue)) {
      if (close.syncError != null) continue;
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

  /// Refused clock-outs with no clock-in in this phone's queue. The end route takes neither a
  /// visit id nor, from here, a time: sending one again would close whatever visit is open now.
  /// They are never released; the office has to close the visit.
  Future<List<CantierePunche>> heldForOffice() async => _officeCloses(await _openUploadQueue());

  List<CantierePunche> _officeCloses(List<CantierePunche> queue) =>
      _orphanCloses(queue).where((e) => e.syncError != null).toList();

  /// Everything this device has to show the server about, in chronological order: today's events
  /// (the display day) plus every still-pending event from ANY day (the upload backlog), the
  /// clock-in each pending clock-out ends, and the visit still open.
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
    final queue = byId.values.where((e) => e.notes != cantiereReconciledOrphanMarker).toList()
      ..sort((a, b) => a.eventTime.compareTo(b.eventTime));
    final held = queue.indexWhere((e) => _heldStarts.contains(e.id));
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
    if (_batchFailures >= _maxBatchAttempts) return true;
    final at = _batchRetryAt;
    return at != null && _clock().isBefore(at);
  }

  /// Assembles and POSTs one business day's events. See [_Push] for what the caller does next.
  Future<_Push> _pushDay(List<CantierePunche> day) async {
    // Days already fully synced are common (today's events are always in the read).
    if (!day.any((e) => e.isPendingSync)) return _Push.ok;

    // Closes whose opening event this device never recorded — see [_orphanCloses]. They are
    // drained by [_pushOrphanClose], not by the batch.
    final orphanCloses = _orphanCloses(day);
    final orphanIds = {for (final c in orphanCloses) c.id};

    // BEFORE the batch, deliberately. The end route closes "the current user's open session", and
    // the batch below may open a newer one for a later visit: draining this first means the end
    // lands on the shift it belongs to instead of the one just created.
    for (final close in orphanCloses) {
      final outcome = await _pushOrphanClose(close);
      if (outcome == _Push.ok) continue;
      // A close of this day not tried yet would still be sent by a later run, after whatever the
      // following days had opened by then.
      return close == orphanCloses.last ? outcome : _Push.stop;
    }

    final intervals = assembleCantiereIntervals(day, businessDateOf: _businessTime.businessDateOf);
    if (intervals.isNotEmpty) {
      final dtos = intervals
          .map(
            (i) => CantiereMobileSessionDto(
              clientId: i.clientId,
              cantiereId: i.cantiereId,
              customerId: i.customerId,
              ticketId: i.ticketId,
              description: i.description,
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

      try {
        final results = await _apiClient.upsertSessions(dtos);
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
          // The orphan closes landed above; the in-memory rows still read pending.
          final visits = _visits(day.where((p) => !orphanIds.contains(p.id)).toList());
          if (visits.length > 1) return _pushOneByOne(visits);
          await _handleRefusedBatch(day.where((p) => !orphanIds.contains(p.id)).toList(), e);
          return _Push.refused;
        }
        _batchFailures++;
        final backoff = Duration(seconds: 30 * (1 << (_batchFailures - 1).clamp(0, 6)));
        _batchRetryAt = _clock().add(backoff);
        debugPrint(
          'CantiereTimbraSyncService: transient failure (${_describe(e)}); '
          '${day.where((p) => p.isPendingSync).length} pending event(s) held, '
          'attempt $_batchFailures/$_maxBatchAttempts',
        );
        return _Push.stop;
      }

      // Mark every local event of this day as synced (by event id, which is the clientId of the
      // interval it opened; the matching 'uscita' event shares the interval and is marked too).
      // The orphan closes are excluded: they were marked by [_pushOrphanClose] when their own
      // call landed, and the in-memory rows still read `isPendingSync`.
      await _repo.markSynced(
        day.where((e) => e.isPendingSync && !orphanIds.contains(e.id)).map((e) => e.id).toList(),
      );
    }

    return _Push.ok;
  }

  /// The server refuses a batch whole for the sake of one visit in it, so after a refusal each is
  /// sent alone: only the one at fault is held, and the others' hours go through.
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
  /// server kept the shift open, and the hours were lost at payroll. It is also why the row cannot simply be batched: the batch matches on a
  /// clientId the server-created punch was never given, so it would open a second, empty shift.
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

  /// Drains one close through the online `end` route — exactly the call the clock-out screen would
  /// have made with signal, which closes the current user's open session.
  ///
  /// A 404 is the desired end state, not a failure: the server has no open session left (the
  /// office closed it, or an earlier attempt landed and only the reply was lost). It marks the row
  /// synced like a success.
  Future<_Push> _pushOrphanClose(CantierePunche close) async {
    try {
      final clockDisagreement = await _apiClient.endCantiere(
        EndCantiereRequest(
          description: close.description,
          departureLatitude: close.departureLatitude,
          departureLongitude: close.departureLongitude,
          safetyNotes: close.safetyNotes,
        ),
      );
      // This route records no device clock (the close's instant is the queued event's, not the
      // send time), so the server normally measures nothing here — but if it does answer with a
      // disagreement, the technician should hear it like any other.
      if (clockDisagreement != null) {
        _onClockDisagreement?.call(clockDisagreement);
      }
    } catch (e) {
      if (_updateLatch.trip(e)) {
        return _Push.stop; // the close stays queued and unmarked (see the batch catch above)
      } else if (e is DioException && e.response?.statusCode == 404) {
        // Nothing open on the server any more — the visit is closed either way.
      } else if (_isPermanent(e)) {
        await _repo.markSyncError(
          close.id,
          humanErrorMessage(e, azione: 'chiudere la timbratura cantiere'),
        );
        return _Push.refused;
      } else {
        _batchFailures++;
        final backoff = Duration(seconds: 30 * (1 << (_batchFailures - 1).clamp(0, 6)));
        _batchRetryAt = _clock().add(backoff);
        debugPrint(
          'CantiereTimbraSyncService: transient failure closing an orphan punch '
          '(${_describe(e)}); attempt $_batchFailures/$_maxBatchAttempts',
        );
        return _Push.stop;
      }
    }

    await _repo.markSynced([close.id]);
    return _Push.ok;
  }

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
  /// (radio/timeout), a server fault (5xx), or explicit back-pressure (408/429). 401 counts too:
  /// the auth interceptor's silent refresh can leave the original 401 surfacing when the refresh
  /// failed for a non-definitive reason, and the retry cap bounds it. Mirrors
  /// timbra_sync_service.dart / submission_queue.dart.
  static bool _isTransient(Object e) {
    if (e is! DioException) return false;
    final status = e.response?.statusCode;
    if (status == null) return e.type != DioExceptionType.badResponse;
    return status >= 500 || status == 401 || status == 408 || status == 429;
  }

  /// Whether [e] is the server saying no to the punch itself. Not a 426, which refuses the build.
  static bool isRefusal(Object e) =>
      _isPermanent(e) && (e as DioException).response?.statusCode != 426;
}

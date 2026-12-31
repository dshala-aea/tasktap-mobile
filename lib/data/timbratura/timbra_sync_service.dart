// dart format width=100
// ══════════════════════════════════════════════════════════════════════════════
// TimbraSyncService
//
// Assembles today's work intervals from local events, sends them to the
// backend via WorklogApiClient, and marks the synced events locally.
//
// Design:
// - syncNow() is idempotent: the server upserts by clientId, so re-sending
//   is always safe even if a previous sync already succeeded.
// - Errors are silently swallowed: timbra stays fully functional offline;
//   isPendingSync remains true so the next sync attempt will retry.
//
// Shifts started on another device (orphan-marked opener) are NOT sent through the batch: their
// Fine / Pausa / Ripresa taps are executed against POST /worklog/end, break/start, break/end.
// See remote_shift.dart for the model, the online-only/TTL policy and the backend follow-up.
//
// Resurrection guard:
// - Sessions whose opener (ingresso/ripresa) WorkLogReconciler has flagged with
//   `reconciledOrphanMarker` are excluded before assembling intervals. Those openers represent a
//   shift the server has already told this device (via GET /worklog/today) is closed elsewhere
//   — a stale local push of that same interval, still "active" (endTime null) from this device's
//   point of view, would re-open or extend a worklog the server considers finished. See
//   work_log_reconciler.dart for the write side of this marker.
// ══════════════════════════════════════════════════════════════════════════════

import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../features/timbra/timbra_providers.dart' show workSessionRepositoryProvider;
import '../../presentation/providers/clock_disagreement_provider.dart';
import '../../core/crash_reporting/crash_reporter.dart';
import '../../core/time/business_time.dart';
import '../../core/time/business_time_providers.dart';
import '../../core/update/update_required_state.dart';
import '../api/dio_client.dart';
import '../local/app_database.dart' show WorkSession;
import '../worklogs/active_tracker_api_client.dart';
import 'punch_pipeline_flag.dart';
import 'punch_snapshot.dart';
import 'punch_snapshot_providers.dart';
import 'remote_shift.dart';
import 'timbra_notice.dart';
import 'timbra_session_assembler.dart';
import 'work_log_refresh_coordinator.dart';
import 'work_session_repository.dart';
import 'worklog_api_client.dart';

// ── Provider ──────────────────────────────────────────────────────────────────

final Provider<TimbraSyncService> timbraSyncServiceProvider = Provider<TimbraSyncService>((ref) {
  final repo = ref.watch(workSessionRepositoryProvider);
  final dio = ref.watch(dioProvider);
  final apiClient = WorklogApiClient(dio);
  var seq = 0;
  return TimbraSyncService(
    repo: repo,
    apiClient: apiClient,
    fetchActive: ActiveTrackerApiClient(dio).getActive,
    businessTime: ref.watch(businessTimeProvider),
    // After a REST command lands, is retired or a batch is refused, re-read the server so
    // local == server. sync:false: we are the sync, do not loop back into it.
    onRemoteCommandsApplied: () =>
        ref.read(workLogRefreshCoordinatorProvider).refreshNow(sync: false),
    onNotice: (m) => ref.read(timbraNoticeProvider.notifier).state = TimbraNotice(m, ++seq),
    // The server measured this phone's clock against its own receipt. The phone cannot make that
    // comparison — it never sees a receipt instant — so when the answer comes back flagged it is
    // surfaced on the timbra screen, where the technician is standing.
    onClockDisagreement: (seconds) =>
        ref.read(timbraClockDisagreementProvider.notifier).record(seconds),
    punchPipelineEnabled: ref.read(punchPipelineEnabledReaderProvider),
    onPunchState: (snapshot) => ref.read(punchSnapshotProvider.notifier).replace(snapshot),
    onUpdateRequired: () => ref.read(updateRequiredProvider.notifier).markRequired(),
    isUpdateRequired: () => ref.read(updateRequiredProvider),
  );
});

/// What the technician is told when the server refuses one of their taps (unified pipeline). Reason codes
/// are the server's stable ones; anything unknown gets the generic text.
///
/// With the server's [snapshot] the text says WHAT the server holds and since when ("risultavi in pausa
/// dalle 12:05"), so the technician can tell what happened without asking the office.
String punchRejectionMessage(String? reason, {PunchSnapshot? snapshot}) {
  String at(DateTime utc) => DateFormat('HH:mm').format(utc.toLocal());
  final breakSince = snapshot?.status == PunchStatus.onBreak ? snapshot?.breakStartedAtUtc : null;
  final head = snapshot?.headAtUtc;

  return switch (reason) {
    'superseded' when head != null =>
      'Una timbratura non è stata registrata: sul server c\'è già un evento più recente, delle '
          '${at(head)}. Se serve, avvisa l\'ufficio.',
    'superseded' =>
      'Una timbratura non è stata registrata: sul server c\'è già un evento più recente. '
          'Se serve, avvisa l\'ufficio.',
    'not_clocked_in' =>
      'Una timbratura non è stata registrata: sul server non risultavi in servizio.',
    'on_break' when breakSince != null =>
      'Una timbratura non è stata registrata: sul server risultavi in pausa dalle ${at(breakSince)}.',
    'on_break' => 'Una timbratura non è stata registrata: sul server risultavi in pausa.',
    'too_old' =>
      'Una timbratura non è stata registrata: è più vecchia di 3 giorni. Avvisa l\'ufficio.',
    'in_future' => 'Una timbratura non è stata registrata: controlla data e ora del telefono.',
    'payroll_period_locked' => payrollLockedMessage,
    _ => serverErrorMessage,
  };
}

// ── Service ───────────────────────────────────────────────────────────────────

class TimbraSyncService {
  TimbraSyncService({
    required IWorkSessionRepository repo,
    required WorklogApiClient apiClient,
    Future<List<ActiveTracker>> Function()? fetchActive,
    void Function()? onRemoteCommandsApplied,
    void Function(String message)? onNotice,
    void Function(int seconds)? onClockDisagreement,
    DateTime Function()? clock,
    BusinessTime? businessTime,
    Future<bool> Function()? punchPipelineEnabled,
    void Function(PunchSnapshot snapshot)? onPunchState,
    void Function()? onUpdateRequired,
    bool Function()? isUpdateRequired,
  }) : _updateLatch = UpdateRequiredLatch(
         markRequired: onUpdateRequired,
         isRequired: isUpdateRequired,
       ),
       _punchPipelineEnabled = punchPipelineEnabled,
       _onPunchState = onPunchState,
       _repo = repo,
       _apiClient = apiClient,
       _fetchActive = fetchActive,
       _onRemoteCommandsApplied = onRemoteCommandsApplied,
       _onNotice = onNotice,
       _onClockDisagreement = onClockDisagreement,
       _clock = clock ?? DateTime.now,
       _businessTime = businessTime ?? BusinessTime.fallback(clock: clock);

  final IWorkSessionRepository _repo;
  final WorklogApiClient _apiClient;

  /// Whether this tenant's taps go through the unified punch pipeline (EPIC 29). Read at every sync, so a
  /// tenant switched over (or back) is followed without a restart. Null = never (legacy interval batch).
  final Future<bool> Function()? _punchPipelineEnabled;

  /// The server's `state` from each answer of the unified pipeline: the phone replaces its snapshot
  /// with it and shows that (plus the taps still unanswered), instead of correcting its log.
  final void Function(PunchSnapshot snapshot)? _onPunchState;
  final Future<List<ActiveTracker>> Function()? _fetchActive;
  final void Function()? _onRemoteCommandsApplied;
  final void Function(String message)? _onNotice;

  /// Called with the server's measurement when a queued batch comes back flagged as a clock
  /// disagreement. Null-safe because most constructions (tests, background syncs) have no UI to
  /// tell, and the advice is advisory — never a reason to fail a sync that otherwise succeeded.
  final void Function(int seconds)? _onClockDisagreement;

  final DateTime Function() _clock;

  /// The tenant's business calendar: decides which events belong to the same day when a batch
  /// carries a backlog from more than one (see [_byBusinessDay]).
  final BusinessTime _businessTime;

  bool _running = false;
  bool _rerun = false;

  /// True once this instance has sent any remote command. Only the very first send of an instance,
  /// on a tap younger than [_freshTap], may skip the server-state check: anything else could be a
  /// retry of a send whose response was lost (possibly by a previous process — nothing about
  /// "already attempted" survives a restart, so it is never trusted).
  bool _sentAny = false;
  static const _freshTap = Duration(seconds: 3);

  // ── Service-not-active hold (402, 403 TenantSuspended) ──────────────────────
  // Not a verdict on the punches: they stay pending and nothing newer is sent. To avoid hammering
  // the server the retries back off in memory, up to 32 minutes apart. They never stop for good: the
  // service can come back while the app stays open. A manual sync does not wait.
  int _inactiveRefusals = 0;
  DateTime? _batchRetryAt;
  final Set<String> _noticeKinds = {};

  /// Trips on a 426 (this build is below the minimum). Such an answer refuses the BUILD, not the
  /// punches: nothing is retired (`markSyncFailed`), no notice is shown, and sending stops until
  /// the app restarts, the app-wide state clears, or a manual sync.
  final UpdateRequiredLatch _updateLatch;

  /// Syncs every work interval this device still owes the server.
  ///
  /// - The queue is NOT day-scoped: today's events plus EVERY pending event from any earlier day
  ///   (see [_openUploadQueue]). A punch recorded offline before midnight is sent the next time
  ///   the app has a connection — before this, it was never sent and never even counted as
  ///   pending.
  /// - Taps on a shift that started on ANOTHER device are executed first, as REST commands (see
  ///   [_runRemoteCommands]).
  /// - The remaining, locally-originated events are assembled into intervals and POSTed
  ///   (idempotent — safe to resend everything every time). One POST per business day, so a
  ///   multi-day backlog arrives as the days it actually happened on.
  /// - On success marks every event of that day as isPendingSync = false.
  /// - A transient failure is swallowed: offline use is unaffected and the events stay pending.
  ///   So is "the company has no active service" (402, 403 `TenantSuspended`), with a backoff.
  ///   Any other PERMANENT batch refusal (4xx, e.g. 409 active_session_exists because another device
  ///   already has an open row) retires the dead events instead of retrying forever, because
  ///   pending events also freeze the reconciler (local unsynced events always win).
  ///
  /// Reentrancy: overlapping calls (punch + reconnect + poll) must not execute the same REST
  /// command twice, so a call arriving mid-run schedules one more pass instead of running beside.
  ///
  /// [manual] (a user-initiated sync) clears the hold so held events are tried again.
  Future<void> syncNow({bool manual = false}) async {
    if (manual) {
      _releaseHold();
      _updateLatch.release();
    } else if (_updateLatch.blocked) {
      return;
    }
    if (_running) {
      _rerun = true;
      return;
    }
    _running = true;
    try {
      do {
        _rerun = false;
        await _syncOnce();
      } while (_rerun);
    } finally {
      _running = false;
    }
  }

  /// Everything this device has to show the server about, in chronological order: today's visible
  /// events (the display day, which the interval state and the remote-shift analysis need in full)
  /// plus every still-pending event from ANY day (the upload backlog), plus the already-sent events
  /// of the shifts those belong to (see [_addSentContext]). Deduplicated by id.
  Future<List<WorkSession>> _openUploadQueue() async {
    final byId = <String, WorkSession>{};
    for (final s in await _repo.getTodaySessions()) {
      byId[s.id] = s;
    }
    for (final s in await _repo.getPendingSessions()) {
      byId[s.id] = s;
    }
    if (byId.values.any(_isUnsent)) await _addSentContext(byId);
    return byId.values.toList()..sort((a, b) => a.eventTime.compareTo(b.eventTime));
  }

  static bool _isUnsent(WorkSession s) => s.isPendingSync && s.notes != reconciledOrphanMarker;

  /// A pausa, ripresa or fine can only be sent with the events before it: the interval batch is
  /// keyed by the opener. When the ingresso was sent on an EARLIER day (the service stopped being
  /// active, or the signal went, during the shift and came back after midnight) neither read above
  /// returns it, and the closing tap would be drained as unsendable. So bring back the whole shift
  /// from its ingresso; re-sending is idempotent. A shift whose ingresso is a reconciler correction
  /// is left out: it is not ours to re-send.
  Future<void> _addSentContext(Map<String, WorkSession> byId) async {
    final shift = <WorkSession>[];
    for (final s in await _repo.getAllSessions()) {
      if (s.eventType == 'ingresso') shift.clear();
      shift.add(s);
      final opener = shift.first;
      if (_isUnsent(s) &&
          opener.eventType == 'ingresso' &&
          opener.notes != reconciledOrphanMarker) {
        for (final e in shift) {
          byId.putIfAbsent(e.id, () => e);
        }
      }
      if (s.eventType == 'fine') shift.clear();
    }
  }

  /// [sessions] (chronological) grouped by the business day the interval they belong to STARTED
  /// on, days in ascending order. The events themselves keep their order inside each group.
  ///
  /// A closing event belongs to the day of the interval it closes, not to the day it happened on:
  /// a night shift 22:00 → 06:00 is ONE interval, sent closed in the day it began. Grouping by each
  /// event's own day would split it, leaving the 'fine' alone in the next day's group where the
  /// assembler (correctly) ignores a close with no opener — pending forever, never sent, and
  /// freezing the reconciler's unsynced guard.
  List<List<WorkSession>> _byBusinessDay(List<WorkSession> sessions) {
    final days = <DateTime, List<WorkSession>>{};
    DateTime? openStart;
    for (final s in sessions) {
      final DateTime day;
      if (s.eventType == 'ingresso' || s.eventType == 'ripresa') {
        day = _businessTime.businessDateOf(s.eventTime);
        openStart = s.eventTime;
      } else if (s.eventType == 'fine' || s.eventType == 'pausa') {
        day = _businessTime.businessDateOf(openStart ?? s.eventTime);
        openStart = null;
      } else {
        day = _businessTime.businessDateOf(s.eventTime);
      }
      (days[day] ??= <WorkSession>[]).add(s);
    }
    return days.values.toList();
  }

  Future<void> _syncOnce() async {
    try {
      if (await (_punchPipelineEnabled?.call() ?? Future<bool>.value(false))) {
        await _syncPunchPipeline();
        return;
      }
      final allSessions = await _openUploadQueue();
      // Nothing of ours is waiting (our own marked corrections are pending by construction but are
      // never sent): every trigger — poll, resume, push — calls this, so do not re-POST a day of
      // already-synced events for nothing.
      if (!allSessions.any((s) => s.isPendingSync && s.notes != reconciledOrphanMarker)) return;

      final remote = analyseRemoteShifts(allSessions);
      await _runRemoteCommands(remote);
      // A 426 on a remote command: the batch below would be refused the same way.
      if (_updateLatch.blocked) return;

      // Resurrection guard — see class doc comment above. Remote-shift events never go through
      // the batch: it matches by clientId and would create a duplicate row for that shift.
      final sessions = allSessions
          .where((s) => s.notes != reconciledOrphanMarker && !remote.ids.contains(s.id))
          .toList();
      if (sessions.isEmpty) return;

      for (final day in _byBusinessDay(sessions)) {
        if (_batchHeld()) return;
        if (!await _pushDay(day)) return;
      }
    } catch (e, st) {
      // Swallow: keeps isPendingSync = true for the next attempt. Reported, because a release
      // build has no debugPrint and an assembly/repository failure must not be invisible.
      unawaited(CrashReporter.instance.captureException(e, stackTrace: st, hint: 'timbra sync'));
    }
  }

  /// Assembles and POSTs one business day's events. Returns false when the run must stop (a
  /// failure of either kind): the refusal hold and the backoff are per-run, and a day that could
  /// not be sent says nothing good about the next one, so later days wait for the next trigger.
  Future<bool> _pushDay(List<WorkSession> day) async {
    // Days already fully synced are common (today's events are always in the read) — do not
    // re-POST them.
    if (!day.any((s) => s.isPendingSync)) return true;

    final intervals = assembleIntervals(day, businessDateOf: _businessTime.businessDateOf);
    if (intervals.isEmpty) {
      // Nothing here can be sent: a closing event (pausa/fine) whose opener is not in this batch
      // — the opener already reached the server, and the upload queue only carries the PENDING
      // rows of an earlier day. Returning without marking them left them pending forever: counted
      // by the "in coda" banner, freezing the reconciler, and never drained by any later sync.
      final stranded = day.where((s) => s.isPendingSync).map((s) => s.id).toList();
      if (stranded.isNotEmpty) {
        CrashReporter.instance.addBreadcrumb(
          'timbra sync: retired ${stranded.length} event(s) with no interval to send',
          category: 'sync',
        );
        await _repo.markSynced(stranded);
      }
      return true;
    }

    MobileSessionDto toDto(WorkInterval i) => MobileSessionDto(
      clientId: i.clientId,
      startTime: i.startTime,
      endTime: i.endTime,
      // Captured at punch time when available (PunchNotifier) — see WorkInterval's own
      // doc comment for why only the opener's position is carried. Still null whenever no
      // position was captured (GPS off, permission never granted, or a pre-existing
      // event from before this capture existed); simple timbra keeps working either way.
      latitude: i.latitude,
      longitude: i.longitude,
      gpsAccuracyMeters: i.gpsAccuracyMeters,
      // Read once, here, at the moment the batch is handed to Dio — the same reading on
      // every session, because the comparison the server makes is per batch, not per
      // punch. Never i.startTime: a punch queued hours ago says nothing about the gap
      // between the two clocks now.
      deviceUtc: _clock().toUtc(),
    );

    // A break goes in its own array: the ordinary intervals keep their exact old shape, and a
    // server that predates the `breaks` field ignores it (leaving the break the gap it is today).
    // Never fold a break into `sessions`: an old server would create an ORDINARY row for it and
    // count the pausa as worked time.
    final dtos = intervals.where((i) => i.kind == WorkIntervalKind.ordinary).map(toDto).toList();
    final breakDtos = intervals
        .where((i) => i.kind == WorkIntervalKind.breakInterval)
        .map(toDto)
        .toList();

    try {
      final results = await _apiClient.upsertSessions(dtos, breaks: breakDtos);
      // The server answers per session, already filtered: it only fills this in when the two
      // clocks actually disagreed, so there is nothing to compare here. One report per batch —
      // every session in it carried the same reading, so repeating it would say the same thing
      // several times.
      for (final result in results) {
        final seconds = result.clockDisagreementSeconds;
        if (seconds != null) {
          _onClockDisagreement?.call(seconds);
          break;
        }
      }
      _releaseHold();
    } catch (e) {
      if (_updateLatch.trip(e)) {
        // A 426 refuses the build, not these events: they stay pending, nothing is retired.
      } else if (!_isTransient(e) && e is DioException && e.response != null) {
        await _handleRefusedBatch(day, e);
      } else if (e is! DioException) {
        // Not a transport or HTTP failure at all: the request may well have been committed and the
        // failure is in reading the answer or in our own code (the 2026-11-06 TimeSpan parse bug
        // looked exactly like "offline" and left no trace). Never silent.
        unawaited(
          CrashReporter.instance.captureException(
            e,
            hint:
                'timbra sync: non-HTTP failure pushing a day '
                '(events=${day.where((s) => s.isPendingSync).length})',
          ),
        );
      } else {
        // Transient (offline, timeout, 5xx, 401): no backoff on purpose — a reconnect or the next
        // trigger should try again immediately. A breadcrumb makes the repeated attempt visible
        // in Sentry without turning an expected offline into an error event.
        final status = e.response?.statusCode ?? e.type.name;
        CrashReporter.instance.addBreadcrumb(
          'timbra sync transient: status=$status '
          'events=${day.where((s) => s.isPendingSync).length}',
          category: 'sync',
        );
      }
      return false; // keeps isPendingSync = true for the next attempt.
    }

    // Mark every local event of this day as synced (by event id, which is the clientId
    // of the interval it opened; non-opener events share the interval).
    await _repo.markSynced(day.map((s) => s.id).toList());
    return true;
  }

  bool _batchHeld() {
    final at = _batchRetryAt;
    return at != null && _clock().isBefore(at);
  }

  void _releaseHold() {
    _inactiveRefusals = 0;
    _batchRetryAt = null;
  }

  void _noticeServiceInactive() {
    if (_noticeKinds.add('inactive')) _onNotice?.call(serviceInactiveMessage);
  }

  /// A 402 (module not in the plan) or a 403 `TenantSuspended` (subscription not active) is about
  /// the company, not about the punches in the request.
  static bool _isServiceInactive(DioException e) {
    final status = e.response?.statusCode;
    final data = e.response?.data;
    return status == 402 || (status == 403 && data is Map && data['error'] == 'TenantSuspended');
  }

  void _holdForInactiveService(int? status, int events) {
    final wait = Duration(seconds: 30 * (1 << _inactiveRefusals.clamp(0, 6)));
    _inactiveRefusals++;
    _batchRetryAt = _clock().add(wait);
    _noticeServiceInactive();
    CrashReporter.instance.addBreadcrumb(
      'timbra sync held, service not active: status=$status events=$events',
      category: 'sync',
    );
  }

  /// The batch endpoint is whole-batch atomic. A PERMANENT refusal (any 4xx that is not transient:
  /// 409 `active_session_exists`, `payroll_period_locked`, 400/403/404/413/422 ...) means the
  /// server has looked at this data and decided. The exception is [_isServiceInactive]: those
  /// events are held, not retired.
  ///
  /// The server is the authority and the phone only suggests: the events are retired from the
  /// queue — kept on the device under [syncFailedMarker] for support, never uploaded again, no
  /// longer pending — and the reconciler adopts whatever the server holds. Holding them pending
  /// instead (the previous behaviour) made the queue grow for ever: the same refused batch was
  /// retried until the backoff gave up, the "in coda" banner never cleared, and pending events
  /// froze the reconciler so the phone kept showing a day the office had already settled.
  ///
  /// A refused queue always drains. Resolving a disagreement is the office's job, on the server, not a
  /// state the phone sits in. The technician is told once per failure kind.
  ///
  /// Every permanent refusal is also reported to the crash reporter (status, stable code and
  /// event count only — no ids, no times). In a release build `debugPrint` is compiled out, so
  /// without this a refusal left no trace anywhere.
  Future<void> _handleRefusedBatch(List<WorkSession> sessions, DioException e) async {
    final data = e.response?.data;
    final code = data is Map ? data['code'] as String? : null;
    final detail = data is Map ? data['detail'] as String? : null;
    final pending = sessions.where((s) => s.isPendingSync).toList();
    if (pending.isEmpty) return;

    final status = e.response?.statusCode;
    if (_isServiceInactive(e)) {
      _holdForInactiveService(status, pending.length);
      return;
    }

    for (final s in pending) {
      await _repo.markSyncFailed(s.id);
    }
    _releaseHold();

    final conflict = status == 409 && code == 'active_session_exists';
    final kind = conflict ? 'conflict' : (code == 'payroll_period_locked' ? 'payroll' : 'server');

    if (_noticeKinds.add(kind)) {
      if (conflict) {
        final n = pending.length;
        _onNotice?.call(
          '$batchConflictMessage ($n ${n == 1 ? 'evento conservato' : 'eventi conservati'})',
        );
      } else {
        _onNotice?.call(
          code == 'payroll_period_locked'
              ? (detail != null && detail.trim().isNotEmpty ? detail : payrollLockedMessage)
              : serverErrorMessage,
        );
      }
    }
    _onRemoteCommandsApplied?.call();

    final summary =
        'timbra sync refused, retired: status=${status ?? e.type.name} code=${code ?? '-'} '
        'events=${pending.length}';
    debugPrint('TimbraSyncService: $summary');
    CrashReporter.instance.addBreadcrumb(summary, category: 'sync');
    unawaited(CrashReporter.instance.captureMessage(summary));
  }


  // ── Unified punch pipeline (EPIC 29) ────────────────────────────────────────

  /// The local event types, as the server names them.
  static const _punchTypes = {
    'ingresso': 'ClockIn',
    'pausa': 'BreakStart',
    'ripresa': 'BreakEnd',
    'fine': 'ClockOut',
  };

  /// Sends every pending tap as an event, oldest first, in chunks of at most [_punchBatchSize].
  ///
  /// Nothing is assembled into intervals and nothing is guessed: each local event id is the
  /// idempotency key, the server decides what each tap means against what it holds (state machine,
  /// one open row per person, no matter which device or method opened it) and answers per event:
  ///
  /// - `Applied` / `NoOp`: the event is done — marked synced (a `NoOp` means the state asked for
  ///   already held, e.g. the same shift was started from another device).
  /// - `Rejected`: the server refused THIS tap and says why. It is retired like a refused batch
  ///   (kept for support under [syncFailedMarker], no longer pending, hidden from the derived state)
  ///   and the technician is told once per reason. The rest of the batch is unaffected.
  ///
  /// A transient failure leaves everything pending for the next trigger, and so does a company with
  /// no active service (with a backoff); any other permanent refusal of the
  /// whole request (4xx other than a per-event rejection) goes through [_handleRefusedBatch].
  /// Reconciler corrections ([reconciledOrphanMarker]) are never sent: they only mirror what the
  /// server already holds.
  Future<void> _syncPunchPipeline() async {
    final pending = (await _openUploadQueue())
        .where((s) => s.isPendingSync && s.notes != reconciledOrphanMarker)
        .toList();
    if (pending.isEmpty) return;

    for (var i = 0; i < pending.length; i += _punchBatchSize) {
      if (_batchHeld()) return;
      final chunk = pending.sublist(
        i,
        i + _punchBatchSize > pending.length ? pending.length : i + _punchBatchSize,
      );
      final sentAt = _clock().toUtc();
      final PunchBatchResultDto result;
      try {
        result = await _apiClient.applyPunches([
          for (final s in chunk)
            if (_punchTypes[s.eventType] != null)
              PunchEventDto(
                clientEventId: s.id,
                type: _punchTypes[s.eventType]!,
                occurredAtUtc: s.eventTime,
                deviceUtc: sentAt,
                latitude: s.latitude,
                longitude: s.longitude,
                gpsAccuracyMeters: s.gpsAccuracyMeters,
              ),
        ]);
      } catch (e) {
        if (_updateLatch.trip(e)) {
          // A 426 refuses the build, not these taps: they stay pending, nothing is retired.
        } else if (e is DioException && e.response != null && !_isTransient(e)) {
          await _handleRefusedBatch(chunk, e);
        } else if (e is! DioException) {
          unawaited(
            CrashReporter.instance.captureException(
              e,
              hint: 'timbra sync (pipeline): non-HTTP failure (events=${chunk.length})',
            ),
          );
        } else {
          CrashReporter.instance.addBreadcrumb(
            'timbra sync (pipeline) transient: ${e.response?.statusCode ?? e.type.name} '
            'events=${chunk.length}',
            category: 'sync',
          );
        }
        return; // events stay pending (transient, service not active) or were retired (refused)
      }

      _releaseHold();
      if (result.state != null) _onPunchState?.call(result.state!.toSnapshot());
      final byId = {for (final r in result.results) r.clientEventId: r};
      final done = <String>[];
      for (final s in chunk) {
        final r = byId[s.id];
        if (r == null) {
          // An event type this build does not map: nothing the server could do with it.
          if (_punchTypes[s.eventType] == null) done.add(s.id);
          continue;
        }
        if (!r.rejected) {
          done.add(s.id);
          continue;
        }
        await _repo.markSyncFailed(s.id);
        _noticeRejectedPunch(r.reason, result.state?.toSnapshot());
        CrashReporter.instance.addBreadcrumb(
          'timbra sync (pipeline): ${s.eventType} rejected: ${r.reason ?? '-'}',
          category: 'sync',
        );
      }
      if (done.isNotEmpty) await _repo.markSynced(done);
      // The server's answer is the truth for what the screen shows: re-read it.
      _onRemoteCommandsApplied?.call();
    }
  }

  static const _punchBatchSize = 100;

  /// One notice per reason per app run; the data itself stays on the device for support.
  void _noticeRejectedPunch(String? reason, PunchSnapshot? snapshot) {
    final kind = 'punch_${reason ?? 'unknown'}';
    if (!_noticeKinds.add(kind)) return;
    _onNotice?.call(punchRejectionMessage(reason, snapshot: snapshot));
  }

  // ── Shifts started on another device ────────────────────────────────────────

  /// Executes this device's own taps (unmarked, pending fine/pausa/ripresa) on a remote-origin
  /// shift against the REST endpoints, in tap order. The pending local event IS the queued
  /// command (persisted in Drift, id = idempotency key). Endpoint choice follows the service:
  /// Fine → `end` (ends the open row; in a break that closes the day), Pausa → `break/start`,
  /// Ripresa → `break/end`.
  ///
  /// Each break tap carries its own `eventTime`, so the server records the instant the technician
  /// actually paused or resumed rather than the instant this queue drained: a pausa and its ripresa
  /// replayed together would otherwise measure a break of seconds — and that duration now decides
  /// whether the break was paid. The tap is still only worth sending while it is fresh, because the
  /// server refuses a replayed instant older than a few minutes; [remoteCommandTtl] drops exactly
  /// the ones it would refuse. See remote_shift.dart for why (payroll). Rules, in order:
  /// - A Pausa immediately followed by a Ripresa, both still pending, are never sent (a
  ///   zero-length paid break); both are retired and the reconciler converges.
  /// - A tap older than [remoteCommandTtl] is dropped with a visible message.
  /// - A command already attempted once (response possibly lost), older than
  ///   3s old, or not the first send of this instance is re-validated against
  ///   `GET /worklog/active` before sending — see [_verdict]. If that read fails it stays queued.
  /// - Transient failure (no response, 5xx, 401, 408, 429): stop, keep queued (later taps must not
  ///   overtake it). The same for a 402 or a 403 `TenantSuspended`, with a notice. Any other 4xx: the server already disagrees, retire and reconcile — no loop.
  Future<void> _runRemoteCommands(RemoteShiftAnalysis remote) async {
    final commands = remote.commands;
    if (commands.isEmpty) return;

    var settled = false;
    var sentOrChecked = false;
    final now = _clock();

    for (var i = 0; i < commands.length; i++) {
      final c = commands[i];
      final e = c.event;

      // Pausa+Ripresa queued together: cancel out, never send.
      if (e.eventType == 'pausa' &&
          i + 1 < commands.length &&
          commands[i + 1].event.eventType == 'ripresa') {
        await _repo.markSynced([e.id, commands[i + 1].event.id]);
        settled = true;
        i++;
        continue;
      }

      final age = now.difference(e.eventTime);
      if (age > remoteCommandTtl) {
        await _repo.markSynced([e.id]);
        _onNotice?.call(remoteCommandDroppedMessage);
        settled = true;
        continue;
      }

      final mustCheck = _sentAny || sentOrChecked || age >= _freshTap;
      final fetch = _fetchActive;
      if (mustCheck && fetch != null) {
        final List<ActiveTracker> active;
        try {
          active = await fetch();
        } catch (_) {
          break; // cannot verify: never send blind, keep queued (TTL bounds it)
        }
        sentOrChecked = true;
        if (_verdict(c, active) == _Verdict.done) {
          await _repo.markSynced([e.id]);
          settled = true;
          continue;
        }
      }

      _sentAny = true;
      try {
        switch (e.eventType) {
          case 'fine':
            final clockDisagreement = await _apiClient.endWork(deviceUtc: _clock().toUtc());
            // Same banner as the batch path: a shift opened on another device is closed through
            // this route, so this is the only chance its technician gets to hear the advice.
            if (clockDisagreement != null) _onClockDisagreement?.call(clockDisagreement);
          case 'pausa':
            // The tap's own instant, not this replay's: otherwise the break would start when the
            // queue drained, and a pausa/ripresa pair replayed together would measure seconds.
            await _apiClient.startBreak(occurredAtUtc: e.eventTime);
          case 'ripresa':
            await _apiClient.endBreak(occurredAtUtc: e.eventTime);
        }
      } catch (err) {
        // A 426 is not a refusal of this tap: keep it queued (and later taps behind it).
        if (_updateLatch.trip(err)) break;
        // Nor is "the company has no active service": keep it queued too. [remoteCommandTtl] still
        // applies, and drops it with its own message.
        if (err is DioException && _isServiceInactive(err)) {
          _noticeServiceInactive();
          break;
        }
        if (_isTransient(err)) {
          CrashReporter.instance.addBreadcrumb(
            'timbra remote command transient: ${e.eventType} '
            'status=${err is DioException ? (err.response?.statusCode ?? err.type.name) : err.runtimeType}',
            category: 'sync',
          );
          break;
        }
        // Permanent refusal: retire the command, converge through the reconciler.
        final code = err is DioException && err.response?.data is Map
            ? (err.response!.data as Map)['code']
            : null;
        final summary =
            'timbra remote command refused, retired: ${e.eventType} '
            'status=${err is DioException ? (err.response?.statusCode ?? err.type.name) : err.runtimeType} '
            'code=${code ?? '-'}';
        CrashReporter.instance.addBreadcrumb(summary, category: 'sync');
        unawaited(CrashReporter.instance.captureMessage(summary));
      }
      sentOrChecked = true;
      await _repo.markSynced([e.id]);
      settled = true;
    }
    if (settled) _onRemoteCommandsApplied?.call();
  }

  /// What the server currently holds versus what [c] assumes. `send` only when the very shift the
  /// tap was made on is open in the state the tap expects; anything else means the tap is already
  /// reflected (or moot) and must NOT be sent — a newer shift started elsewhere is never touched.
  _Verdict _verdict(RemoteCommand c, List<ActiveTracker> active) {
    final att = active.where((t) => t.kind == ActiveTrackerKind.attendance).firstOrNull;
    if (att == null) return _Verdict.done; // the shift is gone: Fine already effective

    // Same shift? The opener may have been clamped forward by the reconciler (overnight, refused
    // stop), so the server start may be EARLIER than the opener; a LATER start is another shift.
    final serverStart = att.shiftStartedAtUtc ?? att.startedAtUtc;
    if (serverStart.isAfter(c.openerTime.add(const Duration(seconds: 60)))) return _Verdict.done;

    final onBreak = att.state == ActiveTrackerState.onBreak;
    switch (c.event.eventType) {
      case 'fine':
        return _Verdict.send; // ends the open row in either state
      case 'pausa':
        return onBreak ? _Verdict.done : _Verdict.send;
      case 'ripresa':
        return onBreak ? _Verdict.send : _Verdict.done;
    }
    return _Verdict.done;
  }

  static bool _isTransient(Object e) {
    if (e is! DioException) return false;
    final status = e.response?.statusCode;
    if (status == null) return e.type != DioExceptionType.badResponse;
    return status >= 500 || status == 401 || status == 408 || status == 429;
  }
}

enum _Verdict { send, done }

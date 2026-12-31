// dart format width=100
import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:uuid/uuid.dart';

import '../../core/location/location_service.dart';
import '../../core/time/business_time_providers.dart' show businessTimeProvider;
import '../../presentation/providers/auth_providers.dart' show internalUserIdProvider;
import '../../data/local/app_database.dart';
import '../../data/sync/connectivity_provider.dart' show isOnlineProvider;
import '../../data/sync/sync_service.dart';
import '../../data/timbratura/remote_shift.dart';
import '../../data/timbratura/timbra_sync_service.dart';
import '../../data/timbratura/gps_enabled_flag.dart';
import '../../data/timbratura/punch_pipeline_flag.dart';
import '../../data/timbratura/punch_snapshot_providers.dart';
import 'punch_projection.dart';
import '../../data/timbratura/work_session_repository.dart';
import '../../data/timbratura/worklog_api_client.dart';
import 'day_rail.dart';

// ── Constants ─────────────────────────────────────────────────────────────────
const _kIngresso = 'ingresso';
const _kFine = 'fine';
const _kPausa = 'pausa';
const _kRipresa = 'ripresa';

const _uuid = Uuid();

// ── Repository provider ───────────────────────────────────────────────────────

/// Provides the [WorkSessionRepository] backed by the local Drift DB.
final workSessionRepositoryProvider = Provider<IWorkSessionRepository>((ref) {
  return WorkSessionRepository(
    ref.watch(appDatabaseProvider),
    businessTime: ref.watch(businessTimeProvider),
  );
});

// ── Today's sessions (reactive stream) ───────────────────────────────────────

/// Stream of today's [WorkSession]s in chronological order.
final todaySessionsProvider = StreamProvider.autoDispose<List<WorkSession>>((ref) {
  final repo = ref.watch(workSessionRepositoryProvider);
  return repo.watchTodaySessions();
});

// ── The merged day (server rows + this phone's events) ────────────────────────

/// The server's own attendance rows for today, with their type and origin.
///
/// **Its failure is data, not noise.** An unreachable day still lets the rail draw this phone's
/// own punches — what is missing is only what the phone never knew — but the screen may not then
/// say "Nessuna timbratura oggi": that is the very claim this screen exists to stop making. So the
/// error is left on the `AsyncValue` for the surface to read (`hasError`/`hasValue`) instead of
/// being flattened into an empty list, which is indistinguishable from a day the server really says
/// is empty. [dayRailProvider] still folds it to `const []` for the merge itself.
///
/// This is the fix for the defect this screen carried: the sessions list and the total used to
/// read the local table only, so a totem punch, a punch from another device and an office
/// correction were all invisible and the total undercounted. `GET /worklog/mobile/today` is not
/// the endpoint for it — it omits `workLogType`, so a break arrives indistinguishable from work
/// and the day's arithmetic would be wrong in a new way. See [DayWorkLogEntry].
final serverDayProvider = FutureProvider.autoDispose<List<DayWorkLogEntry>>((ref) async {
  // `GET /api/WorkLog?userId=` expects the internal database Guid, not the OIDC `sub` that
  // `currentUserProvider.id` carries. Sending the sub made the whole server-day read fail (400 /
  // no rows), which is the "giornata del server non è raggiungibile" banner. See
  // `internalUserIdProvider`'s own doc comment: it exists precisely for server-side foreign keys.
  // `watch(...).value` (not `await ...future`) keeps the first frame's empty rail a normal
  // empty day while the id loads; the provider re-reads as soon as the id arrives.
  final userId = ref.watch(internalUserIdProvider).value;
  if (userId == null) return const [];

  final client = ref.watch(worklogApiClientProvider);
  // The date window binds `WorkDate`, whose labels live in the legacy (Rome) frame — not the
  // device zone. Same anchoring step_ore.dart uses for the same endpoint.
  final today = ref.watch(businessTimeProvider).legacyToday();
  return client.fetchDayEntries(userId: userId, day: today);
});

/// Today as one line: the server's rows merged with this phone's own punches.
///
/// `now` is read once here, on a data change (a punch, a sync, the 15s refresh). The running
/// band in the rail ticks on its own inside that widget; a whole-screen rebuild every second to
/// age one number is what the old hero deliberately avoided and this keeps avoiding.
final dayRailProvider = Provider.autoDispose<DayRail>((ref) {
  final local = ref.watch(todaySessionsProvider).value ?? const <WorkSession>[];
  final server = ref.watch(serverDayProvider).value ?? const <DayWorkLogEntry>[];
  return buildDayRail(localEvents: local, serverRows: server, now: DateTime.now());
});

/// True when at least one of this phone's own punches, on ANY day, has not yet been synced.
///
/// Not day-scoped: a punch held from yesterday (service not active) is one the server has never
/// seen, and its "not clocked in" must not disable the control that finishes that shift.
final hasPendingSyncProvider = Provider.autoDispose<bool>((ref) {
  // Today's view until the whole log has delivered, as [actionableShiftStateProvider] does.
  final sessions =
      ref.watch(allSessionsProvider).value ?? ref.watch(todaySessionsProvider).value ?? [];
  // Reconciler-mirrored events are pending by construction but are never uploaded — the server
  // already holds them. Counting them left a permanent "Non sincronizzato" state and a punch/pause
  // guard stuck on hasPendingSync. Same filter as the sync, the reconciler and the work counter.
  return sessions.any((s) => s.isPendingSync && s.notes != reconciledOrphanMarker);
});

/// Punches the server permanently refused (`409 active_session_exists`), newest first.
///
/// Separate from [todaySessionsProvider] on purpose: those rows are hidden from the shift
/// arithmetic (a rejected punch must not double a shift) and are no longer pending (nothing will
/// ever retry them), so every existing count is right to leave them out. That is not the same as
/// the technician never hearing about them again — the only trace used to be a toast that
/// scrolled away. This is the list behind the Timbra screen's notice.
final syncFailedSessionsProvider = StreamProvider.autoDispose<List<WorkSession>>((ref) {
  return ref.watch(workSessionRepositoryProvider).watchSyncFailedSessions();
});

// ── Shift state notifier ──────────────────────────────────────────────────────

/// Current shift state derived from today's sessions.
class TimbraState {
  const TimbraState({
    this.isOnShift = false,
    this.isOnPause = false,
    this.shiftStartTime,
    this.pauseStartTime,
  });

  final bool isOnShift;
  final bool isOnPause;
  final DateTime? shiftStartTime;
  final DateTime? pauseStartTime;

  TimbraState copyWith({
    bool? isOnShift,
    bool? isOnPause,
    DateTime? shiftStartTime,
    Object? pauseStartTime = _sentinel,
  }) => TimbraState(
    isOnShift: isOnShift ?? this.isOnShift,
    isOnPause: isOnPause ?? this.isOnPause,
    shiftStartTime: shiftStartTime ?? this.shiftStartTime,
    pauseStartTime: identical(pauseStartTime, _sentinel)
        ? this.pauseStartTime
        : pauseStartTime as DateTime?,
  );
}

const _sentinel = Object();

/// Derives [TimbraState] from a list of today's sessions.
TimbraState deriveShiftState(List<WorkSession> sessions) {
  DateTime? shiftStart;
  DateTime? latestPauseStart;
  bool isOnShift = false;
  bool isOnPause = false;

  for (final s in sessions) {
    if (s.eventType == _kIngresso) {
      isOnShift = true;
      isOnPause = false;
      shiftStart = s.eventTime;
      latestPauseStart = null;
    } else if (s.eventType == _kFine) {
      isOnShift = false;
      isOnPause = false;
      shiftStart = null;
      latestPauseStart = null;
    } else if (s.eventType == _kPausa) {
      isOnPause = true;
      latestPauseStart = s.eventTime;
    } else if (s.eventType == _kRipresa) {
      isOnPause = false;
      latestPauseStart = null;
    }
  }

  return TimbraState(
    isOnShift: isOnShift,
    isOnPause: isOnPause,
    shiftStartTime: shiftStart,
    pauseStartTime: latestPauseStart,
  );
}

/// On the unified pipeline (EPIC 29) the shift shown is the server's last answer with the taps it has
/// not answered yet laid on top, never a state inferred from the local log; null on the legacy path or
/// until the server has answered once on this phone (the caller then keeps using the local log).
///
/// Pending = a tap still waiting for its answer: not sent yet, and neither a refused one
/// ([syncFailedMarker]) nor a legacy reconciler correction ([reconciledOrphanMarker]).
TimbraState? _pipelineShiftState(Ref ref, List<WorkSession> sessions) {
  final active = ref.watch(punchPipelineActiveProvider).value ?? false;
  if (!active) return null;
  final projected = projectPunchState(
    ref.watch(punchSnapshotProvider),
    sessions
        .where((s) => s.isPendingSync && s.notes != reconciledOrphanMarker && s.notes != syncFailedMarker)
        .map((s) => PunchTap(s.eventType, s.eventTime.toUtc()))
        .toList(),
  );
  if (projected == null) return null;
  return TimbraState(
    isOnShift: projected.isOnShift,
    isOnPause: projected.isOnPause,
    shiftStartTime: projected.shiftStartTime,
    pauseStartTime: projected.pauseStartTime,
  );
}

/// Provides the current [TimbraState]: the server's snapshot plus unanswered taps on the unified
/// pipeline, else derived from today's session stream.
final timbraStateProvider = Provider.autoDispose<TimbraState>((ref) {
  final sessions = ref.watch(todaySessionsProvider).value ?? [];
  return _pipelineShiftState(ref, sessions) ?? deriveShiftState(sessions);
});

/// Every visible punch on any business day — the base for the day-independent shift answer.
///
/// Reactive like [todaySessionsProvider] (both watch the same table), just not day-scoped. See
/// [IWorkSessionRepository.watchAllSessions] for why the whole log is read.
final allSessionsProvider = StreamProvider.autoDispose<List<WorkSession>>((ref) {
  return ref.watch(workSessionRepositoryProvider).watchAllSessions();
});

/// The shift state a punch control may ACT on: [timbraStateProvider]'s answer, widened by the whole
/// local punch log.
///
/// Why a second state rather than making [timbraStateProvider] day-independent: everything else on
/// the Timbra screen is genuinely about *today* — "Sessioni di oggi", "Ore lavorate oggi", the
/// unsent-events count — and widening the one provider would silently redefine all of them (plus
/// every test that seeds state through `todaySessionsProvider`) for a question none of them ask.
///
/// The question this answers is the one that must not follow the business-day boundary: a shift
/// opened at 22:00 is still open at 00:01, and the technician has to be able to finish it. So the
/// answer comes from the whole log ALONE, through ONE stream:
///
/// - whole log delivered → `deriveShiftState` over it. Open there is open, closed is closed — it
///   covers the cross-midnight shift and carries its real opener time and break state;
/// - not yet delivered (first frame) or errored → [timbraStateProvider], the day-scoped answer.
///
/// Merging the two answers instead — either "prefer whichever says open" — makes the control flap,
/// because the two drift streams over the same table re-emit in no guaranteed order: on a pause the
/// stale-but-open whole log would override the fresh paused day (IN TURNO right after tapping
/// PAUSA), and on a finish the stale-but-open day would override the fresh closed whole log (the
/// pause button lingering after FINE TURNO). One source cannot disagree with itself.
///
/// The flag in [isButtonPunchWithheld] may remove a way to START work, never a way to finish it —
/// this is what keeps that promise true past midnight.
final actionableShiftStateProvider = Provider.autoDispose<TimbraState>((ref) {
  final all = ref.watch(allSessionsProvider).value;
  if (all == null) return ref.watch(timbraStateProvider);
  return _pipelineShiftState(ref, all) ?? deriveShiftState(all);
});

// ── Computed total (minutes worked today, excluding pauses) ───────────────────

/// Returns the total minutes worked today (wall-clock minus pauses).
///
/// Exported as a pure function so it can be tested without Riverpod.
Duration computeTotalWorked(List<WorkSession> sessions, DateTime now) {
  Duration total = Duration.zero;
  DateTime? segStart;

  for (final s in sessions) {
    if (s.eventType == _kIngresso) {
      segStart = s.eventTime;
    } else if (s.eventType == _kFine) {
      if (segStart != null) {
        total += s.eventTime.difference(segStart);
        segStart = null;
      }
    } else if (s.eventType == _kPausa) {
      // Close the current working segment at pause start.
      if (segStart != null) {
        total += s.eventTime.difference(segStart);
        segStart = null;
      }
    } else if (s.eventType == _kRipresa) {
      // Resume: open a new working segment from ripresa time.
      segStart = s.eventTime;
    }
  }

  // If still on shift (no 'fine' yet), add time to now.
  if (segStart != null) {
    total += now.difference(segStart);
  }

  return total;
}

final totalWorkedTodayProvider = Provider.autoDispose<Duration>((ref) {
  final sessions = ref.watch(todaySessionsProvider).value ?? [];
  return computeTotalWorked(sessions, DateTime.now());
});

// ── What the server will accept (backend ADR-0013 §C.5) ──────────────────────

/// The server's view of today, or null when it could not be reached.
///
/// Errors resolve to null rather than propagating: offline is the normal condition of a phone
/// in the field, not a failure to report. The screen keeps working from local events; this
/// only ever adds what the device cannot know by itself.
final giornataProvider = FutureProvider.autoDispose<GiornataDto?>((ref) async {
  final client = ref.watch(worklogApiClientProvider);
  try {
    return await client.getGiornata();
  } catch (_) {
    return null;
  }
});

/// A refusal the device is willing to enforce before the punch is even recorded.
class TimbraGuard {
  const TimbraGuard({required this.blocked, this.reason});

  final bool blocked;
  final String? reason;

  static const allowed = TimbraGuard(blocked: false);
}

/// Human-readable text for a server reason code, falling back to the server's own prose.
///
/// Public because more than one surface has to explain the same refusal: the punch guard here,
/// and the kiosk prompt (which disables the actions the day does not allow). A second copy of
/// this map is how the same reason ends up worded two different ways on two screens.
String? reasonTextFor(GiornataActionDto action) {
  const known = <String, String>{
    'payroll_locked': 'Il periodo è chiuso per le buste paga: chiedi all\'amministrazione.',
    'already_clocked_in': 'Risulti già in servizio.',
    'not_clocked_in': 'Non risulti in servizio.',
    'on_break': 'Risulti in pausa.',
    'not_on_break': 'Non risulti in pausa.',
    'still_clocked_in': 'Chiudi la giornata prima di inviare le ore.',
    'nothing_to_submit': 'Non ci sono ore da inviare.',
    'already_submitted': 'Le ore di oggi sono già state inviate.',
  };
  final code = action.reasonCode;
  if (code != null && known.containsKey(code)) return known[code];
  return action.reason;
}

/// Decides whether the device should refuse [action] before recording it locally.
///
/// The web client can simply render `availableActions`; this one cannot, and the difference is
/// the point of the offline model:
///
/// - **No server answer** — allow. The phone works from its own events when there is no
///   network, which is most of why it exists.
/// - **Unsynced events pending** — allow, *except* for a payroll lock. The server has not seen
///   the events sitting in the local queue, so its idea of "are you clocked in" is stale by
///   construction and would refuse a perfectly good punch. A closed payroll period is not
///   about those events at all: it is true whatever this device has queued, so it still holds.
/// - **Fresh answer, nothing pending** — the server decides, and its reason is shown. This is
///   the case where the device would otherwise let someone punch into a state the server will
///   reject on sync, turning a refusal the user could have seen now into a mystery later.
///
/// Not a security boundary either way: the server re-validates every write. This exists so the
/// user finds out at the moment of the tap rather than after a sync they never watch.
TimbraGuard resolveGuard({
  required GiornataDto? giornata,
  required bool hasPendingSync,
  required String action,
}) {
  if (giornata == null) return TimbraGuard.allowed;

  final availability = giornata.action(action);
  if (availability == null || availability.enabled) return TimbraGuard.allowed;

  final isLock = availability.reasonCode == 'payroll_locked';
  if (hasPendingSync && !isLock) return TimbraGuard.allowed;

  return TimbraGuard(blocked: true, reason: reasonTextFor(availability));
}

/// The guard for the punch button, whose action depends on whether a shift is open.
///
/// Reads [actionableShiftStateProvider], not [timbraStateProvider]: the guard has to explain the
/// transition the button will actually attempt. A shift opened before midnight makes the button a
/// ClockOut, and asking the server about a ClockIn there would disable the one control that can
/// finish that shift ("Risulti già in servizio").
final punchGuardProvider = Provider.autoDispose<TimbraGuard>((ref) {
  final shift = ref.watch(actionableShiftStateProvider);
  return resolveGuard(
    giornata: ref.watch(giornataProvider).value,
    hasPendingSync: ref.watch(hasPendingSyncProvider),
    action: shift.isOnShift ? 'ClockOut' : 'ClockIn',
  );
});

/// The guard for the pause/resume control, whose action depends on whether a break is open.
///
/// Mirrors [punchGuardProvider] exactly — same `resolveGuard` merge rule, different action pair
/// (`StartBreak` / `EndBreak` instead of `ClockIn` / `ClockOut`).
final pauseGuardProvider = Provider.autoDispose<TimbraGuard>((ref) {
  // Same whole-log state as [punchGuardProvider], for the same reason: a break left open across
  // midnight must still be told "not on break"/"on break" from what the server holds.
  final shift = ref.watch(actionableShiftStateProvider);
  return resolveGuard(
    giornata: ref.watch(giornataProvider).value,
    hasPendingSync: ref.watch(hasPendingSyncProvider),
    action: shift.isOnPause ? 'EndBreak' : 'StartBreak',
  );
});

// ── Punch action ──────────────────────────────────────────────────────────────

/// Notifier for punch-in / punch-out / pause / resume.
class PunchNotifier extends StateNotifier<AsyncValue<void>> {
  PunchNotifier(
    this._repo, [
    this._syncService,
    ILocationService? locationService,
    this._confirmOnline,
    this._onShiftChanged,
    this._punchPipelineEnabled,
    this._gpsEnabled,
  ]) : _locationService = locationService ?? const DisabledLocationService(),
       super(const AsyncData(null));

  final IWorkSessionRepository _repo;

  /// Authoritative "is there really a connection right now" probe. Null = never gate.
  final Future<bool> Function()? _confirmOnline;

  /// Re-read the server's day after a local punch (and again after the best-effort sync lands).
  /// Without this the punch guard keeps the pre-punch `/api/worklog/today` answer and can leave
  /// the finish button disabled with a false "Non risulti in servizio".
  final void Function()? _onShiftChanged;

  /// Whether this tenant uses the unified punch pipeline (EPIC 29). There every tap carries its own
  /// instant and the server judges it against what it holds, so the online-only rule below does not
  /// apply: a tap on a shift started elsewhere is queued like any other.
  final Future<bool> Function()? _punchPipelineEnabled;

  /// Whether the tenant permits geolocation (Epic 15). Null = allow (older server).
  final Future<bool> Function()? _gpsEnabled;

  /// Fine / Pausa / Ripresa on a shift started on ANOTHER device are online-only — the server
  /// stamps its own clock, so an offline tap would be recorded at delivery time. See
  /// remote_shift.dart (incl. the backend follow-up). Throws [OfflineRemoteShiftException] so the
  /// caller records nothing and local state stays unchanged.
  ///
  /// The whole log, not today's: a shift opened before midnight is still a remote shift, and the
  /// control that hands this tap over draws from [actionableShiftStateProvider] (whole log).
  /// Reading today's rows here would let an offline tap through on the shift the button shows.
  Future<void> _requireOnlineForRemoteShift() async {
    final probe = _confirmOnline;
    if (probe == null) return;
    if (await (_punchPipelineEnabled?.call() ?? Future<bool>.value(false))) return;
    final remote = analyseRemoteShifts(await _repo.getAllSessions()).openShiftIsRemote;
    if (!remote) return;
    if (!await probe()) throw const OfflineRemoteShiftException();
  }

  final TimbraSyncService? _syncService;
  final ILocationService _locationService;

  /// Best-effort GPS capture for an interval-opening event (ingresso/ripresa).
  ///
  /// Deliberately silent: never prompts for permission (`willPromptForPermission` guard) and
  /// never blocks or fails the punch when a position isn't available. Simple timbra works with
  /// no position at all by design — see cantiere_timbra_screen's own copy, "La timbratura
  /// normale... funziona senza GPS" — this only stops the app from discarding a position it could
  /// have captured for free (permission already granted) instead of ever recording it.
  Future<GpsCoords?> _captureGpsSilently() async {
    try {
      if (await _locationService.willPromptForPermission()) return null;
      return await _locationService.getCurrentPosition();
    } catch (_) {
      return null;
    }
  }

  /// [current] must be the state the control was DRAWN from — [actionableShiftStateProvider], not
  /// the day-scoped [timbraStateProvider]. Its `isOnShift` decides start vs finish, and the two
  /// must never disagree: a button that says "FINE TURNO" has to end the shift, and one that says
  /// "INIZIA TURNO" has to start one (a shift opened before midnight would otherwise take the
  /// ClockIn branch and 409 against the still-open row).
  Future<void> punch(TimbraState current) async {
    state = const AsyncLoading();
    try {
      final now = DateTime.now().toUtc();
      if (!current.isOnShift) {
        // Start shift
        final coords = await _captureGpsSilently();
        final gps = await (_gpsEnabled?.call() ?? Future.value(true));
        await _repo.addEvent(
          id: _uuid.v4(),
          eventTime: now,
          eventType: _kIngresso,
          latitude: gps ? coords?.lat : null,
          longitude: gps ? coords?.lng : null,
          gpsAccuracyMeters: gps ? coords?.accuracy : null,
        );
        _onShiftChanged?.call();
      } else {
        // End shift
        await _requireOnlineForRemoteShift();
        var stop = DateTime.now().toUtc();
        // A remote shift's opener carries the SERVER's start; a phone clock that is behind would
        // stamp the stop before it and leave a negative interval. Keep it at least 1s after. The
        // whole log again: an opener from a previous business day is exactly the one a day-scoped
        // read would miss, leaving the clamp inert.
        final opener = analyseRemoteShifts(await _repo.getAllSessions()).openRemoteOpenerTime;
        if (opener != null && !stop.isAfter(opener)) stop = opener.add(const Duration(seconds: 1));
        await _repo.addEvent(id: _uuid.v4(), eventTime: stop, eventType: _kFine);
        _onShiftChanged?.call();
      }
      state = const AsyncData(null);
      // Best-effort sync after punch (fire-and-forget; ignore failure). Re-read the server day
      // once the sync lands, so the guard sees the same state the server now has.
      final sync = _syncService?.syncNow();
      _onShiftChanged?.call();
      if (sync != null) {
        unawaited(sync.then((_) => _onShiftChanged?.call()).catchError((_) {}));
      }
    } catch (e, st) {
      state = AsyncError(e, st);
    }
  }

  Future<void> togglePause(TimbraState current) async {
    if (!current.isOnShift) return;
    state = const AsyncLoading();
    try {
      await _requireOnlineForRemoteShift();
      final now = DateTime.now().toUtc();
      if (current.isOnPause) {
        final coords = await _captureGpsSilently();
        final gps = await (_gpsEnabled?.call() ?? Future.value(true));
        await _repo.addEvent(
          id: _uuid.v4(),
          eventTime: now,
          eventType: _kRipresa,
          latitude: gps ? coords?.lat : null,
          longitude: gps ? coords?.lng : null,
          gpsAccuracyMeters: gps ? coords?.accuracy : null,
        );
        _onShiftChanged?.call();
      } else {
        await _repo.addEvent(id: _uuid.v4(), eventTime: now, eventType: _kPausa);
        _onShiftChanged?.call();
      }
      state = const AsyncData(null);
      // Best-effort sync after pause/resume (fire-and-forget; ignore failure). Re-read the server
      // day once the sync lands, same as punch.
      final sync = _syncService?.syncNow();
      _onShiftChanged?.call();
      if (sync != null) {
        unawaited(sync.then((_) => _onShiftChanged?.call()).catchError((_) {}));
      }
    } catch (e, st) {
      state = AsyncError(e, st);
    }
  }
}

// Deliberately NOT `.autoDispose`: dashboard_screen.dart's `_ClockInPrompt` and
// active_tracker_strip.dart's `_TrackerRowState` both treat this as one app-wide instance whose
// `state` outlives whichever widget triggered the punch — see `_punchIn`'s and
// `_throwIfPunchFailed`'s own doc comments. Only `_ClockInPrompt` ever `ref.watch`es it, and it's
// unmounted (swapped for `ActiveTrackerStrip`) the moment a shift is running — the exact moment
// Pausa/Ferma become reachable. With `.autoDispose`, a `ref.read` from those buttons created a
// notifier with zero listeners, scheduled for disposal on the next frame; the write it triggers
// goes through `NativeDatabase.createInBackground` (a real isolate round trip — see
// app_database.dart's `_openConnection`), which routinely outlasts that one frame, so the
// disposal fired mid-write and the notifier's own `state =` assignment threw ("Tried to use
// PunchNotifier after `dispose` was called"), surfacing as a generic "Operazione non riuscita."
// toast on every break/end tap from the dashboard.
final punchNotifierProvider = StateNotifierProvider<PunchNotifier, AsyncValue<void>>((ref) {
  return PunchNotifier(
    ref.watch(workSessionRepositoryProvider),
    ref.watch(timbraSyncServiceProvider),
    ref.watch(locationServiceProvider),
    () async {
      if (ref.read(isOnlineProvider)) return true;
      // The cached provider value can be stale-false; confirm with a real probe.
      final r = await Connectivity().checkConnectivity();
      return r.any((c) => c != ConnectivityResult.none);
    },
    () {
      // The local punch has changed the day; the server answer the guard holds is now stale.
      ref.invalidate(giornataProvider);
      ref.invalidate(serverDayProvider);
    },
    ref.read(punchPipelineEnabledReaderProvider),
    ref.read(gpsEnabledReaderProvider),
  );
});

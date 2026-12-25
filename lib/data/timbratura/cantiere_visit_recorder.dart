// dart format width=100
// ══════════════════════════════════════════════════════════════════════════════
// CantiereVisitRecorder
//
// The one way a tap starts or stops a site visit, for every screen that can: the clock-in screen,
// the two clock-out screens and the dashboard's "Ferma". These are paid hours, so three rules hold
// whatever the network does:
//
// - The punch is written to this phone, with the time of the tap, before anything is sent. A
//   timeout, the app being closed or the screen being left meanwhile cannot lose it.
// - A visit has one id from the start: the local 'ingresso' row's. The server stores it as the
//   visit's clientId, so sending the same start twice finds the first one instead of opening a
//   second visit.
// - A visit is always closed by name. One this phone opened has that id. For any other the server
//   is asked what is open, and it is closed only when that is one visit and can be the one meant.
// ══════════════════════════════════════════════════════════════════════════════

import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../presentation/providers/clock_disagreement_provider.dart'
    show cantiereClockDisagreementProvider;
import '../local/app_database.dart' show CantierePunche;
import 'cantiere_session_repository.dart';
import 'cantiere_timbra_sync_service.dart';
import 'cantiere_worklog_api_client.dart';

export 'cantiere_timbra_sync_service.dart' show SiteVisitNotEnded;

const _uuid = Uuid();

/// Where a recorded tap got to. The time of the tap is safe on this phone in every case.
enum SiteVisitDelivery {
  /// The server has it.
  sent,

  /// Still to be sent; the sync does it.
  queued,

  /// The server answered no. Kept on this phone, in the sync queue.
  refused,

  /// The visit had already been closed elsewhere, at another time, and that time stands.
  closedElsewhere,
}

class SiteVisitOutcome {
  const SiteVisitOutcome(this.delivery, {this.refusal, this.closedAt});

  final SiteVisitDelivery delivery;

  /// What the server's refusal means, in words for the technician.
  final String? refusal;

  /// For [SiteVisitDelivery.closedElsewhere], when the server had it closed ("HH:mm"), if known.
  final String? closedAt;
}

typedef SitePosition = ({double lat, double lng});

/// A clock-in between its tap and the server's answer.
class _Starting {
  _Starting(this.visitId);

  final String visitId;

  /// Completes once the row is written, or will not be.
  final written = Completer<void>();
  late final Future<SiteVisitOutcome> outcome;

  /// The clock-out tapped meanwhile. A refused clock-in takes it along: alone, it would end
  /// some other visit.
  String? stopId;
}

/// A clock-in tapped while this phone already has a visit open.
class SiteVisitAlreadyOpen implements Exception {
  const SiteVisitAlreadyOpen();
}

class CantiereVisitRecorder {
  CantiereVisitRecorder({
    required ICantiereSessionRepository repo,
    required CantiereWorklogApiClient apiClient,
    required CantiereTimbraSyncService sync,
    void Function(int seconds)? onClockDisagreement,
    Duration positionTimeout = const Duration(seconds: 30),
  }) : _repo = repo,
       _positionTimeout = positionTimeout,
       _apiClient = apiClient,
       _sync = sync,
       _onClockDisagreement = onClockDisagreement;

  final ICantiereSessionRepository _repo;
  final CantiereWorklogApiClient _apiClient;
  final CantiereTimbraSyncService _sync;
  final void Function(int seconds)? _onClockDisagreement;

  /// How long a punch waits for its position. The GPS fix has a limit of its own, the permission
  /// dialog has none, and every site punch after this one waits behind it.
  final Duration _positionTimeout;

  _Starting? _starting;

  static String newVisitId() => _uuid.v4();

  /// Records a clock-in made at [tappedAt] as visit [visitId] (see [newVisitId]).
  ///
  /// [position] is still being found when this is called: the row is written first and the position
  /// added to it when it comes. Null when there is none.
  ///
  /// Throws the server's [DioException] when it refuses the clock-in, which is then not recorded
  /// anywhere, and [SiteVisitAlreadyOpen] when this phone has a visit open.
  Future<SiteVisitOutcome> start({
    required String visitId,
    required DateTime tappedAt,
    required String cantiereId,
    required String customerId,
    String? ticketId,
    String? description,
    String? workOrderNumber,
    String? equipmentUsed,
    int? teamSize,
    String? weatherConditions,
    Future<SitePosition?>? position,
  }) async {
    position?.ignore();
    if (_starting != null) throw const SiteVisitAlreadyOpen();
    final starting = _starting = _Starting(visitId);

    Future<SiteVisitOutcome> run() async {
      final SiteVisitDelivery delivery;
      _sync.hold(visitId);
      try {
        try {
          if (_isOpen(await _repo.getLatestPunch())) throw const SiteVisitAlreadyOpen();
          await _repo.addEvent(
            id: visitId,
            eventTime: tappedAt,
            eventType: 'ingresso',
            cantiereId: cantiereId,
            customerId: customerId,
            ticketId: ticketId,
            description: description,
            workOrderNumber: workOrderNumber,
            equipmentUsed: equipmentUsed,
            teamSize: teamSize,
            weatherConditions: weatherConditions,
          );
        } finally {
          starting.written.complete();
        }
        final fix = await _addPosition(visitId, position);
        // An older clock-out still on this phone goes first: the server would refuse this start
        // while that visit is open, and an old close sent later could not say which one it ends.
        if (await _sync.hasUnsent()) await _sync.syncAfterTap();
        delivery = await _sync.hasUnsent()
            ? SiteVisitDelivery.queued
            : await _sendStart(
                StartCantiereRequest(
                  clientId: visitId,
                  cantiereId: cantiereId,
                  customerId: customerId,
                  ticketId: ticketId,
                  description: description,
                  workOrderNumber: workOrderNumber,
                  equipmentUsed: equipmentUsed,
                  teamSize: teamSize,
                  arrivalLatitude: fix?.lat,
                  arrivalLongitude: fix?.lng,
                  weatherConditions: weatherConditions,
                  // The server records this instant and measures the gap from its own receipt time,
                  // so a phone with a wrong clock produces a flagged row rather than a silently
                  // shifted one.
                  deviceUtc: tappedAt,
                ),
                starting,
              );
      } finally {
        _sync.release(visitId);
      }
      if (delivery == SiteVisitDelivery.queued) unawaited(_sync.syncNow());
      return SiteVisitOutcome(delivery);
    }

    starting.outcome = run();
    try {
      return await starting.outcome;
    } finally {
      _starting = null;
    }
  }

  Future<SiteVisitDelivery> _sendStart(StartCantiereRequest request, _Starting starting) async {
    try {
      final clockDisagreement = await _apiClient.startCantiere(request);
      await _repo.markSynced([starting.visitId]);
      if (clockDisagreement != null) _onClockDisagreement?.call(clockDisagreement);
      return SiteVisitDelivery.sent;
    } on DioException catch (e) {
      // No answer, or a fault: the start may have landed, so it stays queued under the same id.
      if (!CantiereTimbraSyncService.isRefusal(e)) return SiteVisitDelivery.queued;
      if (isAlreadyOnSiteRefusal(e) && await _openVisitIsStoppedHere()) {
        return SiteVisitDelivery.queued;
      }
      await _repo.deleteEvents([starting.visitId, ?starting.stopId]);
      rethrow;
    }
  }

  /// Waits for [position] and adds it to the row [id]. A punch without a position is still a punch.
  Future<SitePosition?> _addPosition(String id, Future<SitePosition?>? position) async {
    try {
      final fix = await position?.timeout(_positionTimeout);
      if (fix != null) await _repo.setPosition(id, latitude: fix.lat, longitude: fix.lng);
      return fix;
    } catch (e) {
      debugPrint('CantiereVisitRecorder: position not recorded (${e.runtimeType})');
      return null;
    }
  }

  /// Records a clock-out made at [tappedAt] for the visit on [cantiereId] that began at
  /// [visitStart]. [position] as in [start].
  ///
  /// Throws the server's [DioException] when the visit is one this phone has no row for and the
  /// server refuses to end it; nothing is recorded then. Also when the clock-in it belongs to was
  /// still being sent and is refused. Throws [SiteVisitNotEnded] when the clock-out can be neither
  /// sent nor kept, because this phone has another visit open.
  Future<SiteVisitOutcome> stop({
    required DateTime tappedAt,
    required DateTime visitStart,
    String? cantiereId,
    String? description,
    String? safetyNotes,
    Future<SitePosition?>? position,
  }) async {
    position?.ignore();
    final starting = _starting;
    await starting?.written.future;

    final latest = await _repo.getLatestPunch();
    final openHere = latest != null && _isOpen(latest) ? latest : null;
    if (openHere != null && (cantiereId == null || openHere.cantiereId == cantiereId)) {
      final id = _uuid.v4();
      final ofStarting = openHere.id == starting?.visitId;
      _sync.hold(id);
      try {
        if (ofStarting) starting!.stopId = id;
        await _repo.addEvent(
          id: id,
          eventTime: tappedAt,
          eventType: 'uscita',
          description: description,
          safetyNotes: safetyNotes,
        );
        await _addPosition(id, position);
        if (ofStarting) {
          try {
            await starting!.outcome;
          } catch (_) {
            final last = await _repo.getLatestPunch();
            if (last?.id != id || await _repo.getOpenerOf(last!) == null) {
              // Refused. Again, in case that happened while this row was being written.
              await _repo.deleteEvents([id]);
              rethrow;
            }
          }
        }
      } finally {
        _sync.release(id);
      }
      await _sync.syncAfterTap();
      return _outcomeOf(id);
    }

    // Already stopped here and not sent yet: a second tap must not end it again, later.
    final stopped =
        latest != null &&
            latest.eventType == 'uscita' &&
            latest.isPendingSync &&
            !visitStart.isAfter(latest.eventTime)
        ? latest
        : null;
    if (stopped != null) {
      final refused = await _refusalOf(stopped) != null;
      if (!refused || await _repo.getOpenerOf(stopped) != null) {
        await (refused ? _sync.syncNow(manual: true) : _sync.syncAfterTap());
        return _outcomeOf(stopped.id);
      }
    }

    return _stopUnknown(
      EndCantiereRequest(
        description: description ?? stopped?.description,
        safetyNotes: safetyNotes ?? stopped?.safetyNotes,
        deviceUtc: stopped?.eventTime ?? tappedAt,
      ),
      cantiereId: cantiereId,
      position: stopped == null ? position : null,
      recorded: stopped?.id,
      canQueue: openHere == null,
    );
  }

  /// Ends a visit this phone has no clock-in for: the one the server has open.
  ///
  /// [recorded] is the row of an earlier tap the server did not accept, tried again with its own
  /// time. Not [canQueue]: this phone has another visit open, which a row written now would close.
  Future<SiteVisitOutcome> _stopUnknown(
    EndCantiereRequest request, {
    required String? cantiereId,
    required Future<SitePosition?>? position,
    required String? recorded,
    required bool canQueue,
  }) async {
    final id = recorded ?? _uuid.v4();
    final at = request.deviceUtc!;
    var asked = false;
    _sync.hold(id);
    try {
      if (canQueue && recorded == null) {
        await _repo.addEvent(
          id: id,
          eventTime: at,
          eventType: 'uscita',
          cantiereId: cantiereId,
          description: request.description,
          safetyNotes: request.safetyNotes,
        );
      }
      final fix = await _addPosition(id, position);
      final (open, visit) = await _sync.openVisitAt(at, cantiereId: cantiereId);
      switch (open) {
        case SiteOpenVisit.theOne:
          asked = true;
          final reply = await _sync.endVisit(
            visit!,
            EndCantiereRequest(
              description: request.description,
              safetyNotes: request.safetyNotes,
              departureLatitude: fix?.lat,
              departureLongitude: fix?.lng,
              deviceUtc: at,
            ),
          );
          await _repo.markSynced([id]);
          if (reply.closedAt case final closedAt?) {
            return SiteVisitOutcome(SiteVisitDelivery.closedElsewhere, closedAt: closedAt);
          }
          // Not for an earlier tap: the gap is then how long ago that was.
          if (reply.clockDisagreement case final seconds? when recorded == null) {
            _onClockDisagreement?.call(seconds);
          }
          return const SiteVisitOutcome(SiteVisitDelivery.sent);
        case SiteOpenVisit.none:
          await _repo.deleteEvents([id]);
          return const SiteVisitOutcome(SiteVisitDelivery.closedElsewhere);
        case SiteOpenVisit.onlyNewer || SiteOpenVisit.unclear:
          throw const SiteVisitNotEnded(siteStopForOfficeMessage);
      }
    } on SiteVisitNotEnded catch (e) {
      if (!canQueue) rethrow;
      await _repo.markSyncError(id, e.message);
      return SiteVisitOutcome(SiteVisitDelivery.refused, refusal: e.message);
    } catch (e) {
      if (!canQueue) rethrow;
      // Refused by `end` itself. A refusal of the question before it decides nothing about the
      // stop, which stays queued. An earlier tap keeps its row and its message: it is the only
      // record of that time.
      if (asked && CantiereTimbraSyncService.isRefusal(e)) {
        if (recorded == null) await _repo.deleteEvents([id]);
        rethrow;
      }
    } finally {
      _sync.release(id);
    }
    unawaited(_sync.syncNow());
    return _outcomeOf(id);
  }

  static bool _isOpen(CantierePunche? latest) =>
      latest != null && latest.eventType == 'ingresso' && latest.cantiereId != null;

  /// Whether the visit the server still sees open is one whose clock-out is waiting on this phone.
  /// Matched by id: any other open visit really is open, and a second one must not be added to it.
  Future<bool> _openVisitIsStoppedHere() async {
    final stopped = <String>{};
    for (final e in await _repo.getPendingEvents()) {
      if (e.eventType != 'uscita' || e.notes == cantiereReconciledOrphanMarker) continue;
      if (await _repo.getOpenerOf(e) case final opener?) stopped.add(opener.id);
    }
    if (stopped.isEmpty) return false;
    try {
      return (await _apiClient.getActive()).any((log) => stopped.contains(log.clientId));
    } catch (_) {
      return false;
    }
  }

  Future<SiteVisitOutcome> _outcomeOf(String id) async {
    for (final e in await _repo.getPendingEvents()) {
      if (e.id != id) continue;
      final refusal = await _refusalOf(e);
      return refusal == null
          ? const SiteVisitOutcome(SiteVisitDelivery.queued)
          : SiteVisitOutcome(SiteVisitDelivery.refused, refusal: refusal);
    }
    final closedAt = _sync.takeClosedElsewhere(id);
    return closedAt == null
        ? const SiteVisitOutcome(SiteVisitDelivery.sent)
        : SiteVisitOutcome(SiteVisitDelivery.closedElsewhere, closedAt: closedAt);
  }

  /// Why [close] is not being sent: refused itself, or held with the clock-in it ends, which the
  /// server refused.
  Future<String?> _refusalOf(CantierePunche close) async =>
      close.syncError ?? (await _repo.getOpenerOf(close))?.syncError;
}

final cantiereVisitRecorderProvider = Provider<CantiereVisitRecorder>((ref) {
  return CantiereVisitRecorder(
    repo: ref.watch(cantiereSessionRepositoryProvider),
    apiClient: ref.watch(cantiereWorklogApiClientProvider),
    sync: ref.watch(cantiereTimbraSyncServiceProvider),
    onClockDisagreement: (seconds) =>
        ref.read(cantiereClockDisagreementProvider.notifier).record(seconds),
  );
});

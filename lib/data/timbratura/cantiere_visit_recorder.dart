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
// - A visit this phone opened is closed by that id, through the batch, which takes the time of the
//   event. The `end` route takes neither: it closes whatever visit is open, at the time of the
//   call. It is used only for a visit this phone has no row for.
// ══════════════════════════════════════════════════════════════════════════════

import 'dart:async' show unawaited;

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../presentation/providers/clock_disagreement_provider.dart'
    show cantiereClockDisagreementProvider;
import '../local/app_database.dart' show CantierePunche;
import 'cantiere_session_repository.dart';
import 'cantiere_timbra_sync_service.dart';
import 'cantiere_worklog_api_client.dart';

const _uuid = Uuid();

/// Where a recorded tap got to. The time of the tap is safe on this phone in every case.
enum SiteVisitDelivery {
  /// The server has it.
  sent,

  /// Still to be sent; the sync does it.
  queued,

  /// The server answered no. Kept on this phone, in the sync queue, for a manual retry.
  refused,
}

class SiteVisitOutcome {
  const SiteVisitOutcome(this.delivery, {this.refusal});

  final SiteVisitDelivery delivery;

  /// What the server's refusal means, in words for the technician.
  final String? refusal;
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
  }) : _repo = repo,
       _apiClient = apiClient,
       _sync = sync,
       _onClockDisagreement = onClockDisagreement;

  final ICantiereSessionRepository _repo;
  final CantiereWorklogApiClient _apiClient;
  final CantiereTimbraSyncService _sync;
  final void Function(int seconds)? _onClockDisagreement;

  Future<SiteVisitOutcome>? _starting;

  static String newVisitId() => _uuid.v4();

  /// Records a clock-in made at [tappedAt] as visit [visitId] (see [newVisitId]).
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
    double? latitude,
    double? longitude,
  }) async {
    if (_starting != null) throw const SiteVisitAlreadyOpen();
    final run = _start(
      StartCantiereRequest(
        clientId: visitId,
        cantiereId: cantiereId,
        customerId: customerId,
        ticketId: ticketId,
        description: description,
        workOrderNumber: workOrderNumber,
        equipmentUsed: equipmentUsed,
        teamSize: teamSize,
        arrivalLatitude: latitude,
        arrivalLongitude: longitude,
        weatherConditions: weatherConditions,
        // The server records this instant and measures the gap from its own receipt time, so a
        // phone with a wrong clock produces a flagged row rather than a silently shifted one.
        deviceUtc: tappedAt,
      ),
      visitId: visitId,
      tappedAt: tappedAt,
    );
    _starting = run;
    try {
      return await run;
    } finally {
      _starting = null;
    }
  }

  Future<SiteVisitOutcome> _start(
    StartCantiereRequest request, {
    required String visitId,
    required DateTime tappedAt,
  }) async {
    if (_isOpen(await _repo.getLatestPunch())) throw const SiteVisitAlreadyOpen();

    final SiteVisitDelivery delivery;
    _sync.holdStart(visitId);
    try {
      await _repo.addEvent(
        id: visitId,
        eventTime: tappedAt,
        eventType: 'ingresso',
        cantiereId: request.cantiereId,
        customerId: request.customerId,
        ticketId: request.ticketId,
        description: request.description,
        latitude: request.arrivalLatitude,
        longitude: request.arrivalLongitude,
        workOrderNumber: request.workOrderNumber,
        equipmentUsed: request.equipmentUsed,
        teamSize: request.teamSize,
        weatherConditions: request.weatherConditions,
      );
      // An older clock-out still on this phone goes first: the server would refuse this start while
      // that visit is open, and an old close sent later could end this visit.
      if (await _sync.hasUnsent()) await _sync.syncAfterTap();
      delivery = await _sync.hasUnsent()
          ? SiteVisitDelivery.queued
          : await _sendStart(request, visitId);
    } finally {
      _sync.releaseStart(visitId);
    }
    if (delivery == SiteVisitDelivery.queued) unawaited(_sync.syncNow());
    return SiteVisitOutcome(delivery);
  }

  Future<SiteVisitDelivery> _sendStart(StartCantiereRequest request, String visitId) async {
    try {
      final clockDisagreement = await _apiClient.startCantiere(request);
      await _repo.markSynced([visitId]);
      if (clockDisagreement != null) _onClockDisagreement?.call(clockDisagreement);
      return SiteVisitDelivery.sent;
    } on DioException catch (e) {
      // No answer, or a fault: the start may have landed, so it stays queued under the same id.
      if (!CantiereTimbraSyncService.isRefusal(e)) return SiteVisitDelivery.queued;
      if (isAlreadyOnSiteRefusal(e) && await _openVisitIsStoppedHere()) {
        return SiteVisitDelivery.queued;
      }
      await _repo.deleteEvent(visitId);
      rethrow;
    }
  }

  /// Records a clock-out made at [tappedAt] for the visit on [cantiereId] that began at
  /// [visitStart].
  ///
  /// Throws the server's [DioException] when the visit is one this phone has no row for and the
  /// server refuses to end it; nothing is recorded then. Also when the clock-in it belongs to was
  /// still being sent and is refused.
  Future<SiteVisitOutcome> stop({
    required DateTime tappedAt,
    required DateTime visitStart,
    String? cantiereId,
    String? description,
    String? safetyNotes,
    double? departureLatitude,
    double? departureLongitude,
  }) async {
    await _starting;

    final latest = await _repo.getLatestPunch();
    final openHere = _isOpen(latest) ? latest : null;
    if (openHere != null && (cantiereId == null || openHere.cantiereId == cantiereId)) {
      final id = _uuid.v4();
      await _repo.addEvent(
        id: id,
        eventTime: tappedAt,
        eventType: 'uscita',
        description: description,
        safetyNotes: safetyNotes,
        departureLatitude: departureLatitude,
        departureLongitude: departureLongitude,
      );
      await _sync.syncAfterTap();
      return _outcomeOf(id);
    }

    // Already stopped here and not sent yet: a second tap must not end it again, later.
    if (latest != null &&
        latest.eventType == 'uscita' &&
        latest.isPendingSync &&
        !visitStart.isAfter(latest.eventTime)) {
      if (latest.syncError == null) {
        await _sync.syncAfterTap();
        return _outcomeOf(latest.id);
      }
      if (await _repo.getOpenerOf(latest) != null) {
        await _sync.syncNow(manual: true);
        return _outcomeOf(latest.id);
      }
    }

    try {
      final clockDisagreement = await _apiClient.endCantiere(
        EndCantiereRequest(
          description: description,
          departureLatitude: departureLatitude,
          departureLongitude: departureLongitude,
          safetyNotes: safetyNotes,
          deviceUtc: tappedAt,
        ),
      );
      if (clockDisagreement != null) _onClockDisagreement?.call(clockDisagreement);
      return const SiteVisitOutcome(SiteVisitDelivery.sent);
    } on DioException catch (e) {
      // Queued behind this phone's own open visit, the row would close that one instead.
      if (!isOfflineFailure(e) || openHere != null) rethrow;
      await _repo.addEvent(
        id: _uuid.v4(),
        eventTime: tappedAt,
        eventType: 'uscita',
        description: description,
        safetyNotes: safetyNotes,
        departureLatitude: departureLatitude,
        departureLongitude: departureLongitude,
      );
      unawaited(_sync.syncNow());
      return const SiteVisitOutcome(SiteVisitDelivery.queued);
    }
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
      return e.syncError == null
          ? const SiteVisitOutcome(SiteVisitDelivery.queued)
          : SiteVisitOutcome(SiteVisitDelivery.refused, refusal: e.syncError);
    }
    return const SiteVisitOutcome(SiteVisitDelivery.sent);
  }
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
